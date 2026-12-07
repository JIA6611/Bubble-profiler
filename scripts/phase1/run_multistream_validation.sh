#!/usr/bin/env bash
# BubbleScope Phase 1 - run all four multi-stream Activity validation scenarios.
#
# Usage: scripts/phase1/run_multistream_validation.sh [OUT_ROOT]
# Default OUT_ROOT: data/phase1/multistream/<UTC timestamp>

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${ROOT}/build}"
BIN="${BUILD_DIR}/src/phase1/multistream/multistream_validation"
OUT_ROOT="${1:-${ROOT}/data/phase1/multistream/$(date -u +%Y%m%dT%H%M%SZ)}"
LOG_DIR="${ROOT}/reports/phase1/logs"

if [[ ! -x "${BIN}" ]]; then
  echo "missing ${BIN}; build the project first" >&2
  exit 1
fi

mkdir -p "${OUT_ROOT}" "${LOG_DIR}"
LOG="${LOG_DIR}/multistream_validation.log"
: > "${LOG}"

{
  echo "# multi-stream Activity validation"
  echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "out_root=${OUT_ROOT}"
  nvidia-smi --query-gpu=name,driver_version --format=csv,noheader || true
} | tee -a "${LOG}"

for scenario in A B C D; do
  run_dir="${OUT_ROOT}/scenario_${scenario}"
  mkdir -p "${run_dir}"
  echo "== scenario ${scenario} ==" | tee -a "${LOG}"
  "${BIN}" --scenario "${scenario}" --out-dir "${run_dir}" \
    --run-id "multistream_${scenario}_$(date -u +%Y%m%dT%H%M%SZ)" \
    2>&1 | tee -a "${LOG}"
done

python3 "${ROOT}/tests/phase1/validate_multistream.py" --root "${OUT_ROOT}" \
  2>&1 | tee -a "${LOG}"

echo "validation artifacts: ${OUT_ROOT}/validation_summary.json" | tee -a "${LOG}"
