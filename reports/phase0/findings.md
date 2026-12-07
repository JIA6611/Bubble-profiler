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

## 2026-12-06 — M2 GB10 Metric Capability

### F-0008 Profiler API device support on GB10
- **VERIFIED:** `cuptiProfilerDeviceSupported` returns `SUPPORTED` for RANGE_PROFILING,
  PC_SAMPLING, SASS_METRICS, and PM_SAMPLING on NVIDIA GB10 (chip name GB20B, CC 12.1), with
  architecture, SLI, vGPU, CC, CMP, and WSL sub-checks all SUPPORTED.
  Evidence: `reports/phase0/logs/m2_device_support_probe.log`.
- **VERIFIED:** `cuptiPmSamplingGetCounterAvailability` size query succeeds (9,184 bytes), but
  the fill call fails with error 35, `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`.
- **LIMITATION:** device support does not imply the current user can collect counters.

### F-0009 PM Sampling permission boundary
- **VERIFIED:** the official CUDA 13.0 `pm_sampling` sample fails at
  `cuptiPmSamplingGetCounterAvailability` (`pm_sampling.h:360`) with the same error 35.
- **VERIFIED:** `ncu --query-metrics` fails with `ERR_NVGPUCTRPERM`; `ncu --list-sets` works.
- **VERIFIED (correlated):** `/proc/driver/nvidia/params` has `RmProfilingAdminOnly: 1`; the
  user is non-root and `sudo -n` requires a password.
- **CONCLUSION:** the blocker is driver permission policy, not GB10 capability. M4/M5 cannot
  collect PM samples until the user decides on a privileged run or policy change.

### F-0010 Host-side metric enumeration
- **VERIFIED:** `cuptiProfilerHostInitialize` works on GB20B with a null counter-availability
  image; a zero-filled image fails. Enumeration therefore works without counter privileges.
- **VERIFIED:** 1,496 unique base metrics: 813 COUNTER, 623 RATIO, 60 THROUGHPUT.
  Artifacts: `data/phase0/processed/gb10_metric_inventory.csv` / `.json`.
- **VERIFIED:** base names are not directly schedulable (`sm__cycles_active` →
  `CUPTI_ERROR_INVALID_PARAMETER`); derived names such as `sm__cycles_active.avg` are.
- **LIMITATION:** host enumeration proves metric exposure and config-image construction, not
  runtime sample validity.

### F-0011 Single-pass metric survey
- **VERIFIED:** of 184 derived metric names extracted from Nsight Compute 2025.3.1
  `PmSampling.section` and `PmSampling_WarpStates.section`: 129 accepted, 53
  `CUPTI_ERROR_INVALID_PARAMETER`, 2 host-state `CUPTI_ERROR_UNKNOWN`; 122 accepted metrics
  require exactly one hardware pass.
  Evidence: `data/phase0/processed/metric_pass_results.csv`, `metrics_pass_survey.log`.
- **VERIFIED:** no `dram__*` metric appears in the base inventory;
  `dram__throughput...` is rejected on GB20B. L2/LTS counters are the available proxies.
- **VERIFIED:** `lts__throughput...` is accepted but needs 3 passes, so it is not
  PM-Samplable; it belongs to Range Profiling.
- **VERIFIED:** any warp/scheduler metric combined with an SM counter needs 2+ passes;
  `smsp__warps_issue_stalled_long_scoreboard.avg` and `..._mio_throttle.avg` individually need
  2 passes.
- **VERIFIED:** a 10-metric set covering SM, tensor, GPU time, L1/L2 sectors and hit rates,
  and GPC CTA activity builds a 1-pass config image.
  Artifact: `data/phase0/processed/pm_sampling_metric_set_v1.txt`.
- **RECOMMENDATION:** freeze this set for the first PM Sampling experiment; collect warp
  metrics in a separate run.

### F-0012 Nsight Compute metric database is not a CUPTI support list
- **VERIFIED:** `ncu --list-sets` reports a `pmsampling` set with an estimated 411 metrics from
  the two PM Sampling sections.
