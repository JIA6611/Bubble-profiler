#!/usr/bin/env bash
# BubbleScope Phase 1 - M0.4 PM Sampling integration validation.
#
# 1. Runs pm/both configs as the ordinary user and requires BLOCKED (exit 3)
#    with no fabricated samples.
# 2. Runs pm/both/tiny-both with counter privileges through the Phase 0
#    authorized Docker route and requires OK (exit 0).
# 3. Validates every output with tests/phase1/validate_pm_sampling.py.
#
# No host driver, profiling-admin, clock, or power setting is changed.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${ROOT}/build}"
BIN="${BUILD_DIR}/src/phase1/runner/benchmark_runner"
OUT_ROOT="$(realpath -m "${1:-${ROOT}/data/phase1/pm_validation/$(date -u +%Y%m%dT%H%M%SZ)}")"
LOG_DIR="${ROOT}/reports/phase1/logs"
LOG="${LOG_DIR}/pm_validation.log"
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

if [[ ! -x "${BIN}" ]]; then
  echo "missing ${BIN}; build the project first" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Docker unavailable; counter runs are BLOCKED" >&2
  exit 3
fi

mkdir -p "${OUT_ROOT}/blocked" "${OUT_ROOT}/root" "${LOG_DIR}"
: > "${LOG}"

{
  echo "# PM sampling validation"
  echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "out_root=${OUT_ROOT}"
  echo "commit=${COMMIT} dirty=${DIRTY}"
} | tee -a "${LOG}"

run_nonroot() {
  local name="$1"
  local out="${OUT_ROOT}/blocked/${name}"
  local code=0
  mkdir -p "${out}"
  "${BIN}" --config "${ROOT}/configs/phase1/${name}.json" \
    --out "${out}" >> "${LOG}" 2>&1 || code=$?
  if [[ "${code}" -ne 3 ]]; then
    echo "FAIL ${name}: expected BLOCKED exit 3, got ${code}" | tee -a "${LOG}"
    return 1
  fi
  echo "PASS ${name}: BLOCKED exit 3" | tee -a "${LOG}"
}

run_root() {
  local name="$1"
  local out="${OUT_ROOT}/root/${name}"
  local code=0
  mkdir -p "${out}"
  docker run --rm --privileged --gpus all \
    -v /:/host:ro -v "${ROOT}:/work" -w /work \
    -e BUBBLESCOPE_PRIVILEGE_MODE=root_docker \
    -e BUBBLESCOPE_GIT_BRANCH="${BRANCH}" \
    -e BUBBLESCOPE_GIT_COMMIT="${COMMIT}" \
    -e BUBBLESCOPE_GIT_DIRTY="${DIRTY}" \
    --entrypoint "${LOADER}" "${IMAGE}" \
    --library-path "${LIBPATH}" \
    /work/build/src/phase1/runner/benchmark_runner \
    --config "configs/phase1/${name}.json" \
    --out "/work/${out#${ROOT}/}" >> "${LOG}" 2>&1 || code=$?
  if [[ "${code}" -ne 0 ]]; then
    echo "FAIL ${name}: expected OK exit 0, got ${code}" | tee -a "${LOG}"
    return 1
  fi
  echo "PASS ${name}: OK exit 0" | tee -a "${LOG}"
}

failures=0
run_nonroot compute_serial_pm || failures=$((failures + 1))
run_nonroot compute_serial_both || failures=$((failures + 1))
run_root compute_serial_pm || failures=$((failures + 1))
run_root compute_serial_both || failures=$((failures + 1))
run_root tiny_serial_both || failures=$((failures + 1))

# Root wrote the privileged runs; return ownership before validating.
if [[ -d "${OUT_ROOT}/root" ]]; then
  docker run --rm -v /:/host:ro -v "${ROOT}:/work" \
    --entrypoint "${LOADER}" "${IMAGE}" \
    --library-path "/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu" \
    /host/usr/bin/chown -R "${HOST_UID}:${HOST_GID}" \
    "/work/${OUT_ROOT#${ROOT}/}" >> "${LOG}" 2>&1 || true
fi

if ! python3 "${ROOT}/tests/phase1/validate_pm_sampling.py" \
    --root "${OUT_ROOT}" 2>&1 | tee -a "${LOG}"; then
  failures=$((failures + 1))
fi

if [[ "${failures}" -ne 0 ]]; then
  echo "PM validation FAILED (${failures} failure(s)); see ${LOG}" >&2
  exit 1
fi
echo "PM validation PASS; evidence under ${OUT_ROOT}"
