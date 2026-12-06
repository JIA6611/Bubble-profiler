#!/usr/bin/env bash
# Task 7 overhead experiment: no-profiling baseline vs CUPTI Activity.
#
# PM Sampling and Activity+PM configurations cannot run while counter access is
# blocked; they are intentionally absent rather than replaced by simulated data.
#
# Usage: scripts/phase0/run_overhead_experiment.sh [RUNS]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNS="${1:-10}"
REPS=5
GAP_US=5000
OUT="${ROOT}/data/phase0/processed/overhead_m6"
LOGS="${ROOT}/reports/phase0/logs"
BUILD="${ROOT}/build"

if (( RUNS < 10 )); then
  echo "RUNS must be >= 10, got ${RUNS}" >&2
  exit 2
fi

mkdir -p "${OUT}/none" "${OUT}/activity"
: > "${LOGS}/m6_overhead_none.log"
: > "${LOGS}/m6_overhead_activity.log"

# Interleave configurations so slow host drift affects both similarly.
for i in $(seq 1 "${RUNS}"); do
  run_dir="${OUT}/none/run_${i}"
  rm -rf "${run_dir}"
  "${BUILD}/src/phase0/workload/workload_runner" \
    --out "${run_dir}" --reps "${REPS}" --gap-us "${GAP_US}" \
    >> "${LOGS}/m6_overhead_none.log" 2>&1

  run_dir="${OUT}/activity/run_${i}"
  rm -rf "${run_dir}"
  mkdir -p "${run_dir}"
  "${BUILD}/src/phase0/activity_collector/activity_collector" \
    --out "${run_dir}" --reps "${REPS}" --gap-us "${GAP_US}" \
    >> "${LOGS}/m6_overhead_activity.log" 2>&1
  python3 "${ROOT}/tests/phase0/validate_activity_trace.py" \
    --trace "${run_dir}/activity_trace.csv" \
    --summary "${run_dir}/activity_summary.json" \
    --phases "${run_dir}/host_phases.csv" \
    --reps "${REPS}" --gap-us "${GAP_US}" \
    >> "${LOGS}/m6_overhead_activity.log" 2>&1
done

echo "completed ${RUNS} baseline and ${RUNS} Activity runs under ${OUT}"
