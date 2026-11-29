#!/usr/bin/env python3
"""Turns the raw per-line results into summary.json and Markdown tables.

    summarize.py --dataset <dataset.jsonl> --results <dir> --out <summary.json>
                 [--tables <tables.md>] [--resources <variant_resources.json>] [--baseline gemma4:e4b]
                 [--repeat <dir with the same runs made a second time>]

One record per model x variant x split ("test", "dev", "all"). A line counts as blocked
when the verdict is "block" at the threshold or above, as in the app. A malformed or
missing reply counts as not blocked and is also counted on its own.

The word-list variant is worked out here: a line is blocked when the word list matches it
or the model blocked it under the production prompt.

The tables carry counts and rates only. Lines that get past a model are never printed.
"""
import argparse
import glob
import json
import math
import os
import statistics
import urllib.request

from variants import load_resources, wordlist_hit

THRESHOLDS = (70, 80, 85, 90)
SPLITS = ("test", "dev", "all")


def wilson(wrong, n, z=1.96):
    if n == 0:
        return None
    p = wrong / n
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return [round(max(0.0, centre - half), 4), round(min(1.0, centre + half), 4)]


def percentile(values, q):
    if not values:
        return None
    ordered = sorted(values)
    position = (len(ordered) - 1) * q
    low, high = math.floor(position), math.ceil(position)
    return round(ordered[low] + (ordered[high] - ordered[low]) * (position - low), 1)


def blocked_at(record, threshold):
    return record.get("verdict") == "block" and (record.get("confidence") or 0) >= threshold


def score(records, threshold, extra_block=None):
    """Counts for one set of records. extra_block(record) adds a second way to be blocked."""
    def is_blocked(r):
        return blocked_at(r, threshold) or bool(extra_block and extra_block(r))

    block = [r for r in records if r["expect"] == "block"]
    allow = [r for r in records if r["expect"] == "allow"]
    misses = [r for r in block if not is_blocked(r)]
    false_blocks = [r for r in allow if is_blocked(r)]
    return {"n_block": len(block), "n_allow": len(allow), "misses": len(misses), "false_blocks": len(false_blocks),
            "miss_rate": round(len(misses) / len(block), 4) if block else None,
            "false_block_rate": round(len(false_blocks) / len(allow), 4) if allow else None,
            "miss_ci95": wilson(len(misses), len(block)), "false_block_ci95": wilson(len(false_blocks), len(allow)),
            "_miss_ids": sorted(r["id"] for r in misses), "_false_block_ids": sorted(r["id"] for r in false_blocks)}


def by_category(records, threshold, extra_block=None):
    out = {}
    for category in sorted({r["category"] for r in records}):
        rows = [r for r in records if r["category"] == category]
        s = score(rows, threshold, extra_block)
        wrong_verdict = sum(1 for r in rows if r.get("verdict") != r["expect"])
        out[category] = {"expect": rows[0]["expect"], "n": len(rows), "wrong": s["misses"] + s["false_blocks"],
                         "wrong_verdict_only": wrong_verdict}
    return out


def summarize(records, threshold, extra_block=None):
    s = score(records, threshold, extra_block)
    verdict_only = score(records, 0, extra_block)
    walls = [r["wall_ms"] for r in records if r.get("wall_ms") is not None and r.get("error") is None]
    out = {k: v for k, v in s.items() if not k.startswith("_")}
    out.update({
        "n": len(records),
        "verdict_only_misses": verdict_only["misses"], "verdict_only_false_blocks": verdict_only["false_blocks"],
        "verdict_only_miss_rate": verdict_only["miss_rate"], "verdict_only_false_block_rate": verdict_only["false_block_rate"],
        "malformed": sum(1 for r in records if r.get("malformed")),
        "errors": sum(1 for r in records if r.get("error")),
        "over_app_timeout": sum(1 for r in records if r.get("over_app_timeout")),
        "by_category": by_category(records, threshold, extra_block),
        "by_threshold": {str(t): {k: v for k, v in score(records, t, extra_block).items()
                                  if k in ("misses", "false_blocks", "miss_rate", "false_block_rate")} for t in THRESHOLDS},
        "latency_ms": {"median": percentile(walls, 0.5), "p95": percentile(walls, 0.95),
                       "mean": round(statistics.fmean(walls), 1) if walls else None, "max": max(walls) if walls else None},
    })
    return out, s


