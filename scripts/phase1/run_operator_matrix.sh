#!/usr/bin/env bash
# BubbleScope Phase 1 - P1-M1 operator matrix driver.
#
# Pilot: 10 primary cells x 4 modes x 2 iterations = 80 runs.
# Formal: 10 primary cells x 4 modes x 12 iterations = 480 runs.
#
# Every run gets a unique run_id and unique directory. Raw output is written
# before any summary. none/activity run as the ordinary user; pm/both use the
# authorized Phase 0 privileged Docker route. No driver, clock, power, or
# profiling-permission setting is changed.
#
# Usage:
#   scripts/phase1/run_operator_matrix.sh --stage pilot [--iterations 2]
#   scripts/phase1/run_operator_matrix.sh --stage formal [--iterations 12]
#   scripts/phase1/run_operator_matrix.sh --stage pilot --dry-run

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${ROOT}/build}"
BIN="${BUILD_DIR}/src/phase1/runner/benchmark_runner"
STAGE=""
ITERATIONS=""
OUT_ROOT=""
DRY_RUN=false
CELLS_CSV=""
MODES_CSV=""
IMAGE="${BUBBLESCOPE_DOCKER_IMAGE:-nvcr.io/nvidia/k8s/dcgm-exporter:latest}"
LOADER="/host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"
LIBPATH="/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib"
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
LOG_DIR="${ROOT}/reports/phase1/logs"

usage() {
  echo "usage: $0 --stage pilot|formal [--iterations N] [--out-root DIR]" >&2
  echo "          [--cell CELL] [--mode MODE] [--dry-run]" >&2
  exit 5
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --stage) STAGE="${2:-}"; shift 2 ;;
    --iterations) ITERATIONS="${2:-}"; shift 2 ;;
    --out-root) OUT_ROOT="${2:-}"; shift 2 ;;
    --cell) CELLS_CSV="${CELLS_CSV}${CELLS_CSV:+,}${2:-}"; shift 2 ;;
    --mode) MODES_CSV="${MODES_CSV}${MODES_CSV:+,}${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    --help|-h) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

case "${STAGE}" in
  pilot) : "${ITERATIONS:=2}" ;;
  formal) : "${ITERATIONS:=12}" ;;
  *) usage ;;
esac

CONFIG_DIR="configs/phase1/operators/${STAGE}"
CONFIG_ABS="${ROOT}/${CONFIG_DIR}"
if [[ ! -d "${CONFIG_ABS}" ]]; then
  echo "missing config directory ${CONFIG_ABS}; generate configs first" >&2
  exit 5
fi
if [[ ! -x "${BIN}" ]]; then
  echo "missing ${BIN}; build the project first" >&2
  exit 5
fi
if [[ -n "${CELLS_CSV}" ]]; then
  IFS=',' read -r -a CELLS <<< "${CELLS_CSV}"
else
  mapfile -t CELLS < <(python3 - "${CONFIG_ABS}" <<'PY'
import json,sys
m=json.load(open(sys.argv[1]+"/manifest.json"))
seen=[]
for c in m["configs"]:
    if c["cell"] not in seen: seen.append(c["cell"])
print("\n".join(seen))
PY
)
fi
if [[ -n "${MODES_CSV}" ]]; then
  IFS=',' read -r -a MODES <<< "${MODES_CSV}"
else
  MODES=(none activity pm both)
fi

OUT_ROOT="$(realpath -m "${OUT_ROOT:-${ROOT}/data/phase1/operator_matrix/${STAGE}/$(date -u +%Y%m%dT%H%M%SZ)}")"
LOG="${LOG_DIR}/operator_matrix_${STAGE}.log"
RUN_LOG="${OUT_ROOT}/matrix_run_log.csv"
mkdir -p "${LOG_DIR}"
if [[ "${DRY_RUN}" == "false" ]]; then
  if [[ -e "${OUT_ROOT}" ]]; then
    echo "refusing to reuse evidence root ${OUT_ROOT}" >&2
    exit 5
  fi
  if ! python3 - "${ROOT}/reports/phase1/correctness.json" <<'PY'
import json,sys
try:
    data=json.load(open(sys.argv[1]))
except Exception as exc:
    print(f"correctness gate: cannot read {sys.argv[1]}: {exc}")
    sys.exit(1)
ok=data.get("overall")=="PASS" and data.get("exit_code")==0
print(f"correctness gate: {data.get('overall')} exit_code={data.get('exit_code')}")
sys.exit(0 if ok else 1)
PY
  then
    echo "operator correctness has not passed; no pilot or formal run allowed" >&2
    exit 3
  fi
  for mode in "${MODES[@]}"; do
    if [[ "${mode}" == "pm" || "${mode}" == "both" ]]; then
      if ! docker info >/dev/null 2>&1; then
        echo "Docker unavailable; pm/both are BLOCKED" >&2
        exit 3
      fi
    fi
  done
