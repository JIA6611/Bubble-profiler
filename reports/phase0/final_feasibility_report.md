# BubbleScope Phase 0 — Final GB10 Feasibility Report

Date: 2026-12-06
Branch: `phase0/gb10-feasibility`
Commits: M0 `f34ded6`, M1 `c292f19`, M2 `5a8cfaa`, M3 `2ececa8`, M4 `ec8b4ff`,
M5 `6b861ee`, M6 reported here.
Scope: Phase 0 only. No Phase 1–5 work is claimed.

## Final verdict

**PARTIAL PASS**

- **PASS:** CUPTI Activity is a reliable, low-perturbation kernel-timeline source on
  GB10 for the non-root user, with timestamps demonstrably on the host
  `CLOCK_REALTIME` timeline.
- **BLOCKED:** CUPTI PM Sampling, PC Sampling, and Range Profiling counter paths
  cannot run under the current driver permission policy
  (`RmProfilingAdminOnly: 1`). This is a permission boundary, not evidence that GB10
  lacks the hardware capability; the APIs are exposed and partially configurable.
- **NOT VALIDATED:** Activity↔PM fused collection, PM timestamp behavior, PM
  overhead, and any counter-based attribution.

Phase 0 therefore does not meet the full PASS condition, but it is not wholly
blocked: the Activity-based half of the research infrastructure is measured and
usable.

## Evidence map

| Claim | Primary artifact |
|---|---|
| Host and software versions | `reports/phase0/environment_report.md`, `data/phase0/processed/environment.json` |
| Device/API support | `reports/phase0/logs/m2_device_support_probe.log` |
| Metric inventory and passes | `reports/phase0/gb10_metric_capability.md`, `data/phase0/processed/gb10_metric_inventory.{csv,json}`, `metric_pass_results.csv` |
| Activity works, trace valid | `reports/phase0/activity_validation.md`, `data/phase0/processed/activity_m3/`, `reports/phase0/logs/m3_*.log` |
| PM blocker in-process | `reports/phase0/pm_sampling_validation.md`, `data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json` |
| Clock offset | `reports/phase0/timestamp_alignment.md`, `data/phase0/processed/alignment_m5/clock_offset_summary.json` |
| Dual-process failure isolation | `data/phase0/processed/alignment_m5/dual/dual_summary.json` |
| PC/Range/Nsight capability | `reports/phase0/deep_profiling_capability.md`, `data/phase0/processed/deep_profiling_m6/*.json`, `reports/phase0/logs/m6_*.log` |
| Overhead | `reports/phase0/overhead_evaluation.md`, `data/phase0/processed/overhead_m6/overhead_summary.json` |
| Running log of findings | `reports/phase0/findings.md` (F-0001 … F-0024) |

## The 14 required questions

### Q1. What is the actual GPU model of this DGX Spark?

**Answer:** NVIDIA GB10 (SoC), chip name **GB20B**, compute capability **12.1**,
Blackwell architecture, aarch64/SBSA, unified memory. The product is the
NVIDIA DGX Spark.

**Evidence:** `nvidia-smi` and CUDA device properties in
`reports/phase0/environment_report.md`; `cuptiDeviceGetChipName` returns `GB20B`
(`data/phase0/processed/deep_profiling_m6/range_profiling_probe.json`).

**Status:** VERIFIED.

### Q2. What are the actual CUDA, Driver, and CUPTI versions?

**Answer:**

- Driver: **580.178.04**
- CUDA toolkit/runtime: **13.0**
- CUPTI: **2025.3.1** (`CUPTI_API_VERSION 130001`), library
  `libcupti.so.2025.3.1`
- Nsight Systems: **2025.3.2**
- Nsight Compute: **2025.3.1**

**Evidence:** `reports/phase0/environment_report.md`,
`reports/phase0/logs/m6_nsight_versions.log`, M3/M4 summaries
(`cupti_api_version: 130001`).

**Status:** VERIFIED.

### Q3. Can PM Sampling run?

**Answer:** **No, not for this user.** GB10 device support for PM Sampling is
`SUPPORTED`, and host-side configuration works, but the runtime sequence stops at
`cuptiPmSamplingGetCounterAvailability(fill)` with error 35,
`CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`. The official CUDA 13.0 `pm_sampling` sample
fails at the same call. Zero samples were collected.

