#!/usr/bin/env bash
# BubbleScope Phase 1 - M0.3 harness validation.
#
# Runs the reference configs (none/activity, serial/concurrent, compute/memory/
# tiny, explicit and auto-calibrated repetitions), validates every output, and
# runs the negative configuration tests.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${ROOT}/build}"
BIN="${BUILD_DIR}/src/phase1/runner/benchmark_runner"
OUT_ROOT="${1:-${ROOT}/data/phase1/harness_runs/$(date -u +%Y%m%dT%H%M%SZ)}"
LOG_DIR="${ROOT}/reports/phase1/logs"

if [[ ! -x "${BIN}" ]]; then
  echo "missing ${BIN}; build the project first" >&2
  exit 1
fi

mkdir -p "${OUT_ROOT}" "${LOG_DIR}"
LOG="${LOG_DIR}/harness_validation.log"
: > "${LOG}"

configs=(
  compute_serial_none
  compute_serial_activity
  compute_concurrent_activity
  memory_concurrent_activity
  tiny_serial_activity
  compute_auto_calibration
)

{
  echo "# harness validation"
  echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "out_root=${OUT_ROOT}"
} | tee -a "${LOG}"

for name in "${configs[@]}"; do
  out_dir="${OUT_ROOT}/${name}"
  mkdir -p "${out_dir}"
  echo "== ${name} ==" | tee -a "${LOG}"
  "${BIN}" --config "${ROOT}/configs/phase1/${name}.json" \
    --out "${out_dir}" 2>&1 | tee -a "${LOG}"
done

python3 "${ROOT}/tests/phase1/validate_harness.py" --root "${OUT_ROOT}" \
  2>&1 | tee -a "${LOG}"
python3 "${ROOT}/tests/phase1/test_config_validation.py" "${BIN}" \
  2>&1 | tee -a "${LOG}"
