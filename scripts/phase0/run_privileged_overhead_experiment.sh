#!/usr/bin/env bash
# Task 7 completion: four-configuration overhead matrix with privileged counters.
#
# The host keeps RmProfilingAdminOnly=1. PM Sampling and Activity+PM runs are
# executed as root inside a Docker container with --privileged and GPU access,
# explicitly authorized by the project owner on 2026-12-07. No host driver or
# system configuration is changed.
#
# Configurations, interleaved per iteration:
#   none     : workload_runner
#   activity : activity_collector
#   pm       : pm_sampling_collector (root container)
#   both     : dual_collector (root container)
#
# Usage: scripts/phase0/run_privileged_overhead_experiment.sh [RUNS]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNS="${1:-10}"
REPS=5
GAP_US=5000
INTERVAL_NS=100000
MAX_SAMPLES=10000
OUT="${ROOT}/data/phase0/processed/overhead_m7"
LOGS="${ROOT}/reports/phase0/logs"
BUILD="${ROOT}/build"
IMAGE="${BUBBLESCOPE_DOCKER_IMAGE:-nvcr.io/nvidia/k8s/dcgm-exporter:latest}"
LOADER="/host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"
LIBPATH="/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib"
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"

if (( RUNS < 10 )); then
  echo "RUNS must be >= 10, got ${RUNS}" >&2
  exit 2
fi

for binary in \
  "${BUILD}/src/phase0/workload/workload_runner" \
  "${BUILD}/src/phase0/activity_collector/activity_collector" \
  "${BUILD}/src/phase0/pm_sampling_collector/pm_sampling_collector" \
  "${BUILD}/src/phase0/dual_collector/dual_collector"; do
  [[ -x "${binary}" ]] || { echo "missing ${binary}" >&2; exit 2; }
done

mkdir -p "${OUT}/none" "${OUT}/activity" "${OUT}/pm" "${OUT}/both" "${LOGS}"
: > "${LOGS}/m7_overhead_none.log"
: > "${LOGS}/m7_overhead_activity.log"
: > "${LOGS}/m7_overhead_pm.log"
: > "${LOGS}/m7_overhead_both.log"

run_root() {
  docker run --rm --privileged --gpus all \
    -v /:/host:ro \
    -v "${ROOT}:/work" \
    -w /work \
    --entrypoint "${LOADER}" \
    "${IMAGE}" \
    --library-path "${LIBPATH}" \
    "$@"
}

validate_activity() {
  local run_dir="$1" summary="$2"
  python3 "${ROOT}/tests/phase0/validate_activity_trace.py" \
    --trace "${run_dir}/activity_trace.csv" \
    --summary "${run_dir}/${summary}" \
    --phases "${run_dir}/host_phases.csv" \
    --reps "${REPS}" --gap-us "${GAP_US}" \
    >> "${LOGS}/m7_overhead_${3}.log" 2>&1
}

validate_pm() {
  local run_dir="$1" summary="$2"
  python3 - "${run_dir}/${summary}" <<'PY' >> "${LOGS}/m7_overhead_pm.log" 2>&1
import json, sys
p = sys.argv[1]
d = json.load(open(p))
assert d["status"] == "OK", (p, d["status"], d.get("error"))
if isinstance(d.get("pm"), dict):
    pm = d["pm"]
    assert d["dropped_records"] == 0, (p, d["dropped_records"])
    overflow = pm["overflow"]
else:
    pm = d
    overflow = d["hardware_buffer_overflow"]
assert pm["status"] == "OK", (p, pm)
assert pm["samples"]["populated"] > 0, (p, pm["samples"])
assert pm["csv_rows"] > 0, (p, pm["csv_rows"])
assert overflow == 0, (p, overflow)
print("PASS", p, "pm_samples", pm["samples"]["populated"])
PY
}

for i in $(seq 1 "${RUNS}"); do
  # 1. No profiling.
  run_dir="${OUT}/none/run_${i}"
  rm -rf "${run_dir}"
  mkdir -p "${run_dir}"
  run_root /work/build/src/phase0/workload/workload_runner \
    --out "/work/data/phase0/processed/overhead_m7/none/run_${i}" \
    --reps "${REPS}" --gap-us "${GAP_US}" \
    >> "${LOGS}/m7_overhead_none.log" 2>&1

  # 2. Activity only.
  run_dir="${OUT}/activity/run_${i}"
  rm -rf "${run_dir}"
  mkdir -p "${run_dir}"
  run_root /work/build/src/phase0/activity_collector/activity_collector \
    --out "/work/data/phase0/processed/overhead_m7/activity/run_${i}" \
    --reps "${REPS}" --gap-us "${GAP_US}" \
    >> "${LOGS}/m7_overhead_activity.log" 2>&1
  validate_activity "${run_dir}" activity_summary.json activity

  # 3. PM Sampling only.
  run_dir="${OUT}/pm/run_${i}"
  rm -rf "${run_dir}"
  mkdir -p "${run_dir}"
  run_root /work/build/src/phase0/pm_sampling_collector/pm_sampling_collector \
    --out "/work/data/phase0/processed/overhead_m7/pm/run_${i}" \
    --reps "${REPS}" --gap-us "${GAP_US}" \
    --interval-ns "${INTERVAL_NS}" --max-samples "${MAX_SAMPLES}" \
    >> "${LOGS}/m7_overhead_pm.log" 2>&1
  python3 - "${run_dir}/pm_sampling_summary.json" <<'PY' >> "${LOGS}/m7_overhead_pm.log" 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
assert d["status"] == "OK", (sys.argv[1], d["status"], d.get("error"))
assert d["samples"]["populated"] > 0, (sys.argv[1], d["samples"])
assert d["csv_rows"] > 0, (sys.argv[1], d["csv_rows"])
assert d["hardware_buffer_overflow"] == 0, (sys.argv[1], d["hardware_buffer_overflow"])
print("PASS", sys.argv[1], "pm_samples", d["samples"]["populated"])
PY

  # 4. Activity + PM.
  run_dir="${OUT}/both/run_${i}"
  rm -rf "${run_dir}"
  mkdir -p "${run_dir}"
  run_root /work/build/src/phase0/dual_collector/dual_collector \
    --out "/work/data/phase0/processed/overhead_m7/both/run_${i}" \
    --reps "${REPS}" --gap-us "${GAP_US}" \
    --interval-ns "${INTERVAL_NS}" --max-samples "${MAX_SAMPLES}" \
    >> "${LOGS}/m7_overhead_both.log" 2>&1
  validate_activity "${run_dir}" dual_summary.json both
  validate_pm "${run_dir}" dual_summary.json
done

# Root wrote the run files; return ownership to the invoking user.
docker run --rm -v /:/host:ro -v "${ROOT}:/work" --entrypoint "${LOADER}" \
  "${IMAGE}" --library-path "${LIBPATH}" /host/usr/bin/chown -R \
  "${HOST_UID}:${HOST_GID}" /work/data/phase0/processed/overhead_m7

echo "completed ${RUNS} runs for each of none/activity/pm/both under ${OUT}"