**Evidence:** `reports/phase0/pm_sampling_validation.md`,
`data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json`,
`reports/phase0/logs/m4_pm_sampling_run.log`, `reports/phase0/findings.md`
F-0008/F-0009/F-0018.

**Status:** BLOCKED (permission). Device capability itself remains unproven at
runtime.

### Q4. Which PM Sampling metrics does GB10 support?

**Answer:** Host-side enumeration exposes **1,496 base metrics**: 813 COUNTER,
623 RATIO, 60 THROUGHPUT. Base names are not directly schedulable; derived names
are required. Of 184 derived PM-Sampling candidate names extracted from Nsight
Compute sections, **129 were accepted** by the host config builder (53
`CUPTI_ERROR_INVALID_PARAMETER`, 2 `CUPTI_ERROR_UNKNOWN`). There are **no
`dram__*` metrics**; L1TEX/LTS are the available memory proxies.

**Evidence:** `reports/phase0/gb10_metric_capability.md`, F-0010/F-0011,
`data/phase0/processed/gb10_metric_inventory.{csv,json}`,
`data/phase0/processed/metric_pass_results.csv`.

**Status:** VERIFIED for host enumeration/schedulability; not verified for runtime
sample values because collection is blocked.

### Q5. Which metrics belong to the same single-pass metric set?

**Answer:** A validated 10-metric set builds a config image with
`numOfPasses = 1`, the precondition for PM Sampling:

1. `sm__cycles_active.avg`
2. `sm__cycles_elapsed.avg`
3. `sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed`
4. `gpu__time_duration.sum`
5. `l1tex__t_sector_hit_rate.pct`
6. `l1tex__t_sectors.sum`
7. `l1tex__t_sectors_lookup_miss.sum`
8. `lts__t_sectors.sum`
9. `lts__average_t_sector_hit_rate_realtime.pct`
10. `gpc__cgas_active_realtime.avg`

Of the 129 accepted derived metrics, **122 are single-pass**; 7 require more
passes (four 2-pass, one 3-pass, one 6-pass, one 17-pass). SM and warp/scheduler
metrics cannot share one pass; `lts__throughput...` needs 3 passes and is a Range
Profiling candidate, not a PM-Sampling metric.

**Evidence:** `data/phase0/processed/pm_sampling_metric_set_v1.txt`, F-0011,
`metric_pass_results.csv`.

**Status:** VERIFIED (config-image construction only; samples blocked).

### Q6. Can Activity reliably record the kernel timeline?

**Answer:** **Yes.** For the non-root user, Activity collection produced the
expected records with zero drops and passed validation:

- M3 canonical run: 10 kernels, 1 memset, 0 memcpy, 0 dropped, 61.23 ms span;
  compute kernel 6.749–6.802 ms, memory kernel 0.499–0.551 ms, GPU gaps
  5.548–5.827 ms for a 5 ms host sleep.
- M5 dual-process run: 20 kernels over 10 repetitions, 0 dropped, 124.48 ms span.
- Task 7 overhead: 10 of 10 Activity runs passed the same validator, each with
  10 kernels and 0 dropped.

**Evidence:** `reports/phase0/activity_validation.md`,
`data/phase0/processed/activity_m3/activity_summary.json`,
`data/phase0/processed/alignment_m5/dual/dual_summary.json`,
`reports/phase0/logs/m6_overhead_activity.log`.

**Status:** VERIFIED. Limitations: single stream in these tests; no multi-stream
concurrency stress; validator checks structure/order/gaps, not semantic
correctness of every field.

### Q7. Can the two data sources run at the same time?

**Answer:** **Not established.** PM Sampling never starts, so simultaneous
running Activity + PM collection is unverified. What was established is failure
isolation: a process that enables Activity and then fails PM initialization at
counter availability continues to collect valid Activity records (20 kernels,
0 dropped). That is not evidence that the PM engine can run concurrently with
Activity.

**Evidence:** `data/phase0/processed/alignment_m5/dual/dual_summary.json`,
`reports/phase0/timestamp_alignment.md` §3.2.

**Status:** BLOCKED.

### Q8. Can timestamps be correlated reliably?