- **VERIFIED:** `ncu --query-metrics` is blocked by `ERR_NVGPUCTRPERM` for this user.
- **LIMITATION:** NC's metric database and estimated counts must not be cited as CUPTI PM
  Sampling runtime support. The CUPTI host API survey in F-0010/F-0011 is authoritative here.

### F-0013 Live review protocol artifacts
- **VERIFIED:** `AGENTS.md` section 11.1 defines the reviewer protocol, atomic-write rules,
  manifest schema, and P0/P1/P2 handling.
- **VERIFIED:** `scripts/phase0/update_review_manifest.py` generates
  `reports/phase0/review_manifest.json` with SHA256 sums via temp-file + rename.
- **VERIFIED:** `reports/phase0/logs/` is no longer ignored by `.gitignore`.

## 2026-12-06 — M3 CUPTI Activity

### F-0014 Activity collection works without profiling privileges
- **VERIFIED:** `activity_collector` built for `sm_121` and ran as the normal user. No
  `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` and no `ERR_NVGPUCTRPERM` occurred, unlike PM
  Sampling and Nsight Compute.
- **VERIFIED:** one run of the controlled workload (5 reps) produced 10 kernel records,
  1 memset record, 0 memcpy records, 0 dropped records, and 1 CUPTI buffer.
  Evidence: `data/phase0/processed/activity_m3/activity_summary.json`.
- **VERIFIED:** `tests/phase0/validate_activity_trace.py` passes on the trace: correct kernel
  counts, alternating compute→memory order, monotonic non-zero timestamps, and GPU gaps of
  at least half the requested host gap.
- **CONCLUSION:** Activity tracing is a viable Phase 0 data source on GB10 even while
  hardware-counter access is blocked.

### F-0015 Controlled timeline measurements
- **VERIFIED (one run, descriptive only):** compute kernel 6.749–6.802 ms
  (mean 6.788 ms), memory kernel 0.499–0.551 ms (mean 0.516 ms), memset 0.655 ms.
  GPU gap from memory-kernel end to the next compute-kernel start: 5.548–5.827 ms for a
  requested 5,000 µs host sleep.
- **VERIFIED:** kernel busy-time sum 36.52 ms over a 61.23 ms span (59.6% active).
- **VERIFIED:** host compute bracket mean 6.880 ms vs GPU 6.788 ms; the ~92 µs difference is
  synchronization/launch/record latency, not kernel execution time.
- **LIMITATION:** single run, single stream, no concurrent kernels; these are not overhead
  or bubble statistics.

### F-0016 Activity timestamp domain
- **VERIFIED:** activity timestamps are nanosecond values numerically consistent with Unix
  epoch. First record `1796556461914165562` ns maps to `2026-12-06T11:27:41.914Z`; the trace
  file was written 68 ms later. The run was at 19:27 local (UTC+8).
- **ASSUMPTION:** the exact CUPTI↔CLOCK_REALTIME nanosecond offset may be nonzero; M5 must
  measure it with `cuptiGetTimestamp` and `clock_gettime(CLOCK_REALTIME)` in one process.
- **LIMITATION:** the workload's host phase CSV currently uses `CLOCK_MONOTONIC`, so it
  cannot be directly differenced against CUPTI timestamps. M5 will record `CLOCK_REALTIME`.

### F-0017 Activity instrumentation
- **VERIFIED:** `scripts/phase0/run_activity_experiment.sh` reproduces collection and
  validation; tested with (reps=3, gap=2 ms) and the canonical (reps=5, gap=5 ms).
- **VERIFIED:** `CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL`, `MEMCPY`, and `MEMSET` are enabled;
  records are parsed as `CUpti_ActivityKernel10`, `Memcpy6`, and `Memset4`.

## 2026-12-06 — M4 CUPTI PM Sampling

### F-0018 PM Sampling collector implemented; runtime blocked at the same boundary
- **VERIFIED:** `pm_sampling_collector` builds for `sm_121` and implements the full documented
  sequence: profiler init, chip name, availability image, host config image, pass check,
  enable, set config, counter-data image, start/stop, decode, per-sample timestamp and value
  evaluation.
- **VERIFIED:** the run stops at `cuptiPmSamplingGetCounterAvailability(fill)` with error 35
  and stage `counter_availability`; `pm_sampling_summary.json` records status `BLOCKED` and
  exit code is 3.
