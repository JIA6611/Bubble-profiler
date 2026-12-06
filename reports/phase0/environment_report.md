# Phase 0 Environment Report

Status: COMPLETE (M1). Host: spark-76b8. Inspected 2026-12-06.
Machine-readable copy: `data/phase0/processed/environment.json`.
Reproduce: `./scripts/phase0/env_check.sh`.

Markers: VERIFIED (observed on this host) / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. Summary

| Item | Value | Status |
|---|---|---|
| Hostname | spark-76b8 | VERIFIED |
| OS | Ubuntu 24.04.5 LTS (noble) | VERIFIED |
| Kernel | 7.0.0-1019-nvidia (aarch64) | VERIFIED |
| GPU | NVIDIA GB10 (Blackwell) | VERIFIED |
| Compute capability | 12.1 | VERIFIED |
| Driver | 580.178.04 | VERIFIED |
| CUDA Toolkit | 13.0 (V13.0.88, build 2025-08-20) | VERIFIED |
| CUPTI API version | 130001 (CUPTI 2025.3.1) | VERIFIED |
| Nsight Systems | 2025.3.2.474-253236389321v0 | VERIFIED |
| Nsight Compute | 2025.3.1.0 (build 36398880) | VERIFIED |
| GCC / G++ | 13.3.0 | VERIFIED |
| CMake | 3.28.3 | VERIFIED |
| Python | 3.12.3 | VERIFIED |
| Profiling mode | `RmProfilingAdminOnly: 1` | VERIFIED (risk) |

## 2. Execution Context

- **VERIFIED:** user `zyx`, groups: `zyx adm cdrom sudo dip plugdev lpadmin lxd sambashare docker`.
- **VERIFIED:** 20 logical CPUs; 125,370,544 kB total memory (~119 GiB);
  3.7 T root filesystem with 547 GiB available (85% used).
- **VERIFIED:** load average 0.42/0.25/0.11 at inspection time; no running GPU compute
  processes (`nvidia-smi --query-compute-apps` empty).
- **VERIFIED:** `nvidia-persistenced` is active; persistence mode Enabled.
- **LIMITATION:** the user is in the `sudo` group, but this phase does not use `sudo` or change
  system configuration. Whether privileged profiling is required is a separate question tested
  in M3/M4.

## 3. GPU Details

`nvidia-smi` (abridged, verified):

- Product: NVIDIA GB10, Product Brand NVIDIA RTX, Architecture Blackwell.
- Compute capability: 12.1 (from `nvidia-smi --query-gpu=compute_cap`).
- Driver 580.178.04; CUDA Version 13.0; GSP firmware 580.178.04.
- PCI bus `0000000F:01:00.0`; addressing mode ATS; GPU C2C Mode Enabled.
- Persistence mode Enabled; temperature 42 C; idle SM clock 208 MHz; power draw ~4 W.
- **VERIFIED LIMITATION:** memory total, memory clock, and power limit report `[N/A]`/
  "Not Supported". This is consistent with the GB10 unified-memory SoC and means:
  - GPU memory capacity/clock cannot be tracked via `nvidia-smi`;
  - power-limit experiments are not possible;
  - memory-bandwidth analysis must account for shared CPU–GPU memory.

## 4. CUDA and Profiling Toolchain

| Component | Version | Path | Status |
|---|---|---|---|
| nvcc | V13.0.88 | /usr/local/cuda/bin/nvcc | VERIFIED |
| CUDA root | 13.0 | /usr/local/cuda → /etc/alternatives/cuda | VERIFIED |
| Nsight Systems | 2025.3.2.474 | /usr/local/cuda/bin/nsys | VERIFIED |
| Nsight Compute | 2025.3.1.0 | /usr/local/cuda/bin/ncu | VERIFIED |
| GCC | 13.3.0 | system | VERIFIED |
| CMake | 3.28.3 | system | VERIFIED |
| Python | 3.12.3 | system | VERIFIED |

- **VERIFIED:** `CUDA_HOME` is unset and `LD_LIBRARY_PATH` is unset; `nvcc` is found via
  `/usr/local/cuda/bin` on `PATH`. Build scripts must not depend on these variables.