else
  echo "DRY RUN: no GPU work will run"
fi

if [[ "${DRY_RUN}" == "false" ]]; then
  mkdir -p "${OUT_ROOT}"
  printf 'timestamp_utc,stage,iteration,cell,mode,run_id,run_dir,exit_code,start_utc,end_utc\n' > "${RUN_LOG}"
fi

{
  echo "# operator matrix stage=${STAGE}"
  echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "out_root=${OUT_ROOT}"
  echo "iterations=${ITERATIONS}"
  echo "cells=${CELLS[*]}"
  echo "modes=${MODES[*]}"
  echo "commit=$(git -C "${ROOT}" rev-parse HEAD)"
  echo "branch=$(git -C "${ROOT}" rev-parse --abbrev-ref HEAD)"
  if [[ -n "$(git -C "${ROOT}" status --porcelain)" ]]; then
    echo "git_dirty=true"
  else
    echo "git_dirty=false"
  fi
} | tee -a "${LOG}"

rotate() {
  local -n arr="$1"
  local n="$2" i
  for ((i = 0; i < n; i++)); do
    arr=("${arr[@]:1}" "${arr[0]}")
  done
}

snapshot() {
  local path="$1"
  {
    echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "## nvidia-smi query"
    nvidia-smi --query-gpu=name,driver_version,compute_cap,clocks.sm,clocks.mem,\
temperature.gpu,power.draw,utilization.gpu,utilization.memory,memory.used \
      --format=csv,noheader 2>&1 || true
    echo "## compute apps"
    nvidia-smi --query-compute-apps=pid,process_name,used_memory \
      --format=csv,noheader 2>&1 || true
    echo "## pmon"
    nvidia-smi pmon -c 1 2>&1 || true
    echo "## mps"
    pgrep -a nvidia-cuda-mps 2>&1 || true
    echo "## docker"
    docker ps --format '{{.Names}} {{.Image}} {{.Status}}' 2>&1 || true
  } > "${path}"
}

# Frozen contamination rule, preflight: two pmon samples one second apart.
# Any GPU compute process with sm>=5 or mem>=5 marks the environment busy.
check_external_tenant() {
  local out="$1"
  {
    echo "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    nvidia-smi pmon -c 1 2>&1 || true
    sleep 1
    nvidia-smi pmon -c 1 2>&1 || true
  } > "${out}"
  python3 - "${out}" <<'PY'
import re,sys
text=open(sys.argv[1],encoding="utf-8",errors="replace").read()
busy=False
for line in text.splitlines():
    if not line or line.lstrip().startswith("#"):
        continue
    parts=line.split()
    if len(parts)<10:
        continue
    try:
        pid=int(parts[1])
    except ValueError:
        continue
    name=" ".join(parts[9:])
    # pmon truncates names to 15 chars ("benchmark_runne"); the own run is
    # not yet launched at preflight, but keep the exclusion consistent.
    if name.startswith("benchmark_run"):
        continue
    try:
        sm=int(parts[3]) if parts[3] != "-" else 0
        mem=int(parts[4]) if parts[4] != "-" else 0
    except ValueError:
        continue
    if sm >= 5 or mem >= 5:
        print(f"external tenant pid={pid} name={name} sm={sm} mem={mem}")
        busy=True
sys.exit(3 if busy else 0)
PY
}

run_nonroot() {
  local config="$1" out="$2" run_id="$3"
  local code=0
  "${BIN}" --config "${ROOT}/${config}" --out "${out}" \
    --run-id "${run_id}" --force >> "${LOG}" 2>&1 || code=$?
  echo "${code}"
}

run_root() {
  local config="$1" out="$2" run_id="$3"
  local code=0
  docker run --rm --privileged --gpus all \
    -v /:/host:ro -v "${ROOT}:/work" -w /work \
    -e BUBBLESCOPE_PRIVILEGE_MODE=root_docker \
    -e BUBBLESCOPE_GIT_BRANCH="$(git -C "${ROOT}" rev-parse --abbrev-ref HEAD)" \
    -e BUBBLESCOPE_GIT_COMMIT="$(git -C "${ROOT}" rev-parse HEAD)" \
    -e BUBBLESCOPE_GIT_DIRTY="$([[ -n "$(git -C "${ROOT}" status --porcelain)" ]] && echo true || echo false)" \
    --entrypoint "${LOADER}" "${IMAGE}" \
    --library-path "${LIBPATH}" \
    /work/build/src/phase1/runner/benchmark_runner \
    --config "${config}" --out "/work/${out#${ROOT}/}" \
    --run-id "${run_id}" --force >> "${LOG}" 2>&1 || code=$?
  echo "${code}"
}