- **VERIFIED:** no `pm_sampling_trace.csv` is created on the blocked path; zero samples are
  reported. The collector does not fabricate data or silently fall back to another metric.
- **LIMITATION:** stages after the availability fill (trigger mode, enable, config, sampling,
  evaluation) are implemented but unexecuted on this host.

### F-0019 Trigger-mode fallback policy
- **VERIFIED:** the collector requests `GPU_TIME_INTERVAL` first and falls back to
  `GPU_SYSCLK_INTERVAL` only if the API rejects the request; the chosen mode is recorded.
- **ASSUMPTION:** GB10 accepts `GPU_TIME_INTERVAL` at runtime; unverified because sampling
  never starts.
- **LIMITATION:** a blocked summary has empty `trigger_used` and `sampling_interval=0`
  because configuration was never reached.

## 2026-12-06 — M5 Timestamp Alignment

### F-0020 CUPTI timestamps are CLOCK_REALTIME nanoseconds
- **VERIFIED:** `clock_offset_probe` collected 2,000 bracketed samples; median
  `CLOCK_REALTIME_ns - cuptiGetTimestamp_ns` is 0 ns, p05/p95 are -8/+8 ns, median
  absolute deviation is 8 ns, and 1,999/2,000 offsets are within ±100 ns.
  Evidence: `data/phase0/processed/alignment_m5/clock_offset_summary.json`.
- **VERIFIED:** sample 0 is the only >1 µs outlier (-123.9 µs); its bracket was 247.9 µs,
  consistent with process-start scheduling.
- **CONCLUSION:** no epoch correction is needed to compare CUPTI Activity timestamps with
  host `CLOCK_REALTIME` at this host and resolution.

### F-0021 Dual-process attempt isolates PM failure from Activity
- **VERIFIED:** `dual_collector` enables Activity, attempts full PM Sampling setup, and on
  error 35 records `PARTIAL_PM_BLOCKED` and continues Activity-only.
- **VERIFIED:** canonical 10-rep run produced 20 kernel records, 1 memset, 0 dropped records,
  and validator PASS over a 124.48 ms span.
  Evidence: `data/phase0/processed/alignment_m5/dual/dual_summary.json`.
- **LIMITATION:** this proves failure isolation, not simultaneous running of Activity and PM
  Sampling; PM never started.

### F-0022 Activity↔host event pairing
- **VERIFIED:** with identity clock mapping, `kernel_start - host_start` has median 22.6 µs
  and p95 69.2 µs; `host_end - kernel_end` has median 1.1 µs and p95 1.9 µs over 20 launches.
  These deltas are launch/synchronization latency, not clock error.
  Evidence: `activity_host_alignment.json`, `activity_host_alignment.csv`.
- **VERIFIED:** the workload now records `CLOCK_REALTIME` host phases with a `clock_id`
  column, so future runs can be differenced directly against Activity timestamps.

### F-0023 PM fusion remains blocked
- **BLOCKED:** no PM samples exist, so PM timestamp domain, sample latency, overflow, and
  sample-to-kernel mapping are unmeasured; no fused `aligned_trace.csv` was produced.
- **RECOMMENDATION:** when counter access is granted, run the 4-configuration × ≥10-rep
  matrix in `docs/experiment_plan.md` and re-check whether PM sample timestamps share the
  Activity/CLOCK_REALTIME timeline before applying any transform.

### F-0024 Alignment tooling
- **VERIFIED:** `scripts/phase0/analyze_alignment.py` emits the per-launch join CSV and JSON
  with atomic writes; `validate_activity_trace.py` accepts both the Activity-only and dual
  summary schemas.

## 2026-12-06 — M6 Deep Profiling, Overhead, and Final Verdict

### F-0025 PC Sampling is gated at start, not at enable
- **VERIFIED:** `deep_profiling_probe` (isolated process) shows `cuptiPCSamplingEnable`
  SUCCESS, 36 stall reasons enumerable, and
  `cuptiPCSamplingSetConfigurationAttribute` SUCCESS.
