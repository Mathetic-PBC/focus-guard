#!/usr/bin/env bash
# Puts fixed tables of pages for both questions (Adult, and Games/Entertainment/
# Social), and the self-check probes, to the local model
# (Ollama at localhost:11434 unless FOCUSGUARD_MODEL_ENDPOINT says otherwise)
# and prints each verdict. Use it after changing the classifier's prompt, its
# policy texts or its model. It only sends requests: it never pulls, removes
# or reconfigures a model.
#
#   Tools/try-classifier.sh
#   FOCUSGUARD_MODEL=other:tag Tools/try-classifier.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/Core"
set +e
output="$(FOCUSGUARD_LIVE_MODEL=1 swift test --filter LiveClassifierTests 2>&1)"
status=$?
set -e
printf '%s\n' "$output" | grep -E '^(\||probe |tuned: |held-out: |  Google |  Reddit |Test Case .*(passed|failed|skipped)|.*error:|Executed)' || true
exit "$status"
