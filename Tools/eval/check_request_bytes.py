#!/usr/bin/env python3
"""Checks that prodspec.py builds the same bytes as the Swift code.

Compiles reference/main.swift with the app's classifier sources into a
temporary directory, feeds it every line of the dataset, and compares each
request body with the one prodspec.py builds.

    check_request_bytes.py <dataset.jsonl>
"""
import json
import os
import subprocess
import sys
import tempfile

from prodspec import HERE, ProductionSpec, quoted, subject_fields


def main():
    dataset = sys.argv[1]
    spec = ProductionSpec()
    core = os.path.dirname(spec.source_path)
    lines = [json.loads(row)["line"] for row in open(dataset, encoding="utf-8") if row.strip()]
    lines += [probe["line"] for probe in spec.probes]
    with tempfile.TemporaryDirectory() as tmp:
        binary = os.path.join(tmp, "dumpbody")
        subprocess.run(["swiftc", "-O", os.path.join(core, "Classifier.swift"), os.path.join(core, "ClassifierSubject.swift"),
                        os.path.join(core, "AdultHosts.swift"), os.path.join(HERE, "reference", "main.swift"), "-o", binary],
                       check=True)
        rows = "".join("\t".join(subject_fields(line)) + "\n" for line in lines)
        out = subprocess.run([binary], input=rows.encode("utf-8"), stdout=subprocess.PIPE, check=True).stdout
    got = out.split(b"\n")
    wrong = 0
    if got[0] != quoted(spec.system_prompt).encode("utf-8"):
        wrong += 1
        print("system prompt differs")
    for line, reference in zip(lines, got[1:]):
        if spec.body(line) != reference:
            wrong += 1
            print("body differs for item with %d characters" % len(line))
    if len(got) - 2 != len(lines):
        wrong += 1
        print("reference printed %d bodies for %d lines" % (len(got) - 2, len(lines)))
    print("%d lines compared, %d differ" % (len(lines), wrong))
    sys.exit(1 if wrong else 0)


if __name__ == "__main__":
    main()
