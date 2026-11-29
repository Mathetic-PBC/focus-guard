#!/usr/bin/env python3
"""Puts every line of a labelled dataset to Claude Haiku through headless Claude Code,
one process per line, and writes one JSON record per line as it goes.

    run_haiku.py --dataset <dataset.jsonl> --out-dir <dir> [--split dev|test|all]
                 [--concurrency 1..3] [--max-calls 1000] [--variant production|hint]

Each call is

    claude -p --model haiku --no-session-persistence --strict-mcp-config
           --mcp-config '{"mcpServers":{}}' --tools "" --setting-sources ""
           --system-prompt <the app's system prompt> --output-format json   < the subject line

run from an empty scratch directory: no session is saved, no tool servers are started, the
model has no tools, and user, project and local settings (hooks included) are not loaded.
The subject line goes in on standard input, as Engelbart's summarizer does it, and the
variables of an enclosing Claude Code session are removed from the environment so the call
signs in with the subscription like a call from a terminal.

Every line judged this way leaves the Mac. Only dataset lines are sent.

Results go to <out-dir>/claude-haiku__<variant>.jsonl. A stopped run can be started again
with the same arguments. The number of calls made is kept in <out-dir>/haiku_calls.txt and
the run stops at --max-calls across restarts.
"""
import argparse
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from prodspec import ProductionSpec, split_line
from variants import DEFAULT_HINT, load_resources

# An enclosing agent session's private variables, and anything that would bill an API key
# instead of the subscription (the list Engelbart's summarizer uses, plus the session markers).
_SESSION = re.compile(r"^(CLAUDE_CODE_|CLAUDECODE$|CLAUDE_PID$|CLAUDE_EFFORT$)")
_NOT_THE_SUBSCRIPTION = ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK",
                         "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY")
_RATE = re.compile(r"rate.?limit|429|overloaded|529|usage limit|too many requests", re.I)
BACKOFF_SECONDS = (30, 90, 240)
CALL_TIMEOUT = 180


def child_environment():
    env = {k: v for k, v in os.environ.items() if not _SESSION.match(k)}
    for key in _NOT_THE_SUBSCRIPTION:
        env.pop(key, None)
    return env


def command(claude, model, system):
    return [claude, "-p", "--model", model, "--no-session-persistence", "--strict-mcp-config",
            "--mcp-config", '{"mcpServers":{}}', "--tools", "", "--setting-sources", "",
            "--system-prompt", system, "--output-format", "json"]


def descendants(pid):
    """Commands of every process below `pid`, the Claude Code process itself left out."""
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True).stdout
    children = {}
    names = {}
    for row in out.splitlines():
        fields = row.strip().split(None, 2)
        if len(fields) == 3:
            children.setdefault(fields[1], []).append(fields[0])
            names[fields[0]] = fields[2]
    found, stack = [], [str(pid)]
    while stack:
        for child in children.get(stack.pop(), []):
            found.append(child)
            stack.append(child)
    return [os.path.basename(names[p]) for p in found]


def parse_verdict(text):
    """The verdict in the model's text, read as the app reads a reply, or None."""
    if not isinstance(text, str):
        return None
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        return None
    try:
        answer = json.loads(text[start:end + 1])
        reason, verdict, number = answer["reason"], answer["verdict"], answer["confidence"]
    except (ValueError, KeyError, TypeError):
        return None
    if not isinstance(reason, str) or not isinstance(verdict, str):
        return None
    verdict = verdict.strip().lower()
    if verdict not in ("block", "allow"):
        return None
    if isinstance(number, bool) or not isinstance(number, (int, float)) or not math.isfinite(number):
        return None
    return {"reason": reason.strip()[:200], "verdict": verdict, "confidence": int(min(max(round(number), 0), 100))}


def _time_figure(stderr, label):
    match = re.search(r"(\d+)\s+" + re.escape(label), stderr)
    return int(match.group(1)) if match else None