**Answer:** **For Activity ↔ host time, yes.** Over 2,000 bracketed samples,
`CLOCK_REALTIME_ns - cuptiGetTimestamp_ns` has median **0 ns**, p05/p95
**-8/+8 ns**, MAD 8 ns, and 1,999/2,000 samples within ±100 ns. The sole outlier
is sample 0 (-123.9 µs) with a 247.9 µs bracket, consistent with process-start
scheduling. Identity mapping is therefore adequate at this resolution.

**For Activity ↔ PM Sampling, unmeasured.** No PM sample exists, so the PM
timestamp domain and offset are unknown. No transform is claimed.

**Evidence:** `data/phase0/processed/alignment_m5/clock_offset_summary.json`,
`clock_offset_samples.csv`, `reports/phase0/timestamp_alignment.md` §3.1.

**Status:** VERIFIED (Activity↔host); BLOCKED (Activity↔PM).

### Q9. What are the time-correlation error and limits?

**Answer:**

- Clock offset: ±8 ns at p05/p95 (MAD 8 ns), median 0.
- Activity→host event pairing: `kernel_start - host_start` median **22.6 µs**,
  p95 **69.2 µs**, max 153.2 µs over 20 launches; `host_end - kernel_end` median
  **1.1 µs**, p95 1.9 µs. These are launch/synchronization latencies, not clock
  error.
- The first sample after process start can show a ~100 µs scheduling outlier.
- Limit: PM sample latency, cadence, and mapping to kernels are unknown; under
  concurrency, PM samples are device-level and cannot be assigned to a single
  kernel by timestamp alone.
- Limit: the workload's host phases are now `CLOCK_REALTIME`, but M3's canonical
  host CSV used `CLOCK_MONOTONIC`; durations remain comparable, absolute
  timestamps do not.

**Evidence:** `activity_host_alignment.json`, `timestamp_alignment.md` §3.3,
F-0016/F-0022.

**Status:** VERIFIED with stated bounds.

### Q10. How large is profiling overhead?

**Answer:** For the controlled 5-repetition workload (10 trials per
configuration, interleaved):

| Metric | No profiling | Activity | Delta |
|---|---|---|---|
| Compute phase | 6.878 ± 0.015 ms | 6.897 ± 0.010 ms | +0.27% |
| Memory phase | 0.521 ± 0.009 ms | 0.525 ± 0.006 ms | +0.88% |
| Gap phase | 5.388 ± 0.058 ms | 5.450 ± 0.075 ms | +1.15% |
| Workload wall | 72.011 ± 0.473 ms | 75.214 ± 0.536 ms | **+4.45%** (+3.20 ms) |

The wall delta is one-time enable/flush path cost per process on this workload,
not per-record cost; the experiment does not separate fixed from per-repetition
cost. PM-only and Activity+PM overhead are **unmeasured** and no estimate is
substituted.

**Evidence:** `reports/phase0/overhead_evaluation.md`,
`data/phase0/processed/overhead_m6/overhead_summary.json`,
`reports/phase0/logs/m6_overhead_analysis.log`.

**Status:** PARTIAL PASS.

### Q11. Which functions are limited by hardware, driver, or version?

**Answer:**

- **Driver policy:** non-root counter access is denied (`RmProfilingAdminOnly: 1`).
  PM Sampling fails at counter availability; PC Sampling enable/configure succeed
  but `cuptiPCSamplingStart` fails; Range Profiling availability fill fails;
  `ncu --query-metrics` fails `ERR_NVGPUCTRPERM`.
- **Hardware/metric database:** no DRAM metrics on GB10 unified memory; L1TEX/LTS
  are proxies. SM + warp metrics need separate passes; some LTS metrics need
  multiple passes and are not PM-Samplable.
- **CUPTI version/API:** CUDA 13.0 CUPTI 2025.3.1; legacy profiling APIs are
  deprecated. PM Sampling rejects multi-pass configs.
- **Platform:** `nvidia-smi` reports no GPU memory usage/clock/power limit; Nsight
  Systems disables CPU IP sampling and CPU context-switch tracing on this host.
- **Tooling:** CUPTI SBSA samples are not directly buildable in place because the
  SBSA packaging lacks `extras/CUPTI/include`, `lib64`, and `libpcsamplingutil`;
  BubbleScope used its own probes/collectors instead.

**Evidence:** `gb10_metric_capability.md`, `deep_profiling_capability.md`,
`environment_report.md`, F-0009/F-0011/F-0018.