- **VERIFIED:** `cuptiPCSamplingStart` fails with error 35
  `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`; no samples or PCs are collected.
- **VERIFIED:** Range Profiling in a clean process reaches chip name `GB20B` and a
  9,184-byte availability size, then the availability fill fails with error 35.
- Evidence: `data/phase0/processed/deep_profiling_m6/{pc_sampling_probe.json,
  range_profiling_probe.json}`, `reports/phase0/logs/m6_*_probe.log`.

### F-0026 Nsight tools at the permission boundary
- **VERIFIED:** Nsight Systems 2025.3.2 profiles `/bin/true` successfully; CPU IP
  sampling and CPU context-switch tracing are unsupported and disabled.
- **VERIFIED:** Nsight Compute 2025.3.1 `ncu --query-metrics` reaches the device but
  reports `ERR_NVGPUCTRPERM`.
- **LIMITATION:** no Nsight Compute replay was run; replay timings are not used.

### F-0027 Activity overhead on the controlled workload
- **VERIFIED:** 10 interleaved trials per configuration (5 reps each): wall time
  72.011 ± 0.473 ms without profiling vs 75.214 ± 0.536 ms with Activity
  (+3.203 ms, +4.45%). Compute phase +0.27%, memory +0.88%, gap +1.15%.
- **VERIFIED:** every Activity run passed the trace validator (10 kernels, 0 dropped).
- **LIMITATION:** one-time enable/flush cost is not separated from per-record cost;
  PM-only and Activity+PM overhead are blocked.
- Evidence: `data/phase0/processed/overhead_m6/overhead_summary.json`.

### F-0028 Final Phase 0 verdict
- **VERIFIED:** final report answers all 14 brief questions with artifact references.
- **VERDICT: PARTIAL PASS.** Activity timeline and Activity↔host clock alignment pass;
  PM Sampling/PC Sampling/Range Profiling and fusion are blocked by counter
  permissions. No data is fabricated or borrowed from other GPUs.
- Evidence: `reports/phase0/final_feasibility_report.md`.

### F-0029 Phase 1 readiness
- **RECOMMENDATION:** begin Activity-only operator microbenchmarks; defer any
  counter-signature or stall-attribution work until a user-approved counter access
  route exists. Use the frozen 10-metric single-pass set for the first PM run and a
  separate warp-metric run.

## 2026-12-07 — Privileged Completion (M7)

### F-0030 Authorized privileged route
- **VERIFIED:** the project owner authorized rooted execution. Collectors run as
  root in `docker run --rm --privileged --gpus all` with the host root mounted
  read-only; outputs are chowned back to the invoking user.
- **VERIFIED:** no host driver, CUDA, Nsight, clock, power-limit, or
  `RmProfilingAdminOnly` change was made. Non-root counter access remains denied.
- Evidence: `reports/phase0/pm_sampling_validation.md` §0;
  `scripts/phase0/run_privileged_overhead_experiment.sh`.

### F-0031 PM Sampling success under privilege
- **VERIFIED:** PM Sampling runs end to end: 450 samples in the probe
  (450 CSV rows, `trigger=GPU_TIME_INTERVAL`, 100 µs interval, 0 overflow) and
  704–737 samples/run across 10 PM-only matrix runs.
- **VERIFIED:** the dual collector runs Activity and PM in one process:
  20 Activity kernels and 715–736 PM samples per run, 0 dropped Activity records,
  0 PM overflow, across 10 runs.
- Evidence: `data/phase0/processed/privileged_m7/{pm_probe,dual_probe}/`,
  `data/phase0/processed/overhead_m7/{pm,both}/run_1..10/`,
  `reports/phase0/logs/m7_privileged_{pm,dual}_probe.log`.

### F-0032 PM↔Activity fusion
- **VERIFIED:** PM samples use the same `CLOCK_REALTIME` ns timeline as Activity;
  sample cadence median 100,008 ns, run-level p95 100,041 ns. 7,241 valid samples
  over 10 dual runs; one startup anomaly per run excluded but retained raw.