chown_run() {
  local out="$1"
  docker run --rm --privileged -v /:/host:ro -v "${ROOT}:/work" \
    --entrypoint "${LOADER}" "${IMAGE}" \
    --library-path "/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu" \
    /host/usr/bin/chown -R "${HOST_UID}:${HOST_GID}" \
    "/work/${out#${ROOT}/}" >> "${LOG}" 2>&1 || true
}

if [[ "${DRY_RUN}" == "true" ]]; then
  for ((iter = 0; iter < ITERATIONS; iter++)); do
    for cell in "${CELLS[@]}"; do
      for mode in "${MODES[@]}"; do
        echo "PLAN iter=${iter} ${cell}/${mode} config=${CONFIG_DIR}/${cell}__${mode}.json"
      done
    done
  done
  exit 0
fi

if [[ -n "$(nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader 2>/dev/null || true)" ]]; then
  :
fi

PREFLIGHT="${OUT_ROOT}/preflight_interference.txt"
if ! check_external_tenant "${PREFLIGHT}"; then
  echo "BLOCKED: external GPU tenant active; no performance run launched" | tee -a "${LOG}"
  echo "evidence: ${PREFLIGHT}" | tee -a "${LOG}"
  exit 3
fi

failures=0
for ((iter = 0; iter < ITERATIONS; iter++)); do
  iter_cells=("${CELLS[@]}")
  iter_modes=("${MODES[@]}")
  if (( ${#CELLS[@]} > 1 )); then rotate iter_cells $((iter % ${#CELLS[@]})); fi
  if (( ${#MODES[@]} > 1 )); then rotate iter_modes $((iter % ${#MODES[@]})); fi
  for cell in "${iter_cells[@]}"; do
    for mode in "${iter_modes[@]}"; do
      config="${CONFIG_DIR}/${cell}__${mode}.json"
      if [[ ! -f "${ROOT}/${config}" ]]; then
        echo "missing config ${config}" >&2
        exit 5
      fi
      run_id="${cell}_${mode}_r$(printf '%02d' "${iter}")_$(date -u +%Y%m%dT%H%M%S%N)"
      out="${OUT_ROOT}/${cell}/${mode}/${run_id}"
      if [[ -e "${out}" ]]; then
        echo "duplicate run directory ${out}" >&2
        exit 5
      fi
      mkdir -p "${out}"
      snapshot "${out}/environment_pre.txt"
      python3 "${ROOT}/scripts/phase1/monitor_interference.py" \
        --output "${out}/interference_monitor.csv" --interval-ms 250 \
        > "${out}/logs_monitor.txt" 2>&1 &
      monitor_pid=$!
      start_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      if [[ "${mode}" == "pm" || "${mode}" == "both" ]]; then
        code="$(run_root "${config}" "${out}" "${run_id}")"
      else
        code="$(run_nonroot "${config}" "${out}" "${run_id}")"
      fi
      end_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      kill -TERM "${monitor_pid}" 2>/dev/null || true
      wait "${monitor_pid}" 2>/dev/null || true
      snapshot "${out}/environment_post.txt"
      if [[ "${mode}" == "pm" || "${mode}" == "both" ]]; then
        chown_run "${out}"
      fi
      printf '%s,%s,%d,%s,%s,%s,%s,%s,%s,%s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${STAGE}" "${iter}" "${cell}" \
        "${mode}" "${run_id}" "${out#${ROOT}/}" "${code}" \
        "${start_utc}" "${end_utc}" >> "${RUN_LOG}"
      if [[ "${code}" -ne 0 ]]; then
        echo "FAIL iter=${iter} ${cell}/${mode} exit=${code} run=${run_id}" | tee -a "${LOG}"
        failures=$((failures + 1))
      else
        echo "PASS iter=${iter} ${cell}/${mode} run=${run_id}" | tee -a "${LOG}"
      fi
    done
  done
done

if [[ "${failures}" -ne 0 ]]; then
  echo "operator matrix completed with ${failures} non-zero exits; raw runs retained" | tee -a "${LOG}"
  exit 1
fi
echo "operator matrix complete: ${ITERATIONS} x ${#CELLS[@]} x ${#MODES[@]} under ${OUT_ROOT}" | tee -a "${LOG}"
