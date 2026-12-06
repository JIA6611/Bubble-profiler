# Phase 0 Environment Report

Status: TEMPLATE — completed in milestone M1 (`phase0(env)` commit).
Host: spark-76b8. Date of initial inspection: 2026-12-06.

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. Summary

| Item | Value | Status |
|---|---|---|
| Hostname | spark-76b8 | VERIFIED |
| OS | Ubuntu 24.04.5 LTS (noble) | VERIFIED |
| Kernel | 7.0.0-1019-nvidia (aarch64) | VERIFIED |
| GPU | NVIDIA GB10 (Blackwell) | VERIFIED |
| Compute capability | 12.1 | VERIFIED |
| Driver | 580.178.04 | VERIFIED |
| CUDA Toolkit | 13.0 (V13.0.88) | VERIFIED |
| CUPTI | 2025.3.1 (libcupti.so.2025.3.1) | VERIFIED |
| Nsight Systems | 2025.3.2.474 | VERIFIED |
| Nsight Compute | 2025.3.1.0 | VERIFIED |
| GCC / G++ | 13.3.0 | VERIFIED |
| CMake | 3.28.3 | VERIFIED |
| Python | 3.12.3 | VERIFIED |

## 2. GPU Details

- **VERIFIED:** `nvidia-smi` product name NVIDIA GB10, architecture Blackwell, compute
  capability 12.1, persistence mode Enabled, driver 580.178.04, CUDA version 13.0.
- **VERIFIED:** `nvidia-smi --query-gpu=...` reports memory clock N/A, power limit N/A,
  memory usage "Not Supported". GB10 is a unified-memory SoC.
- **TO VERIFY (M1):** full GPU UUID, VBIOS, C2C/UMA details, available clock domains,
  ECC/MIG status, active processes, and any driver-level profiling restrictions.

## 3. CUDA and Profiling Toolchain

| Component | Path | Status |
|---|---|---|
| nvcc | /usr/local/cuda/bin/nvcc → /etc/alternatives/cuda | VERIFIED |
| CUDA root | /usr/local/cuda-13.0 | VERIFIED |
| CUPTI headers | /usr/local/cuda-13.0/targets/sbsa-linux/include | VERIFIED |
| CUPTI library | /usr/local/cuda-13.0/targets/sbsa-linux/lib/libcupti.so | VERIFIED |
| Nsight Systems | /usr/local/cuda/bin/nsys (2025.3.2) | VERIFIED |
| Nsight Compute | /usr/local/cuda/bin/ncu (2025.3.1) | VERIFIED |

Note: `/usr/local/cuda/extras/CUPTI/include` does **not** exist on this install; the SBSA
target tree is authoritative.

## 4. CUPTI Header Inventory (to complete in M1/M2)

| Header | Present | Notes |
|---|---|---|
| cupti.h | TBD | |
| cupti_activity.h | TBD | |
| cupti_pmsampling.h | TBD | |
| cupti_pcsampling.h | TBD | |
| cupti_profiler_target.h | TBD | |
| cupti_range_profiler.h | TBD | |
| cupti_version.h | TBD | |

**ASSUMPTION:** header presence does not prove runtime support on GB10; runtime support is
established in M2/M4.

## 5. CUPTI Samples

- **TO VERIFY (M1/M2):** whether CUPTI samples are installed under
  `/usr/local/cuda-13.0/extras/CUPTI/samples` and which samples are available
  (activity, pmsampling, pcsampling, range profiling).

## 6. Permissions and Profiling Restrictions

- **TO VERIFY (M1):** `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` behavior, `CUDA_INJECTION` /
  profiling permission settings (e.g. `/proc/driver/nvidia/params`), container status.
- **LIMITATION:** no driver/tool upgrades or `sudo` system changes are permitted in this phase.

## 7. Network / Repository Access

- **VERIFIED:** `github.com` DNS is misresolved to 20.6.7.17 and unreachable from this host;
  `ssh.github.com:443` works. Git `origin` uses
  `ssh://git@ssh.github.com:443/JIA6611/Bubble-profiler.git`.
- **RECOMMENDATION:** use SSH-over-443 for all pushes from this machine; document the same for
  reproduction scripts.

## 8. Open Items for M1

- [ ] Record exact tool versions into a machine-readable file.
- [ ] Capture `nvidia-smi -q` excerpt and full tool version output.
- [ ] Verify CUPTI sample availability.
- [ ] Check profiling permission state.
- [ ] Add reproducible environment check script under `scripts/phase0/`.