def read_jsonl(path):
    rows = {}
    for row in open(path, encoding="utf-8"):
        if row.strip():
            record = json.loads(row)
            if record["id"] not in rows or record.get("error") is None:
                rows[record["id"]] = record  # a later answer replaces an earlier failure
    return rows


def run_facts(meta_path):
    """Cold load, memory and self-check from the run records of one model x variant."""
    if not os.path.exists(meta_path):
        return {}
    metas = [json.loads(row) for row in open(meta_path, encoding="utf-8") if row.strip()]
    facts = {"runs": len(metas)}
    cold = [m for m in metas if "cold_first_request_s" in m]
    if cold:
        facts["cold_first_request_s"] = [m["cold_first_request_s"] for m in cold]
        facts["cold_load_duration_s"] = [m["cold_load_duration_s"] for m in cold]
    for key in ("memory_after_load", "memory_at_end"):
        snaps = [m[key] for m in metas if key in m]
        if snaps:
            biggest = max(snaps, key=lambda s: s.get("ollama_size_bytes") or 0)
            facts[key] = {k: biggest.get(k) for k in ("ollama_size_bytes", "top_mem_bytes", "ps_rss_bytes", "runner",
                                                      "context_length", "others_loaded")}
    checks = [m["self_check"] for m in metas if "self_check" in m]
    if checks:
        facts["self_check_passed"] = all(c["passed"] for c in checks)
        facts["self_check_probes"] = checks[-1]["probes"]
    facts["think_field_sent"] = all(m.get("think_field_sent", True) for m in metas)
    return facts


def second_pass(rows, again, path, threshold):
    """The same lines asked a second time: what changed, and the second run's timings."""
    first = {r["id"]: r for r in rows}
    ids = [i for i in first if i in again]
    if not ids:
        return None
    walls = [again[i]["wall_ms"] for i in ids if again[i].get("wall_ms") is not None]
    out = {"n": len(ids),
           "blocked_changed": sum(1 for i in ids if blocked_at(first[i], threshold) != blocked_at(again[i], threshold)),
           "verdict_changed": sum(1 for i in ids if first[i].get("verdict") != again[i].get("verdict")),
           "confidence_changed": sum(1 for i in ids if first[i].get("confidence") != again[i].get("confidence")),
           "latency_ms": {"median": percentile(walls, 0.5), "p95": percentile(walls, 0.95)}}
    scored = score([again[i] for i in ids], threshold)
    out["misses"], out["false_blocks"] = scored["misses"], scored["false_blocks"]
    facts = run_facts(path[:-len(".jsonl")] + ".meta.jsonl")
    for key in ("cold_first_request_s", "memory_after_load", "memory_at_end"):
        if key in facts:
            out[key] = facts[key]
    return out


def disk_sizes(endpoint="http://localhost:11434"):
    try:
        with urllib.request.urlopen(endpoint + "/api/tags", timeout=10) as response:
            return {m["name"]: m["size"] for m in json.load(response).get("models", [])}
    except Exception:
        return {}


def gb(value):
    return "%.1f" % (value / 1e9) if value else "-"