**Status:** VERIFIED.

### Q12. What does this imply for the later microbenchmarks?

**Answer:**

- Phase 1 can start with **Activity-only** measurements: kernel duration,
  launch/synchronization behavior, gaps, stream overlap, and correlation IDs.
- Phase 1 cannot yet produce per-operator **counter signatures** (SM occupancy,
  tensor activity, cache hit rates) or stall attribution. Those require the PM /
  PC / Range permission decision.
- Microbenchmark design should therefore separate two tracks: (a) timeline and
  concurrency characterization now; (b) resource-signature characterization once
  counters are available.
- If counters become available, use the frozen 10-metric single-pass set for PM
  Sampling and a separate run for warp/stall metrics to avoid pass conflicts.
- Do not design a DRAM-bandwidth signature on GB10; use L1TEX/LTS sector and
  hit-rate proxies, and state the proxy limitation.
- The Activity wall overhead (+4.45% here) must be re-measured per microbenchmark
  class rather than assumed.

**Evidence:** Q4/Q5/Q10/Q11 and `docs/experiment_plan.md` Phase 1.

**Status:** RECOMMENDATION, grounded in measured limits.

### Q13. Which metrics are recommended for the next phase?

**Answer:**

- **Timeline (works today):** Activity `CONCURRENT_KERNEL` fields (start, end,
  duration, stream, correlation ID, grid/block, registers, static/dynamic shared
  memory) plus memcpy/memset records.
- **PM Sampling (when unblocked):** the 10-metric single-pass set in Q5.
- **Separate warp run (when unblocked):** `smsp__warps_issue_stalled_long_scoreboard.avg`
  and `smsp__warps_issue_stalled_mio_throttle.avg`; each needs ≥2 passes
  individually, so it cannot join the SM set.
- **Range Profiling (when unblocked):** LTS throughput / multi-pass metrics such
  as `lts__throughput...` (3 passes).
- **PC Sampling (when unblocked):** per-PC stall attribution, with the caveat that
  start is currently denied even though 36 stall reasons are enumerable.

**Status:** RECOMMENDATION.

### Q14. Is the system ready to enter Phase 1?

**Answer:** **Conditionally, yes for Activity-based work; no for counter-based
work.** Phase 1's timeline/concurrency characterization can begin now. Any Phase 1
task that depends on PM Sampling, PC Sampling, Range Profiling, Nsight Compute
counters, or per-kernel stall attribution must wait for a user-approved counter
access route.

**Status:** PARTIAL PASS.

## Why the verdict is not PASS

A full PASS requires evidence that PM Sampling runs and fuses with Activity. It
does not: PM Sampling cannot collect a single sample for this user, so the PM
timestamp domain, sample rate, overflow behavior, per-phase signal, and fused
`aligned_trace.csv` are all missing. Claiming PASS would require fabricating or
borrowing data, which is prohibited.

## Why the verdict is not BLOCKED overall

Activity collection is real, repeatedly validated, and clock-aligned to host time;
GB10 exposes all four profiler APIs and accepts PM/PC configuration up to the
permission gate. The blocker is an administrative driver policy with known
remediation paths (privileged run or `RmProfilingAdminOnly=0`), not a demonstrated
absence of hardware capability. A substantial part of Phase 1 can proceed.

## Path to a full PASS

1. User decision: run the collectors with sufficient privileges, or approve a
   driver policy change. No sudo/config change has been attempted.
2. Run `pm_sampling_collector` and verify samples, trigger mode, cadence, and
   overflow.
3. Run the 4-configuration × ≥10-rep fusion matrix and measure PM sample timestamps
   against the Activity/`CLOCK_REALTIME` timeline.
4. Re-run Task 7 with PM and both-enabled configurations.
5. Update this report and `timestamp_alignment.md` with real fused data.

## Residual limitations of Phase 0

- Single host, single user, one driver/CUDA state; no clock/power instrumentation.
- Activity tests used one stream; multi-stream concurrency is Phase 1 work.
- Metric acceptance is host-side config-image evidence, not runtime sample
  validation.
- No claim is made that any stall or counter is a bubble root cause; that requires
  the controlled attribution experiments of Phase 4.
- No H100/A100 measurement is used anywhere in this report.
