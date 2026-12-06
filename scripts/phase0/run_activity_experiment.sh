#!/usr/bin/env bash
# BubbleScope Phase 0 M3 - run and validate one CUPTI Activity collection.
#
# Usage: scripts/phase0/run_activity_experiment.sh OUT_DIR [REPS] [GAP_US]
#
# Requires a completed build:
#   cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
#   cmake --build build -j"$(nproc)"

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BIN="${REPO_ROOT}/build/src/phase0/activity_collector/activity_collector"
OUT_DIR="${1:?usage: run_activity_experiment.sh OUT_DIR [REPS] [GAP_US]}"
REPS="${2:-5}"
GAP_US="${3:-5000}"

if [ ! -x "${BIN}" ]; then
  echo "error: ${BIN} not found; build first" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
"${BIN}" --out "${OUT_DIR}" --reps "${REPS}" --gap-us "${GAP_US}"

python3 "${REPO_ROOT}/tests/phase0/validate_activity_trace.py" \
  --trace "${OUT_DIR}/activity_trace.csv" \
  --summary "${OUT_DIR}/activity_summary.json" \
  --phases "${OUT_DIR}/host_phases.csv" \
  --reps "${REPS}" \
  --gap-us "${GAP_US}"