- **VERIFIED:** 50.8% of sample midpoints fall inside a kernel interval, matching
  the workload duty cycle; and the signal separates phases:
  `sm__cycles_active.avg` mean 224,896 (compute), 241,086 (memory), 450 (gap);
  `lts__t_sectors.sum` 763,717 (memory) vs 4,405 (compute);
  `lts__average_t_sector_hit_rate_realtime.pct` 0.0 (memory) vs 72.4 (compute).
- **LIMITATION:** PM Sampling is device-level; the fused CSV does not attribute
  samples to single kernels. `l1tex__t_sector_hit_rate.pct` and
  `gpc__cgas_active_realtime.avg` are zero in all 7,241 samples and are excluded
  from semantic claims.
- Evidence: `data/phase0/processed/alignment_m7/`,
  `reports/phase0/timestamp_alignment.md` §0.

### F-0033 Four-configuration overhead matrix
- **VERIFIED:** 10 runs per configuration, 5 workload repetitions per run.
  Wall time: none 71.205 ms, Activity 72.238 ms (+1.45%), PM 73.317 ms (+2.97%),
  Activity+PM 83.695 ms (+17.54%). Phase deltas are ≤1.48% each.
- **VERIFIED:** wall windows include PM stop / PM CSV materialization / forced
  Activity flush, so deltas are upper bounds. The both-configuration cost is
  non-additive, indicating teardown-path work.
- **LIMITATION:** not a general overhead rate; the workload is dominated by a 5 ms
  sleep and the run is short.
- Evidence: `data/phase0/processed/overhead_m7/overhead_summary.json`,
  `reports/phase0/overhead_evaluation.md`.

### F-0034 PC Sampling success and the zero-sample bug
- **VERIFIED:** PC Sampling runs under privilege: the in-repo probe collected
  23,777 samples over 8 PCs (36 stall reasons, 0 dropped); the dedicated collector
  collected 219, 220, and 1,324 samples over 26–27 PCs in three runs.
- **VERIFIED root cause of the earlier zero-sample results:** the configured
  sampling buffer must be a distinct `CUpti_PCSamplingData` object from the one
  passed to `cuptiPCSamplingGetData`. Sharing one object configures and starts
  successfully but yields zero samples on GB10. Both in-repo implementations were
  corrected to use distinct objects, matching the upstream sample.
- **LIMITATION:** the official sample's 36-stall-reason enumeration and short
  controlled kernel do not establish attribution quality under heavy concurrency.
- Evidence: `data/phase0/processed/privileged_m7/deep_profiling/pc_sampling_probe.json`,
  `data/phase0/processed/privileged_m7/pc_collector/run_1..3.json`,
  `reports/phase0/logs/m7_pc_probe_fixed.log`, `m7_pc_collector.log`.

### F-0035 Range Profiling success under privilege
- **VERIFIED:** the in-repo probe's counter-availability fill succeeds (9,184
  bytes). The installed CUDA 13.0 `range_profiling` sample collects 3 ranges at
  1 pass with `sm__ctas_launched.sum` = 196 and passes result verification.
- **VERIFIED:** Nsight Compute still fails in this environment: host non-root
  gives `ERR_NVGPUCTRPERM`; the privileged container gives "Failed to initialize
  the performance metric collection layer". CUPTI counter feasibility does not
  depend on Nsight Compute.
- Evidence: `data/phase0/processed/privileged_m7/deep_profiling/range_profiling_probe.json`,
  `reports/phase0/logs/m7_range_probe_root.log`, `m7_range_sample.log`,
  `m7_ncu_root.log`.

### F-0036 Final Phase 0 verdict after privileged completion
- **VERIFIED:** all Phase 0 milestones M0–M6 are complete with real code, logs,
  and data; PM, dual, fusion, four-configuration overhead, PC Sampling, and Range
  Profiling were exercised on GB10 under the authorized privileged route.
- **VERDICT: PASS**, with the explicit precondition that counter collection uses
  the privileged route. Non-root counter access remains blocked by
  `RmProfilingAdminOnly: 1`; no host policy was changed.
- **LIMITATION:** PM remains device-level; two metrics are always zero; Nsight
  Compute counters are unusable here; Range was surveyed with one single-pass
  metric; no bubble root-cause claim is made.
- Evidence: `reports/phase0/final_feasibility_report.md`.