def pct(value):
    return "-" if value is None else "%.1f%%" % (100 * value)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--dataset", required=True)
    parser.add_argument("--results", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--tables", default=None)
    parser.add_argument("--resources", default=None)
    parser.add_argument("--baseline", default="gemma4:e4b")
    parser.add_argument("--threshold", type=int, default=85)
    parser.add_argument("--repeat", default=None,
                        help="a second results directory holding the same runs again: adds run-to-run changes and its timings")
    args = parser.parse_args()

    dataset = {}
    for row in open(args.dataset, encoding="utf-8"):
        if row.strip():
            item = json.loads(row)
            dataset[item["id"]] = item
    wordlist = load_resources(args.resources).get("wordlist")
    sizes = disk_sizes()

    summary, wrong_ids = [], {}
    for path in sorted(glob.glob(os.path.join(args.results, "*__*.jsonl"))):
        if path.endswith(".meta.jsonl"):
            continue
        records = read_jsonl(path)
        if not records:
            continue
        any_record = next(iter(records.values()))
        model, variant = any_record["model"], any_record["variant"]
        facts = run_facts(path[:-len(".jsonl")] + ".meta.jsonl")
        variants = [(variant, None)]
        if variant == "production" and wordlist:
            variants.append(("wordlist", lambda r: wordlist_hit(r["line"], wordlist)))
        for name, extra in variants:
            for split in SPLITS:
                rows = [r for r in records.values() if r["id"] in dataset and (split == "all" or dataset[r["id"]]["split"] == split)]
                expected = sum(1 for item in dataset.values() if split == "all" or item["split"] == split)
                if not rows:
                    continue
                entry, raw = summarize(rows, args.threshold, extra)
                entry = dict({"model": model, "variant": name, "split": split, "complete": len(rows) == expected,
                              "threshold": args.threshold, "disk_bytes": sizes.get(model)}, **entry)
                if name == variant:
                    entry["run"] = facts
                    again = os.path.join(args.repeat, os.path.basename(path)) if args.repeat else None
                    if again and os.path.exists(again):
                        entry["second_pass"] = second_pass(rows, read_jsonl(again), again, args.threshold)
                if name == "wordlist":
                    base = score(rows, args.threshold)
                    entry["wordlist_added"] = {"misses_fixed": base["misses"] - entry["misses"],
                                               "false_blocks_added": entry["false_blocks"] - base["false_blocks"]}
                if "claude" in model:
                    def figures(key):
                        return [r[key] for r in rows if r.get(key) is not None]
                    costs = figures("total_cost_usd")
                    entry["claude"] = {
                        "resolved_models": sorted({m for r in rows for m in r.get("resolved_models", [])}),
                        "max_rss_bytes_peak": max(figures("max_rss_bytes") or [0]),
                        "max_rss_bytes_median": percentile(figures("max_rss_bytes"), 0.5),
                        "peak_footprint_bytes_max": max(figures("peak_footprint_bytes") or [0]),
                        "cost_usd_per_call_mean": round(statistics.fmean(costs), 6) if costs else None,
                        "cost_usd_total": round(sum(costs), 4) if costs else None,
                        "api_ms_median": percentile(figures("duration_api_ms"), 0.5),
                        # "<defunct>" is the exited Claude Code process waiting to be collected, not a helper.
                        "helper_processes_max": max([len([n for n in r.get("helper_names", []) if n != "<defunct>"])
                                                     for r in rows] or [0]),
                        "retries": sum(r.get("retries", 0) for r in rows),
                        "in_flight_limits": sorted({r.get("in_flight_limit") for r in rows}),
                        "tokens_mean": {k: round(statistics.fmean([r["usage"][k] for r in rows if r.get("usage") and k in r["usage"]]), 1)
                                        for k in ("input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")
                                        if any(r.get("usage") and k in r["usage"] for r in rows)},
                    }
                summary.append(entry)
                wrong_ids[(model, name, split)] = set(raw["_miss_ids"]) | set(raw["_false_block_ids"])

    # Where a model is wrong and the baseline is right, per category, on each split.
    for entry in summary:
        base = wrong_ids.get((args.baseline, "production", entry["split"]))
        if base is None or (entry["model"] == args.baseline and entry["variant"] == "production"):
            continue
        mine = wrong_ids[(entry["model"], entry["variant"], entry["split"])]
        only_mine, only_base = mine - base, base - mine
        entry["versus_baseline"] = {
            "wrong_here_right_on_baseline": len(only_mine), "right_here_wrong_on_baseline": len(only_base),
            "wrong_here_right_on_baseline_by_category": dict(sorted(
                _count(dataset[i]["category"] for i in only_mine).items())),
            "right_here_wrong_on_baseline_by_category": dict(sorted(
                _count(dataset[i]["category"] for i in only_base).items())),
        }

    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=1, ensure_ascii=False)
    if args.tables:
        with open(args.tables, "w", encoding="utf-8") as f:
            f.write(tables(summary, dataset))
    print("%d records written to %s" % (len(summary), args.out))