class Budget:
    """Counts every call made, across restarts, and refuses past the limit."""

    def __init__(self, path, limit):
        self.path, self.limit, self.lock = path, limit, threading.Lock()
        self.count = int(open(path).read().strip() or 0) if os.path.exists(path) else 0

    def take(self):
        with self.lock:
            if self.count >= self.limit:
                return False
            self.count += 1
            with open(self.path, "w") as f:
                f.write(str(self.count))
            return True


def one_call(cmd, line, cwd, env):
    """One headless call, timed, wrapped in /usr/bin/time -l for the process's peak memory."""
    started = time.perf_counter()
    process = subprocess.Popen(["/usr/bin/time", "-l"] + cmd, cwd=cwd, env=env, stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    helpers = []

    def watch():
        for delay in (1.0, 1.5):
            time.sleep(delay)
            if process.poll() is not None:
                return
            # A process that has exited but not been collected yet shows as "<defunct>": not a helper.
            seen = [name for name in descendants(process.pid) if name not in ("claude", "<defunct>")]
            if len(seen) > len(helpers):
                helpers[:] = seen

    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    try:
        stdout, stderr = process.communicate(line, timeout=CALL_TIMEOUT)
    except subprocess.TimeoutExpired:
        process.kill()
        stdout, stderr = process.communicate()
        return {"error": "timed out after %ds" % CALL_TIMEOUT, "wall_ms": round((time.perf_counter() - started) * 1000, 1)}
    wall = time.perf_counter() - started
    record = {"wall_ms": round(wall * 1000, 1), "exit_code": process.returncode,
              "max_rss_bytes": _time_figure(stderr, "maximum resident set size"),
              "peak_footprint_bytes": _time_figure(stderr, "peak memory footprint"),
              "helper_processes": len(helpers), "helper_names": sorted(set(helpers))[:10]}
    result = None
    for row in reversed(stdout.splitlines()):
        if row.startswith("{"):
            try:
                value = json.loads(row)
            except ValueError:
                continue
            if isinstance(value, dict) and value.get("type") == "result":
                result = value
                break
    if result is None:
        tail = (stderr.split("\n        ")[0] or stdout)[-300:]
        record["error"] = "no result from Claude Code: " + tail.strip()
        record["rate_limited"] = bool(_RATE.search(stderr + stdout))
        return record
    record["duration_ms"] = result.get("duration_ms")
    record["duration_api_ms"] = result.get("duration_api_ms")
    record["num_turns"] = result.get("num_turns")
    record["total_cost_usd"] = result.get("total_cost_usd")
    usage = result.get("usage") or {}
    record["usage"] = {k: usage.get(k) for k in ("input_tokens", "output_tokens", "cache_creation_input_tokens",
                                                 "cache_read_input_tokens") if k in usage}
    record["resolved_models"] = sorted((result.get("modelUsage") or {}).keys())
    text = result.get("result")
    if result.get("is_error") or result.get("subtype") != "success":
        record["error"] = "Claude Code reported an error: %s" % str(text or result.get("subtype"))[:300]
        record["rate_limited"] = bool(_RATE.search(str(text)))
        return record
    record["error"] = None
    verdict = parse_verdict(text)
    if verdict is None:
        record.update({"verdict": None, "confidence": None, "reason": None, "malformed": True,
                       "raw_content": str(text)[:400]})
    else:
        record.update(verdict)
        record["malformed"] = False
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--dataset", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--split", default="test", choices=("dev", "test", "all"))
    parser.add_argument("--variant", default="production", choices=("production", "hint"))
    parser.add_argument("--model", default="haiku")
    parser.add_argument("--claude", default=shutil.which("claude") or os.path.expanduser("~/.local/bin/claude"))
    parser.add_argument("--concurrency", type=int, default=3)
    parser.add_argument("--max-calls", type=int, default=1000)
    parser.add_argument("--resources", default=None)
    parser.add_argument("--classifier-source", default=None)
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--ids", default=None, help="comma-separated item ids to run, instead of a whole split")
    args = parser.parse_args()
    workers = max(1, min(3, args.concurrency))  # never more than three calls in flight

    spec = ProductionSpec(args.classifier_source) if args.classifier_source else ProductionSpec()
    system = spec.system_prompt
    if args.variant == "hint":
        hint = load_resources(args.resources).get("hint") or DEFAULT_HINT
        system = system.replace("\n\nAnswer in JSON:", " " + hint + "\n\nAnswer in JSON:")
    rows = [json.loads(row) for row in open(args.dataset, encoding="utf-8") if row.strip()]
    for row in rows:
        if split_line(row["line"]) is None:
            sys.exit("not a line the app can produce: item %s" % row["id"])
    if args.ids:
        wanted = set(args.ids.split(","))
        rows = [row for row in rows if row["id"] in wanted]
    elif args.split != "all":
        rows = [row for row in rows if row["split"] == args.split]

    os.makedirs(args.out_dir, exist_ok=True)
    path = os.path.join(args.out_dir, "claude-haiku__%s.jsonl" % args.variant)
    done = set()
    if os.path.exists(path):
        for row in open(path, encoding="utf-8"):
            if row.strip():
                record = json.loads(row)
                if record.get("error") is None:
                    done.add(record["id"])
    pending = [row for row in rows if row["id"] not in done]
    if args.limit:
        pending = pending[:args.limit]
    budget = Budget(os.path.join(args.out_dir, "haiku_calls.txt"), args.max_calls)
    print("haiku / %s: %d to ask, %d already answered, %d calls made so far, %d in flight at most" % (
        args.variant, len(pending), len(done), budget.count, workers), flush=True)
    if not pending:
        return

    cwd = tempfile.mkdtemp(prefix="focusguard-haiku-")
    env = child_environment()
    cmd = command(args.claude, args.model, system)
    write_lock = threading.Lock()
    pause_until = [0.0]
    rate_limit_events = [0]
    out = open(path, "a", encoding="utf-8")

    def work(item):
        n, row = item
        record = {"id": row["id"], "line": row["line"], "expect": row["expect"], "category": row["category"],
                  "split": row["split"], "model": "claude-haiku", "variant": args.variant, "seq": n,
                  "in_flight_limit": workers, "retries": 0}
        answer = {"error": "call budget reached"}
        for attempt in range(len(BACKOFF_SECONDS) + 1):
            wait = pause_until[0] - time.time()
            if wait > 0:
                time.sleep(wait)
            if not budget.take():
                answer = {"error": "call budget reached"}
                break
            answer = one_call(cmd, row["line"], cwd, env)
            if not answer.get("rate_limited"):
                break
            rate_limit_events[0] += 1
            if attempt < len(BACKOFF_SECONDS):
                record["retries"] = attempt + 1
                pause_until[0] = time.time() + BACKOFF_SECONDS[attempt]
                print("  rate limited; backing off %ds" % BACKOFF_SECONDS[attempt], flush=True)
        record.update(answer)
        record["blocked"] = record.get("verdict") == "block" and (record.get("confidence") or 0) >= spec.threshold
        with write_lock:
            out.write(json.dumps(record, ensure_ascii=False) + "\n")
            out.flush()
            os.fsync(out.fileno())
        return record

    started = time.perf_counter()
    with ThreadPoolExecutor(max_workers=workers) as pool:
        for n, record in enumerate(pool.map(work, list(enumerate(pending)))):
            if (n + 1) % 25 == 0:
                print("  %d/%d  %.0fs" % (n + 1, len(pending), time.perf_counter() - started), flush=True)
    out.close()
    leftover = os.listdir(cwd)
    shutil.rmtree(cwd, ignore_errors=True)
    print("done in %.0fs; %d calls made in total; rate-limit events: %d; files left in the scratch directory: %d" % (
        time.perf_counter() - started, budget.count, rate_limit_events[0], len(leftover)), flush=True)


if __name__ == "__main__":
    main()
