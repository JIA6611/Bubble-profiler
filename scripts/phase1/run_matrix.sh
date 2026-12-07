#!/usr/bin/env bash
# BubbleScope Phase 1 - M0.5 overhead matrix.
#
# Runs 3 workloads x 4 instrumentation modes x ITERATIONS valid runs.
# Within each iteration the configuration order is rotated to avoid a fixed
# thermal/order bias; the starting mode and workload both rotate.
#
# none/activity run as the ordinary user. pm/both require hardware counters and
# use the authorized Phase 0 privileged Docker route. No host driver,
# profiling-admin, clock, or power setting is changed.
#
# Usage: scripts/phase1/run_matrix.sh [OUT_ROOT]
#        ITERATIONS=10 (default)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${ROOT}/build}"
BIN="${BUILD_DIR}/src/phase1/runner/benchmark_runner"
OUT_ROOT="$(realpath -m "${1:-${ROOT}/data/phase1/matrix/$(date -u +%Y%m%dT%H%M%SZ)}")"
LOG_DIR="${ROOT}/reports/phase1/logs"
LOG="${LOG_DIR}/matrix_run.log"
RUN_LOG="${OUT_ROOT}/matrix_run_log.csv"
ITERATIONS="${ITERATIONS:-10}"
CONFIG_DIR="configs/phase1/matrix"
IMAGE="${BUBBLESCOPE_DOCKER_IMAGE:-nvcr.io/nvidia/k8s/dcgm-exporter:latest}"
LOADER="/host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"
LIBPATH="/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib"
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
BRANCH="$(git -C "${ROOT}" rev-parse --abbrev-ref HEAD)"
COMMIT="$(git -C "${ROOT}" rev-parse HEAD)"
if [[ -n "$(git -C "${ROOT}" status --porcelain)" ]]; then
  DIRTY=true
else
  DIRTY=false
fi
WORKLOADS=(compute memory tiny)
MODES=(none activity pm both)

if [[ ! -x "${BIN}" ]]; then
  echo "missing ${BIN}; build the project first" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Docker unavailable; pm/both runs are BLOCKED" >&2
  exit 3
fi
if [[ -e "${OUT_ROOT}" ]]; then
  echo "refusing to reuse ${OUT_ROOT}" >&2
  exit 5
fi

mkdir -p "${OUT_ROOT}" "${LOG_DIR}"
: > "${LOG}"
printf 'timestamp_utc,iteration,workload,mode,run_dir,exit_code\n' > "${RUN_LOG}"

{
  echo "# overhead matrix"
  echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "out_root=${OUT_ROOT}"
  echo "iterations=${ITERATIONS}"
  echo "commit=${COMMIT} dirty=${DIRTY}"
  echo "branch=${BRANCH}"
} | tee -a "${LOG}"

rotate() {
  local -n arr="$1"
  local n="$2" i
  for ((i = 0; i < n; i++)); do
    arr=("${arr[@]:1}" "${arr[0]}")
  done
}

run_nonroot() {
  local wl="$1" mode="$2" out="$3"
  local code=0
  "${BIN}" --config "${ROOT}/${CONFIG_DIR}/${wl}_${mode}.json" \
    --out "${out}" >> "${LOG}" 2>&1 || code=$?
  echo "${code}"
}

run_root() {
  local wl="$1" mode="$2" out="$3"
  local code=0
  docker run --rm --privileged --gpus all \
    -v /:/host:ro -v "${ROOT}:/work" -w /work \
    -e BUBBLESCOPE_PRIVILEGE_MODE=root_docker \
    -e BUBBLESCOPE_GIT_BRANCH="${BRANCH}" \
    -e BUBBLESCOPE_GIT_COMMIT="${COMMIT}" \
    -e BUBBLESCOPE_GIT_DIRTY="${DIRTY}" \
    --entrypoint "${LOADER}" "${IMAGE}" \
    --library-path "${LIBPATH}" \
    /work/build/src/phase1/runner/benchmark_runner \
    --config "${CONFIG_DIR}/${wl}_${mode}.json" \
    --out "/work/${out#${ROOT}/}" >> "${LOG}" 2>&1 || code=$?
  echo "${code}"
}

failures=0
for ((iter = 0; iter < ITERATIONS; iter++)); do
  iter_workloads=("${WORKLOADS[@]}")
  iter_modes=("${MODES[@]}")
  rotate iter_workloads $((iter % ${#WORKLOADS[@]}))
  rotate iter_modes $((iter % ${#MODES[@]}))
  for wl in "${iter_workloads[@]}"; do
    for mode in "${iter_modes[@]}"; do
      out="${OUT_ROOT}/${wl}/${mode}/run_$(printf '%02d' "${iter}")"
      mkdir -p "$(dirname "${out}")"
      if [[ "${mode}" == "pm" || "${mode}" == "both" ]]; then
        code="$(run_root "${wl}" "${mode}" "${out}")"
      else
        code="$(run_nonroot "${wl}" "${mode}" "${out}")"
      fi
      printf '%s,%d,%s,%s,%s,%s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${iter}" "${wl}" "${mode}" \
        "${out#${ROOT}/}" "${code}" >> "${RUN_LOG}"
      if [[ "${code}" -ne 0 ]]; then
        echo "FAIL iter=${iter} ${wl}/${mode}: exit ${code}" | tee -a "${LOG}"
        failures=$((failures + 1))
      else
        echo "PASS iter=${iter} ${wl}/${mode}" | tee -a "${LOG}"
      fi
    done
  done
done

# Root created the pm/both run directories; return ownership before analysis.
docker run --rm -v /:/host:ro -v "${ROOT}:/work" \
  --entrypoint "${LOADER}" "${IMAGE}" \
  --library-path "/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu" \
  /host/usr/bin/chown -R "${HOST_UID}:${HOST_GID}" \
  "/work/${OUT_ROOT#${ROOT}/}" >> "${LOG}" 2>&1 || true

if [[ "${failures}" -ne 0 ]]; then
  echo "matrix run FAILED (${failures} non-zero exits); see ${LOG}" >&2
  exit 1
fi
echo "matrix run complete: ${ITERATIONS} iterations x 12 configs under ${OUT_ROOT}"