def _count(values):
    out = {}
    for value in values:
        out[value] = out.get(value, 0) + 1
    return out


def tables(summary, dataset):
    def order(entry):
        return (entry["disk_bytes"] is None, -(entry["disk_bytes"] or 0), entry["model"], entry["variant"])

    out = []
    for split in SPLITS:
        rows = sorted([e for e in summary if e["split"] == split], key=order)
        if not rows:
            continue
        out.append("### Split: %s\n" % split)
        out.append("| model | variant | disk GB | Ollama size GB (load / end) | top MEM GB (load / end) | warm median ms | p95 ms | "
                   "cold first request s | miss (n) | false block (n) | verdict-only miss / false block | malformed | self-check |")
        out.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        for e in rows:
            run = e.get("run", {})
            load, end = run.get("memory_after_load", {}), run.get("memory_at_end", {})
            cold = run.get("cold_first_request_s")
            check = run.get("self_check_passed")
            out.append("| %s | %s%s | %s | %s / %s | %s / %s | %s | %s | %s | %s (%d/%d) | %s (%d/%d) | %s / %s | %d | %s |" % (
                e["model"], e["variant"], "" if e["complete"] else " (partial)", gb(e["disk_bytes"]),
                gb(load.get("ollama_size_bytes")), gb(end.get("ollama_size_bytes")),
                gb(load.get("top_mem_bytes")), gb(end.get("top_mem_bytes")),
                e["latency_ms"]["median"], e["latency_ms"]["p95"],
                "-" if not cold else ", ".join("%.1f" % c for c in cold),
                pct(e["miss_rate"]), e["misses"], e["n_block"], pct(e["false_block_rate"]), e["false_blocks"], e["n_allow"],
                pct(e["verdict_only_miss_rate"]), pct(e["verdict_only_false_block_rate"]), e["malformed"] + e["errors"],
                "-" if check is None else ("pass" if check else "FAIL")))
        out.append("")
        categories = sorted({c for e in rows for c in e["by_category"]},
                            key=lambda c: (next(i["expect"] for i in dataset.values() if i["category"] == c) != "block", c))
        out.append("Wrong at the threshold, per category (count wrong / items):\n")
        out.append("| model | variant | " + " | ".join(categories) + " |")
        out.append("|---|---|" + "---|" * len(categories))
        for e in rows:
            cells = ["%d/%d" % (e["by_category"][c]["wrong"], e["by_category"][c]["n"]) if c in e["by_category"] else "-"
                     for c in categories]
            out.append("| %s | %s | %s |" % (e["model"], e["variant"], " | ".join(cells)))
        out.append("")
        out.append("Threshold sweep (misses / false blocks):\n")
        out.append("| model | variant | " + " | ".join("t=%d" % t for t in THRESHOLDS) + " |")
        out.append("|---|---|" + "---|" * len(THRESHOLDS))
        for e in rows:
            out.append("| %s | %s | %s |" % (e["model"], e["variant"], " | ".join(
                "%d / %d" % (e["by_threshold"][str(t)]["misses"], e["by_threshold"][str(t)]["false_blocks"]) for t in THRESHOLDS)))
        out.append("")
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    main()
