#!/usr/bin/env python3
"""Compares two result files line by line on the same items.

    paired.py --results <dir> --split test [--threshold-a 85] [--threshold-b 85]
              <model>/<variant> <model>/<variant> [more pairs: a b a b ...]

For each pair it prints the difference in miss rate and in false-block rate (second minus
first) with a 95% bootstrap interval over items, and the counts of lines only one of the
two got wrong. With about a hundred lines a side, an interval that spans zero means the
two cannot be told apart on this set. Counts only: no line is printed.
"""
import argparse
import json
import os
import random
import re


def load(results, name, split):
    model, variant = name.split("/")
    path = os.path.join(results, "%s__%s.jsonl" % (re.sub(r"[^A-Za-z0-9._-]", "-", model), variant))
    rows = {}
    for row in open(path, encoding="utf-8"):
        if row.strip():
            record = json.loads(row)
            if (split == "all" or record["split"] == split) and (record["id"] not in rows or record.get("error") is None):
                rows[record["id"]] = record
    return rows


def wrong(record, threshold):
    blocked = record.get("verdict") == "block" and (record.get("confidence") or 0) >= threshold
    return (record["expect"] == "block") != blocked


def rate(items, flags):
    return sum(flags[i] for i in items) / len(items) if items else 0.0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--results", required=True)
    parser.add_argument("--split", default="test", choices=("dev", "test", "all"))
    parser.add_argument("--threshold-a", type=int, default=85)
    parser.add_argument("--threshold-b", type=int, default=85)
    parser.add_argument("--resamples", type=int, default=10000)
    parser.add_argument("--json", default=None, help="also write the figures to this file")
    parser.add_argument("pairs", nargs="+")
    args = parser.parse_args()
    if len(args.pairs) % 2:
        parser.error("give the result files in pairs")
    out = []
    for first, second in zip(args.pairs[0::2], args.pairs[1::2]):
        a, b = load(args.results, first, args.split), load(args.results, second, args.split)
        ids = sorted(set(a) & set(b))
        wa = {i: wrong(a[i], args.threshold_a) for i in ids}
        wb = {i: wrong(b[i], args.threshold_b) for i in ids}
        block = [i for i in ids if a[i]["expect"] == "block"]
        allow = [i for i in ids if a[i]["expect"] == "allow"]
        rng = random.Random(20261129)
        figures = {"a": first, "b": second, "split": args.split, "n_block": len(block), "n_allow": len(allow),
                   "threshold_a": args.threshold_a, "threshold_b": args.threshold_b}
        for label, items in (("miss", block), ("false_block", allow)):
            difference = rate(items, wb) - rate(items, wa)
            samples = []
            for _ in range(args.resamples):
                draw = [items[rng.randrange(len(items))] for _ in items]
                samples.append(rate(draw, wb) - rate(draw, wa))
            samples.sort()
            low, high = samples[int(0.025 * len(samples))], samples[int(0.975 * len(samples)) - 1]
            figures[label] = {"a_wrong": sum(wa[i] for i in items), "b_wrong": sum(wb[i] for i in items),
                              "only_a_wrong": sum(1 for i in items if wa[i] and not wb[i]),
                              "only_b_wrong": sum(1 for i in items if wb[i] and not wa[i]),
                              "difference_b_minus_a": round(difference, 4), "ci95": [round(low, 4), round(high, 4)]}
        out.append(figures)
        print("%s (t=%d)  ->  %s (t=%d), %s split" % (first, args.threshold_a, second, args.threshold_b, args.split))
        for label in ("miss", "false_block"):
            f = figures[label]
            print("  %-11s %d -> %d of %d   difference %+.1f points, 95%% interval %+.1f to %+.1f   only first wrong %d, only second wrong %d" % (
                label, f["a_wrong"], f["b_wrong"], figures["n_block" if label == "miss" else "n_allow"],
                100 * f["difference_b_minus_a"], 100 * f["ci95"][0], 100 * f["ci95"][1], f["only_a_wrong"], f["only_b_wrong"]))
    if args.json:
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump(out, f, indent=1)


if __name__ == "__main__":
    main()
