# Phase 0 Findings (Running Log)

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.
Each entry records what was run and what it proves.

## 2026-12-06 — M0 Bootstrap

### F-0001 Repository state
- **VERIFIED:** `https://api.github.com/repos/JIA6611/Bubble-profiler` returns 200; repository
  is public, has no branches and no commits before this work. GitHub API branch list is empty.
- **VERIFIED:** SSH authentication as JIA6611 succeeds via `ssh -T git@github.com` and
  `ssh -p 443 -T git@ssh.github.com`.

### F-0002 Network constraint (important for reproducibility)
- **VERIFIED:** `github.com` resolves to `20.6.7.17` on this host and TCP/TLS to it times out.
  `api.github.com` (20.205.243.168), `codeload.github.com`, and `ssh.github.com`
  (20.205.243.160) resolve and are reachable.
- **VERIFIED:** `git-upload-pack` over `ssh.github.com:443` works (0.8 s, exit 0). Cloning via
  `git@github.com` (port 22 host) hangs because of the bad `github.com` resolution.
- **WORKAROUND:** `origin` is set to
  `ssh://git@ssh.github.com:443/JIA6611/Bubble-profiler.git`. The canonical repository URL
  remains `https://github.com/JIA6611/Bubble-profiler.git`.
- **LIMITATION:** any automated script on this host must not assume plain `github.com` HTTPS is
  reachable.

### F-0003 Platform identification
- **VERIFIED:** `nvidia-smi` reports NVIDIA GB10, driver 580.178.04, CUDA 13.0,
  compute capability 12.1, Blackwell architecture, persistence enabled.
- **VERIFIED:** `"NVIDIA GB10"` memory usage is "Not Supported"; memory clock and power limit
  are N/A. This is expected for the unified-memory GB10 SoC and constrains memory analysis.
- **VERIFIED:** aarch64, Ubuntu 24.04.5 LTS, kernel 7.0.0-1019-nvidia.

### F-0004 CUPTI installation layout
- **VERIFIED:** CUPTI headers exist at
  `/usr/local/cuda-13.0/targets/sbsa-linux/include`: `cupti.h`, `cupti_activity.h`,
  `cupti_pmsampling.h`, `cupti_pcsampling.h`, `cupti_range_profiler.h`,
  `cupti_profiler_target.h`, `cupti_version.h`, and others.
- **VERIFIED:** `libcupti.so.2025.3.1`, `libcupti.so.13`, `libcupti_static.a` exist at
  `/usr/local/cuda-13.0/targets/sbsa-linux/lib`.
- **VERIFIED:** `/usr/local/cuda/extras/CUPTI/include` does not exist; the toolkit-internal
  SBSA path is authoritative on this machine.
- **ASSUMPTION (to verify in M2):** GB10 PM Sampling support and metric availability. Header
  presence does not imply runtime support.

## 2026-12-06 — M1 Environment Inspection

### F-0005 Complete software stack
- **VERIFIED:** CUPTI API version macro is `CUPTI_API_VERSION 130001` (CUPTI 2025.3.1),
  resolved library `/usr/local/cuda-13.0/targets/sbsa-linux/lib/libcupti.so.2025.3.1`.
- **VERIFIED:** CUPTI samples are installed under `/usr/local/cuda/extras/CUPTI/samples`,
  including `pm_sampling`, `pc_sampling_continuous`, `pc_sampling_start_stop`,
  `range_profiling`, `userrange_profiling`, `autorange_profiling`, `activity_trace_async`,
  and `concurrent_profiling`. These will be used as API references.
- **VERIFIED:** `CUDA_HOME` and `LD_LIBRARY_PATH` are unset; `nvcc` resolves through PATH.
- **VERIFIED:** host has 20 CPUs, ~119 GiB RAM, 547 GiB free disk, no running GPU processes.

### F-0006 Profiling permission risk
- **VERIFIED:** `/proc/driver/nvidia/params` contains `RmProfilingAdminOnly: 1`.
- **ASSUMPTION:** this may block performance-counter profiling (PM Sampling) for the non-root
  user; Activity tracing may be unaffected.
- **RECOMMENDATION:** test both as the normal user in M3/M4; do not use `sudo` or change
  system configuration without user approval.

### F-0007 Instrumentation
- **VERIFIED:** `scripts/phase0/env_check.sh` reproduces the environment inventory and writes
  `data/phase0/processed/environment.json`.
