#!/usr/bin/env bash
# BubbleScope Phase 0 environment inspection.
# Usage: scripts/phase0/env_check.sh [output_dir]
# Writes environment.json (machine-readable) and prints a human summary.
# Read-only: does not modify driver, clocks, permissions, or system config.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
OUT_DIR="${1:-${REPO_ROOT}/data/phase0/processed}"
mkdir -p "${OUT_DIR}"

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

CUDA_ROOT="/usr/local/cuda"
CUPTI_INC="${CUDA_ROOT}/targets/sbsa-linux/include"
CUPTI_LIB="${CUDA_ROOT}/targets/sbsa-linux/lib"
SAMPLES="${CUDA_ROOT}/extras/CUPTI/samples"

have() { command -v "$1" >/dev/null 2>&1; }

# --- Collect raw values ---
hostname_value="$(hostname 2>/dev/null || true)"
user_value="$(id -un 2>/dev/null || true)"
kernel="$(uname -r 2>/dev/null || true)"
arch="$(uname -m 2>/dev/null || true)"
os_pretty="$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release 2>/dev/null | tr -d '"' || true)"
cpu_count="$(nproc 2>/dev/null || true)"
mem_total="$(awk '/MemTotal/ {print $2 " kB"}' /proc/meminfo 2>/dev/null || true)"
disk_root="$(df -h / 2>/dev/null | awk 'NR==2 {print $2 " total, " $4 " avail, " $5 " used"}' || true)"

gpu_csv=""
if have nvidia-smi; then
  gpu_csv="$(nvidia-smi --query-gpu=name,driver_version,compute_cap,memory.total,clocks.current.sm,power.limit,persistence_mode \
             --format=csv,noheader 2>/dev/null | head -1 || true)"
fi

nvcc_ver="$(nvcc --version 2>/dev/null | tail -1 || true)"
nsys_ver="$(nsys --version 2>/dev/null | head -1 || true)"
ncu_ver="$(ncu --version 2>/dev/null | grep -m1 -i 'Version' || true)"
gcc_ver="$(gcc --version 2>/dev/null | head -1 || true)"
cmake_ver="$(cmake --version 2>/dev/null | head -1 || true)"
python_ver="$(python3 --version 2>/dev/null || true)"

cupti_api_version="$(grep -m1 '#define CUPTI_API_VERSION' "${CUPTI_INC}/cupti_version.h" 2>/dev/null | awk '{print $3}' || true)"
cupti_lib_real="$(readlink -f "${CUPTI_LIB}/libcupti.so" 2>/dev/null || true)"
cupti_headers=""
for h in cupti.h cupti_activity.h cupti_pmsampling.h cupti_pcsampling.h cupti_profiler_target.h cupti_range_profiler.h cupti_version.h; do
  if [ -f "${CUPTI_INC}/${h}" ]; then cupti_headers="${cupti_headers}${h} "; fi
done
cupti_headers="${cupti_headers% }"

samples=""
if [ -d "${SAMPLES}" ]; then
  samples="$(find "${SAMPLES}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort | paste -sd ' ' - || true)"
fi

profiling_admin_only="$(grep -m1 'RmProfilingAdminOnly' /proc/driver/nvidia/params 2>/dev/null | tr -d ' ' || true)"
user_groups="$(id -nG 2>/dev/null || true)"

git_branch="$(git -C "${REPO_ROOT}" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
git_commit="$(git -C "${REPO_ROOT}" rev-parse HEAD 2>/dev/null || true)"
git_origin="$(git -C "${REPO_ROOT}" remote get-url origin 2>/dev/null || true)"

timestamp_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- Export for Python JSON writer ---
export TMP OUT_DIR hostname_value user_value kernel arch os_pretty cpu_count mem_total disk_root \
       gpu_csv nvcc_ver nsys_ver ncu_ver gcc_ver cmake_ver python_ver cupti_api_version \
       cupti_lib_real cupti_headers samples profiling_admin_only user_groups git_branch \
       git_commit git_origin timestamp_utc CUDA_ROOT CUPTI_INC CUPTI_LIB SAMPLES

python3 - <<'PY'
import json, os

def env(name):
    return os.environ.get(name, "")

headers = [h for h in env("cupti_headers").split(" ") if h]
samples = [s for s in env("samples").split(" ") if s]

data = {
    "schema": "bubblescope.environment.v1",
    "timestamp_utc": env("timestamp_utc"),
    "host": {
        "hostname": env("hostname_value"),
        "user": env("user_value"),
        "os": env("os_pretty"),
        "kernel": env("kernel"),
        "arch": env("arch"),
        "cpu_count": env("cpu_count"),
        "mem_total": env("mem_total"),
        "disk_root": env("disk_root"),
        "user_groups": env("user_groups").split(),
    },
    "gpu": {
        "nvidia_smi_csv": env("gpu_csv"),
        "profiling_admin_only": env("profiling_admin_only"),
    },
    "toolchain": {
        "nvcc": env("nvcc_ver"),
        "nsys": env("nsys_ver"),
        "ncu": env("ncu_ver"),
        "gcc": env("gcc_ver"),
        "cmake": env("cmake_ver"),
        "python": env("python_ver"),
    },
    "cupti": {
        "cuda_root": env("CUDA_ROOT"),
        "include_dir": env("CUPTI_INC"),
        "library_dir": env("CUPTI_LIB"),
        "api_version": env("cupti_api_version"),
        "library_resolved": env("cupti_lib_real"),
        "headers_present": headers,
        "samples_present": samples,
    },
    "git": {
        "branch": env("git_branch"),
        "commit": env("git_commit"),
        "origin": env("git_origin"),
    },
}

path = os.path.join(env("OUT_DIR"), "environment.json")
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
print(path)
PY

echo "=== BubbleScope environment summary ==="
echo "host:      ${hostname_value} (${arch}), ${os_pretty}, kernel ${kernel}"
echo "cpu/mem:   ${cpu_count} CPUs, ${mem_total}"
echo "gpu:       ${gpu_csv}"
echo "cuda:      ${nvcc_ver}"
echo "nsys:      ${nsys_ver}"
echo "ncu:       ${ncu_ver}"
echo "cupti:     API ${cupti_api_version}, ${cupti_lib_real}"
echo "headers:   ${cupti_headers}"
echo "prof mode: ${profiling_admin_only}"
echo "git:       ${git_branch} @ ${git_commit}"
echo "json:      ${OUT_DIR}/environment.json"