- **VERIFIED:** `nvcc --list-gpu-arch` includes `compute_75` through `compute_121`;
  the GB10 target is `sm_121`.

## 5. CUPTI Installation

Layout (verified):

| Item | Path |
|---|---|
| Headers | `/usr/local/cuda/targets/sbsa-linux/include` |
| Libraries | `/usr/local/cuda/targets/sbsa-linux/lib` |
| Headers resolved | `/usr/local/cuda-13.0/targets/sbsa-linux/include` |
| Library resolved | `/usr/local/cuda-13.0/targets/sbsa-linux/lib/libcupti.so.2025.3.1` |

**VERIFIED:** `/usr/local/cuda/extras/CUPTI/include` and `.../lib64` do **not** exist on this
install. The SBSA target tree is authoritative. Documentation copied from other systems that
uses the `extras/CUPTI` layout is wrong for this machine.

CUPTI API version macro (verified from `cupti_version.h`):

```c
#define CUPTI_API_VERSION 130001
```

Headers present (verified): `cupti.h`, `cupti_activity.h`, `cupti_pmsampling.h`,
`cupti_pcsampling.h`, `cupti_profiler_target.h`, `cupti_range_profiler.h`,
`cupti_version.h`. Presence does not imply runtime support; that is tested in M2/M4.

## 6. CUPTI Samples

**VERIFIED:** samples are installed at `/usr/local/cuda/extras/CUPTI/samples`:

```text
activity_trace_async       callback_profiling        callback_timestamp
checkpoint_kernels         concurrent_profiling      cuda_graphs_trace
cuda_memory_trace          cupti_correlation         cupti_external_correlation
cupti_finalize             cupti_metric_properties   cupti_nvtx
cupti_nvtx_ext_payload     cupti_trace_injection     extensions
nested_range_profiling     openacc_trace             pc_sampling_continuous
pc_sampling_start_stop     pc_sampling_utility       pm_sampling
range_profiling            sass_metrics              unified_memory
userrange_profiling        common
```

These samples are the authoritative API-usage reference for this CUDA version and will be read
before implementing M3/M4/M5.

## 7. Profiling Permission State

- **VERIFIED:** `/proc/driver/nvidia/params` reports `RmProfilingAdminOnly: 1`.
- **INTERPRETATION (ASSUMPTION, to test):** this restricts performance-counter profiling to
  privileged users. Activity tracing may still work for normal users; PM Sampling may fail with
  `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`.
- **RECOMMENDATION:** test as the normal user first in M3/M4. Only if both fail should we
  consider running the experiment with elevated privileges or requesting a configuration change
  from the user. No driver/host configuration has been changed.
- **LIMITATION:** this is currently the largest known risk to Phase 0's PM Sampling task.

## 8. Network and Repository Access

- **VERIFIED:** `github.com` resolves to `20.6.7.17` on this host and is unreachable
  (TCP/TLS timeout); `api.github.com`, `codeload.github.com`, and `ssh.github.com` resolve to
  the real GitHub frontends and are reachable.
- **VERIFIED:** Git protocol over `ssh.github.com:443` works; `origin` is
  `ssh://git@ssh.github.com:443/JIA6611/Bubble-profiler.git`.
- **LIMITATION:** scripts must not assume `git@github.com` (port 22) or `https://github.com`
  works from this host.

## 9. Reproducibility Artifacts

- Script: `scripts/phase0/env_check.sh` (read-only).
- Output: `data/phase0/processed/environment.json`.
- Raw commands: `reports/phase0/command_history.log`.
- Environment inspected at commit `f34ded671120a2d4f0e4a7fe6def288868bdcd49`
  (branch `phase0/gb10-feasibility`).

## 10. M1 Conclusion

The software environment is a coherent CUDA 13.0 / CUPTI 2025.3.1 / Nsight 2025.3 stack with
GB10 `sm_121` support and all required CUPTI headers and samples. The main environmental risk
is `RmProfilingAdminOnly: 1`; the main platform limitation is GB10 unified memory with reduced
`nvidia-smi` observability. Runtime capability remains to be proven in M2–M5.

Status: M1 PASS (environment documented). PM Sampling permission risk carried forward.
