#!/usr/bin/env bash
# Runs run_ollama.py for several models, one after another, each unloaded
# before the next starts so two models under test are never in memory together.
#
#   run_models.sh <dataset.jsonl> <out-dir> <variant> <split> <model> [<model> ...]
#
# FOCUSGUARD_EVAL_RESOURCES names the variant resources file, when a variant needs one.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dataset="$1"; out="$2"; variant="$3"; split="$4"; shift 4
export PYTHONDONTWRITEBYTECODE=1
for model in "$@"; do
  python3 "$HERE/run_ollama.py" --dataset "$dataset" --out-dir "$out" --model "$model" \
    --variant "$variant" --split "$split" ${FOCUSGUARD_EVAL_RESOURCES:+--resources "$FOCUSGUARD_EVAL_RESOURCES"} \
    || echo "FAILED: $model / $variant"
done
