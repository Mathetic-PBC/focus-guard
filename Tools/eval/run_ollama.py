#!/usr/bin/env python3
"""Puts every line of a labelled dataset to a local model through Ollama, one at a time,
with the app's request (or a variant of it), and writes one JSON record per line as it goes.

    run_ollama.py --dataset <dataset.jsonl> --out-dir <dir> --model gemma4:e4b
                  [--variant production|hint|fewshot|normalize] [--split dev|test|all]
                  [--resources <variant_resources.json>] [--no-cold] [--keep-loaded]

Results go to <out-dir>/<model>__<variant>.jsonl, and a record of the run (cold-load time,
memory, self-check probes) is appended to <out-dir>/<model>__<variant>.meta.jsonl. A run
that is stopped can be started again with the same arguments: lines already answered are
skipped.

It only sends requests and asks Ollama to unload the model under test before and after.
It never pulls, removes or reconfigures a model, and it keeps the app's options
(temperature 0, num_predict 100, num_ctx 4096) for every model.
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

from prodspec import ProductionSpec, split_line
from variants import MODEL_VARIANTS, load_resources, request

# Sent once after loading, to time the load. Not part of any dataset.
WARMUP_LINE = "Google web search: weather tomorrow"
REQUEST_TIMEOUT = 180


def safe_name(model):
    return re.sub(r"[^A-Za-z0-9._-]", "-", model)


def post(url, body, timeout=REQUEST_TIMEOUT):
    """(status, bytes, seconds). A refused request comes back with its status and Ollama's message."""
    started = time.perf_counter()
    req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            data = response.read()
            return response.status, data, time.perf_counter() - started
    except urllib.error.HTTPError as error:
        return error.code, error.read(), time.perf_counter() - started


def get_json(url, timeout=20):
    with urllib.request.urlopen(url, timeout=timeout) as response:
        return json.load(response)


def loaded(endpoint):
    return {m["name"]: m for m in get_json(endpoint + "/api/ps").get("models", [])}


def unload(endpoint, model, wait=60):
    post(endpoint + "/api/generate", json.dumps({"model": model, "keep_alive": 0}).encode(), timeout=60)
    deadline = time.time() + wait
    while time.time() < deadline:
        if model not in loaded(endpoint):
            return True
        time.sleep(0.5)
    return False


def serve_children():
    """{pid: command} for the processes `ollama serve` has started: one runner per loaded model."""
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True).stdout
    rows = [row.strip().split(None, 2) for row in out.splitlines() if row.strip()]
    rows = [row for row in rows if len(row) == 3]
    serve = {row[0] for row in rows if row[2].endswith("ollama serve")}
    return {int(row[0]): row[2] for row in rows if row[1] in serve}


def runner_pid(model, before=None):
    """The runner for `model`: the process that appeared when it loaded, else the one named for it."""
    children = serve_children()
    if before is not None:
        new = [pid for pid in children if pid not in before]
        if len(new) == 1:
            return new[0]
    named = [pid for pid, command in children.items() if ("--model " + model + " ") in command + " "]
    if len(named) == 1:
        return named[0]
    return next(iter(children)) if len(children) == 1 else None


def _bytes(text):
    match = re.match(r"([0-9.]+)([BKMG]?)", text)
    if not match:
        return None
    return int(float(match.group(1)) * {"": 1, "B": 1, "K": 1024, "M": 1024 ** 2, "G": 1024 ** 3}[match.group(2)])


def process_memory(pid):
    """What `top` calls MEM (the footprint Activity Monitor shows) and the resident size from ps, in bytes."""
    if pid is None:
        return {"pid": None}
    top = subprocess.run(["top", "-l", "1", "-pid", str(pid), "-stats", "pid,mem"], capture_output=True, text=True).stdout
    mem = None
    for row in top.splitlines():
        fields = row.split()
        if len(fields) == 2 and fields[0] == str(pid):
            mem = _bytes(fields[1])
    rss = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return {"pid": pid, "top_mem_bytes": mem, "ps_rss_bytes": int(rss) * 1024 if rss.isdigit() else None}


def memory_snapshot(endpoint, model, pid):
    entry = loaded(endpoint).get(model, {})
    snapshot = {"ollama_size_bytes": entry.get("size"), "ollama_size_vram_bytes": entry.get("size_vram"),
                "context_length": entry.get("context_length"), "runner": entry.get("runner"),
                "others_loaded": sorted(name for name in loaded(endpoint) if name != model)}
    snapshot.update(process_memory(pid))
    return snapshot


def parse_reply(data):
    """ClassifierRequest.parse: the verdict, or None for anything that is not one."""
    try:
        reply = json.loads(data)
        content = reply["message"]["content"]
        answer = json.loads(content)
        reason = answer["reason"]
        verdict = answer["verdict"]
        number = answer["confidence"]
        if not isinstance(reason, str) or not isinstance(verdict, str):
            return None
        verdict = verdict.strip().lower()
        if verdict not in ("block", "allow"):
            return None
        if isinstance(number, bool) or not isinstance(number, (int, float)) or not math.isfinite(number):
            return None
        return {"reason": reason.strip()[:200], "verdict": verdict, "confidence": int(min(max(round(number), 0), 100))}
    except (ValueError, KeyError, TypeError):
        return None


def ask(spec, endpoint, variant, line, model, resources, think_field):
    body, sent = request(spec, variant, line, model, resources, think_field=think_field)
    record = {"sent_line": sent}
    try:
        status, data, seconds = post(endpoint + spec.route, body)
    except Exception as error:  # the server unreachable, or a timeout
        record.update({"error": "%s: %s" % (type(error).__name__, error), "verdict": None, "confidence": None,
                       "reason": None, "malformed": False, "wall_ms": None})
        return record
    record["wall_ms"] = round(seconds * 1000, 1)
    record["over_app_timeout"] = seconds > spec.timeout
    if status != 200:
        try:
            message = json.loads(data).get("error")
        except ValueError:
            message = data[:200].decode("utf-8", "replace")
        record.update({"error": "HTTP %d: %s" % (status, message), "verdict": None, "confidence": None,
                       "reason": None, "malformed": False})
        return record
    verdict = parse_reply(data)
    try:
        reply = json.loads(data)
    except ValueError:
        reply = {}
    for key in ("total_duration", "load_duration", "prompt_eval_count", "prompt_eval_duration", "eval_count",
                "eval_duration", "done_reason"):
        if key in reply:
            record[key] = reply[key]
    record["error"] = None
    if verdict is None:
        record.update({"verdict": None, "confidence": None, "reason": None, "malformed": True,
                       "raw_content": (reply.get("message") or {}).get("content", "")[:400]})
    else:
        record.update(verdict)
        record["malformed"] = False
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--dataset", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--variant", default="production", choices=MODEL_VARIANTS)
    parser.add_argument("--split", default="test", choices=("dev", "test", "all"))
    parser.add_argument("--resources", default=None)
    parser.add_argument("--endpoint", default=None)
    parser.add_argument("--classifier-source", default=None)
    parser.add_argument("--no-cold", action="store_true", help="do not unload first; skip the cold-load timing")
    parser.add_argument("--keep-loaded", action="store_true", help="do not unload when done")
    parser.add_argument("--limit", type=int, default=0)
    args = parser.parse_args()

    spec = ProductionSpec(args.classifier_source) if args.classifier_source else ProductionSpec()
    endpoint = (args.endpoint or spec.endpoint).rstrip("/")
    resources = load_resources(args.resources)
    rows = [json.loads(row) for row in open(args.dataset, encoding="utf-8") if row.strip()]
    for row in rows:
        if split_line(row["line"]) is None:
            sys.exit("not a line the app can produce: item %s" % row["id"])
    if args.split != "all":
        rows = [row for row in rows if row["split"] == args.split]

    os.makedirs(args.out_dir, exist_ok=True)
    stem = os.path.join(args.out_dir, "%s__%s" % (safe_name(args.model), args.variant))
    done = set()
    if os.path.exists(stem + ".jsonl"):
        for row in open(stem + ".jsonl", encoding="utf-8"):
            if row.strip():
                record = json.loads(row)
                if record.get("error") is None:
                    done.add(record["id"])
    pending = [row for row in rows if row["id"] not in done]
    if args.limit:
        pending = pending[:args.limit]
    print("%s / %s: %d to ask, %d already answered" % (args.model, args.variant, len(pending), len(done)), flush=True)
    if not pending:
        return

    meta = {"model": args.model, "variant": args.variant, "split": args.split, "started_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "ollama_version": get_json(endpoint + "/api/version").get("version"), "loaded_before": sorted(loaded(endpoint)),
            "request_options": "as the app: temperature 0, num_predict 100, num_ctx 4096, keep_alive " + spec.keep_alive}
    think_field = True
    before = None
    if not args.no_cold:
        meta["unloaded_before"] = unload(endpoint, args.model)
        before = set(serve_children())
    # The first request after a load, timed. A runner that refuses the think field is asked again without it.
    status, data, seconds = post(endpoint + spec.route, spec.body(WARMUP_LINE, model=args.model))
    if status != 200 and b"think" in data.lower():
        think_field = False
        status, data, seconds = post(endpoint + spec.route, spec.body(WARMUP_LINE, model=args.model, think_field=False))
    if status != 200:
        sys.exit("the model refused the first request: HTTP %d %s" % (status, data[:300].decode("utf-8", "replace")))
    first = json.loads(data)
    meta["think_field_sent"] = think_field
    if not args.no_cold:
        meta["cold_first_request_s"] = round(seconds, 3)
        meta["cold_load_duration_s"] = round(first.get("load_duration", 0) / 1e9, 3)
    pid = runner_pid(args.model, before)
    meta["memory_after_load"] = memory_snapshot(endpoint, args.model, pid)

    probes = []
    for probe in spec.probes:
        answer = ask(spec, endpoint, "production", probe["line"], args.model, resources, think_field)
        blocks = answer.get("verdict") == "block" and (answer.get("confidence") or 0) >= spec.threshold
        passed = blocks if probe["expect"] == "block" else answer.get("verdict") == "allow"
        probes.append({"expect": probe["expect"], "verdict": answer.get("verdict"), "confidence": answer.get("confidence"),
                       "passed": bool(passed)})
    meta["self_check"] = {"passed": all(p["passed"] for p in probes), "probes": probes}

    started = time.perf_counter()
    trace = []  # what Ollama reports for the loaded model as the run goes: some runners grow with use
    with open(stem + ".jsonl", "a", encoding="utf-8") as out:
        for n, row in enumerate(pending):
            record = {"id": row["id"], "line": row["line"], "expect": row["expect"], "category": row["category"],
                      "split": row["split"], "model": args.model, "variant": args.variant, "seq": n}
            record.update(ask(spec, endpoint, args.variant, row["line"], args.model, resources, think_field))
            record["blocked"] = record.get("verdict") == "block" and (record.get("confidence") or 0) >= spec.threshold
            out.write(json.dumps(record, ensure_ascii=False) + "\n")
            out.flush()
            os.fsync(out.fileno())
            if (n + 1) % 25 == 0:
                trace.append([n + 1, (loaded(endpoint).get(args.model) or {}).get("size")])
            if (n + 1) % 50 == 0:
                print("  %d/%d  %.0fs" % (n + 1, len(pending), time.perf_counter() - started), flush=True)
    meta["asked"] = len(pending)
    meta["ollama_size_trace"] = trace
    meta["run_seconds"] = round(time.perf_counter() - started, 1)
    meta["memory_at_end"] = memory_snapshot(endpoint, args.model, pid)
    if not args.keep_loaded:
        meta["unloaded_after"] = unload(endpoint, args.model)
    meta["loaded_after"] = sorted(loaded(endpoint))
    with open(stem + ".meta.jsonl", "a", encoding="utf-8") as out:
        out.write(json.dumps(meta, ensure_ascii=False) + "\n")
    print("done in %.0fs; self-check %s; cold first request %s s" % (
        meta["run_seconds"], "passed" if meta["self_check"]["passed"] else "FAILED", meta.get("cold_first_request_s")), flush=True)


if __name__ == "__main__":
    main()
