# BubbleScope Phase 0 — Final GB10 Feasibility Report

Date: 2026-12-07
Branch: `phase0/gb10-feasibility`
Commits: M0 `f34ded6`, M1 `c292f19`, M2 `5a8cfaa`, M3 `2ececa8`, M4 `ec8b4ff`,
M5 `6b861ee`, M6 `11f251c`; M7 privileged validation is reported here.
Scope: Phase 0 only. No Phase 1–5 work is claimed.

## Final verdict

**PASS — with an explicit privileged-execution precondition for counters.**

Phase 0's feasibility question is answered with real GB10 measurements:

- CUPTI Activity records the kernel timeline with zero dropped records and is
  clock-aligned to host `CLOCK_REALTIME`.
- CUPTI PM Sampling collects samples, has a stable 100 µs cadence, zero overflow,
  and runs concurrently with Activity in one process.
- The four-configuration overhead matrix (none / Activity / PM / Activity+PM) was
  executed with 10 runs per configuration.
- PM samples were fused with Activity and host phases into a real
  `aligned_trace.csv`.
- PC Sampling produces per-PC stall-reason samples (36 reasons), and Range
  Profiling collects real one-pass counter deltas.
- The only counter-permission constraint is satisfied by the project owner's
  authorized privileged route (`docker run --privileged`); no host driver or
  system configuration was changed. Non-root counter access remains denied.

This is a feasibility PASS, not a production-readiness claim. The privileged route
is an operational requirement for counter collection. No per-kernel attribution
from PM Sampling, no root-cause claim, and no Nsight Compute counter result is
asserted.

## Evidence map

| Claim | Primary artifact |
|---|---|
| Host and software versions | `reports/phase0/environment_report.md`, `data/phase0/processed/environment.json` |
| Device/API support | `reports/phase0/logs/m2_device_support_probe.log` |
| Metric inventory and passes | `reports/phase0/gb10_metric_capability.md`, `data/phase0/processed/gb10_metric_inventory.{csv,json}`, `metric_pass_results.csv` |
| Activity works, trace valid | `reports/phase0/activity_validation.md`, `data/phase0/processed/activity_m3/`, `reports/phase0/logs/m3_*.log` |
| Non-root PM blocker (historical) | `reports/phase0/pm_sampling_validation.md` §1, `data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json` |
| Privileged PM samples | `data/phase0/processed/privileged_m7/pm_probe/`, `reports/phase0/logs/m7_privileged_pm_probe.log` |
| Privileged dual Activity+PM | `data/phase0/processed/privileged_m7/dual_probe/`, `reports/phase0/logs/m7_privileged_dual_probe.log` |
| Four-configuration overhead | `reports/phase0/overhead_evaluation.md`, `data/phase0/processed/overhead_m7/overhead_summary.json` |
| PM↔Activity fusion | `reports/phase0/timestamp_alignment.md` §0, `data/phase0/processed/alignment_m7/{aligned_trace.csv,pm_alignment_summary.json}` |
| Clock offset | `reports/phase0/timestamp_alignment.md` §3.1, `data/phase0/processed/alignment_m5/clock_offset_summary.json` |
| PC Sampling runtime | `reports/phase0/deep_profiling_capability.md` §3.1, `data/phase0/processed/privileged_m7/deep_profiling/pc_sampling_probe.json` |
| Range Profiling runtime | `reports/phase0/deep_profiling_capability.md` §3.2, `reports/phase0/logs/m7_range_sample.log` |
| Nsight capability | `reports/phase0/deep_profiling_capability.md` §3.3–3.4, `reports/phase0/logs/m6_ncu_query_metrics.log`, `m7_ncu_root.log` |
| Running log of findings | `reports/phase0/findings.md` (F-0001 … F-0036) |

## Privileged execution method

Host permission state: `RmProfilingAdminOnly: 1`, non-root user `zyx`. The project
owner authorized rooted execution on 2026-12-07. The collectors run as root inside:

```bash
docker run --rm --privileged --gpus all \
  -v /:/host:ro -v "$PWD:/work" -w /work \
  --entrypoint /host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 \
  nvcr.io/nvidia/k8s/dcgm-exporter:latest \
  --library-path /host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib \
  <binary> <args>
```

No driver, CUDA, Nsight, clock, power-limit, or `RmProfilingAdminOnly` change was
made. The host root filesystem is mounted read-only. Outputs are chowned back to
the invoking user.

## The 14 required questions

### Q1. What is the actual GPU model of this DGX Spark?

**Answer:** NVIDIA GB10 (SoC), chip name **GB20B**, compute capability **12.1**,
Blackwell architecture, aarch64/SBSA, unified memory. The product is the
NVIDIA DGX Spark.

**Evidence:** `nvidia-smi` and CUDA device properties in
`reports/phase0/environment_report.md`; `cuptiDeviceGetChipName` returns `GB20B`
in both the non-root (`deep_profiling_m6`) and privileged (`privileged_m7`)
probes.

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
`reports/phase0/logs/m6_nsight_versions.log`, M3/M4/M7 summaries
(`cupti_api_version: 130001`).

**Status:** VERIFIED.

### Q3. Can PM Sampling run?

**Answer:** **Yes, under the authorized privileged route.** PM Sampling runs end
to end on GB10:

- PM-only probe: 450 populated samples, 450 CSV rows, `trigger=GPU_TIME_INTERVAL`,
  100,000 ns interval, 0 overflow.
- PM-only matrix: 10 runs, 704–737 samples/run (median 716), 0 overflow.
- Dual matrix: 10 runs, 715–736 samples/run (median 724), Activity 20 kernels/run,
  0 dropped records.

For the non-root user, collection is still **BLOCKED** at
`cuptiPmSamplingGetCounterAvailability(fill)` with error 35
(`CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`). The privileged result is a real
measurement, not a capability extrapolation.

**Evidence:** `reports/phase0/pm_sampling_validation.md` §0/§1,
`data/phase0/processed/privileged_m7/pm_probe/pm_sampling_summary.json`,
`data/phase0/processed/overhead_m7/{pm,both}/run_1..10/`,
`reports/phase0/logs/m7_privileged_{pm,dual}_probe.log`.

**Status:** VERIFIED (privileged); BLOCKED (non-root).

### Q4. Which PM Sampling metrics does GB10 support?

**Answer:** Host-side enumeration exposes **1,496 base metrics**: 813 COUNTER,
623 RATIO, 60 THROUGHPUT. Base names are not directly schedulable; derived names
are required. Of 184 derived PM-Sampling candidate names extracted from Nsight
Compute sections, **129 were accepted** by the host config builder (53
`CUPTI_ERROR_INVALID_PARAMETER`, 2 `CUPTI_ERROR_UNKNOWN`). There are **no
`dram__*` metrics**; L1TEX/LTS are the available memory proxies.

Runtime evaluation under privilege shows the expected phase behavior for
`sm__cycles_active.avg`, `sm__cycles_elapsed.avg`, `gpu__time_duration.sum`,
`lts__t_sectors.sum`, and `lts__average_t_sector_hit_rate_realtime.pct`. Two
metrics always evaluate to zero on GB10 (`l1tex__t_sector_hit_rate.pct`,
`gpc__cgas_active_realtime.avg`); they are excluded from semantic claims.

**Evidence:** `reports/phase0/gb10_metric_capability.md`,
`data/phase0/processed/alignment_m7/pm_alignment_summary.json`,
`timestamp_alignment.md` §0.2.

**Status:** VERIFIED (host enumeration and runtime values, with stated zero
metrics).

### Q5. Which metrics belong to the same single-pass metric set?

**Answer:** A validated 10-metric set builds a config image with
`numOfPasses = 1`, the precondition for PM Sampling. It was used unchanged in the
privileged runs:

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

**Evidence:** `data/phase0/processed/pm_sampling_metric_set_v1.txt`,
`data/phase0/processed/metric_pass_results.csv`,
`data/phase0/processed/overhead_m7/pm/run_1/pm_sampling_summary.json`.

**Status:** VERIFIED.

### Q6. Can Activity reliably record the kernel timeline?

**Answer:** **Yes.** Activity collection produced the expected records with zero
drops and passed validation in the non-root and privileged runs:

- M3 canonical run: 10 kernels, 1 memset, 0 memcpy, 0 dropped, 61.23 ms span;
  compute kernel 6.749–6.802 ms, memory kernel 0.499–0.551 ms, GPU gaps
  5.548–5.827 ms for a 5 ms host sleep.
- Privileged dual matrix: 10/10 runs with 20 kernels each, 0 dropped.
- Privileged overhead matrix: 10/10 Activity-only runs validator PASS.

**Evidence:** `reports/phase0/activity_validation.md`,
`data/phase0/processed/activity_m3/activity_summary.json`,
`data/phase0/processed/overhead_m7/{activity,both}/run_1..10/`,
`reports/phase0/logs/m7_overhead_{activity,both}.log`.

**Status:** VERIFIED. Limitations: single stream in these tests; no multi-stream
concurrency stress; validator checks structure/order/gaps, not semantic
correctness of every field.

### Q7. Can the two data sources run at the same time?

**Answer:** **Yes.** Under the privileged route, the dual collector runs Activity
and PM Sampling in one process:

- 10 dual runs.
- 20 Activity kernel records per run, 0 dropped.
- 715–736 PM samples per run, 0 hardware-buffer overflow.
- Both traces written for every run.

Failure isolation was also verified earlier for the non-root path: when PM setup
fails, Activity records continue and remain valid. That historical result is not
used as coexistence evidence; the privileged dual runs are.

**Evidence:** `data/phase0/processed/overhead_m7/both/run_1..10/dual_summary.json`,
`reports/phase0/logs/m7_overhead_both.log`,
`data/phase0/processed/privileged_m7/dual_probe/dual_summary.json`.

**Status:** VERIFIED (privileged).

### Q8. Can timestamps be correlated reliably?

**Answer:** **Yes for Activity↔host and, under privilege, for Activity↔PM.**

- Activity↔host: over 2,000 bracketed samples,
  `CLOCK_REALTIME_ns - cuptiGetTimestamp_ns` has median **0 ns**, p05/p95
  **−8/+8 ns**, MAD 8 ns, and 1,999/2,000 samples within ±100 ns. The sole
  outlier is sample 0 (−123.9 µs) with a 247.9 µs bracket, consistent with
  process-start scheduling.
- Activity↔PM: PM samples use the same `CLOCK_REALTIME` ns timeline. Sample
  cadence median is **100,008 ns** (run-level p95 100,041 ns). No epoch
  transform was needed to place sample midpoints inside host phase brackets.
- 7,241 valid PM samples over 10 dual runs; one startup anomaly per run is
  retained raw but excluded from statistics.

**Evidence:** `data/phase0/processed/alignment_m5/clock_offset_summary.json`,
`data/phase0/processed/alignment_m7/{aligned_trace.csv,pm_alignment_summary.json}`,
`timestamp_alignment.md` §0 and §3.1.

**Status:** VERIFIED.

### Q9. What are the time-correlation error and limits?

**Answer:**

- Clock offset: ±8 ns at p05/p95 (MAD 8 ns), median 0.
- Activity→host event pairing: `kernel_start - host_start` median **22.6 µs**,
  p95 **69.2 µs**, max 153.2 µs over 20 launches; `host_end - kernel_end` median
  **1.1 µs**, p95 1.9 µs. These are launch/synchronization latencies, not clock
  error.
- PM cadence: median 100,008 ns, p95 100,041 ns; sample duration is the nominal
  100 µs evaluation window.
- PM sample 0 per run is anomalous (start timestamp far before the timeline) and
  is excluded from statistics.
- 50.8% of sample midpoints fall inside a kernel interval; this is a duty-cycle
  observation, not attribution.
- Limit: PM Sampling is device-level. A sample may cover a kernel and adjacent
  gap time and cannot be assigned to a single kernel by timestamp alone.
- Limit: the first sample after process start can show a ~100 µs scheduling
  outlier; the 128 MiB workload allocation after PM Start creates a ~6.6 ms
  pre-first-kernel window.

**Evidence:** `timestamp_alignment.md` §0, §3.1, §3.3;
`activity_host_alignment.json`; `pm_alignment_summary.json`.

**Status:** VERIFIED with stated bounds.

### Q10. How large is profiling overhead?

**Answer:** Four configurations × 10 runs, 5 workload repetitions per run
(privileged where counters are required):

| Metric | None | Activity | PM only | Activity+PM |
|---|---|---|---|---|
| Compute phase | 6.884 ms | 6.892 ms | 6.892 ms | 6.905 ms |
| Memory phase | 0.518 ms | 0.523 ms | 0.520 ms | 0.526 ms |
| Gap phase | 5.217 ms | 5.203 ms | 5.223 ms | 5.234 ms |
| Wall | 71.205 ms | 72.238 ms | 73.317 ms | 83.695 ms |
| Wall delta vs none | — | **+1.45%** | **+2.97%** | **+17.54%** |

Phase deltas are small (compute +0.12% to +0.31%, memory +0.26% to +1.48%, gap
−0.26% to +0.34%). Wall deltas include PM stop, PM CSV materialization, and the
forced Activity flush, so they are upper bounds. The both-configuration cost is
non-additive (+12.49 ms versus +1.03 and +2.11 ms individually), indicating
teardown-path work rather than steady-state collection.

**Evidence:** `reports/phase0/overhead_evaluation.md`,
`data/phase0/processed/overhead_m7/overhead_summary.json`,
`reports/phase0/logs/m7_overhead_*.log`.

**Status:** VERIFIED (upper bounds; not a general overhead rate).

### Q11. Which functions are limited by hardware, driver, or version?

**Answer:**

- **Driver policy:** non-root counter access is denied
  (`RmProfilingAdminOnly: 1`). Privileged execution unblocks PM, PC, and Range;
  no host policy was changed. Nsight Compute still fails to initialize its metric
  collection layer inside the container.
- **Hardware/metric database:** no DRAM metrics on GB10 unified memory; L1TEX/LTS
  are proxies. Two of the ten PM metrics always evaluate to zero
  (`l1tex__t_sector_hit_rate.pct`, `gpc__cgas_active_realtime.avg`).
- **CUPTI version/API:** CUDA 13.0 CUPTI 2025.3.1; PM Sampling rejects multi-pass
  configs; SM and warp metrics need separate passes.
- **PC Sampling implementation:** the configured sampling buffer must be a
  distinct object from the `GetData` buffer; sharing one object returns zero
  samples on GB10.
- **Platform:** `nvidia-smi` reports no GPU memory usage/clock/power limit; Nsight
  Systems disables CPU IP sampling and CPU context-switch tracing.
- **Tooling:** Nsight Compute counter queries fail on the host non-root
  (`ERR_NVGPUCTRPERM`) and in the privileged container (metric layer init
  failure), even though CUPTI Range Profiling works.

**Evidence:** `gb10_metric_capability.md`, `deep_profiling_capability.md`,
`environment_report.md`, `m7_ncu_root.log`, F-0009/F-0011/F-0018/F-0030–F-0036.

**Status:** VERIFIED.

### Q12. What does this imply for the later microbenchmarks?

**Answer:**

- Phase 1 can measure both **timeline** and **resource-signature** properties:
  Activity for kernel/gap/overlap structure, PM Sampling for device-level
  resource signatures, PC Sampling for per-PC stall attribution.
- Counter collection requires the privileged container route (or a future driver
  policy decision). If privileged runs are operationally unacceptable, Phase 1
  must fall back to Activity-only non-root measurements.
- PM Sampling is device-level. Microbenchmarks should use isolated kernels or
  controlled overlap and must not claim per-kernel counter attribution from PM.
- Do not design a DRAM-bandwidth signature on GB10; use L1TEX/LTS sector and
  hit-rate proxies and state the proxy limitation.
- Use the frozen 10-metric single-pass set for PM Sampling. Exclude the two
  always-zero metrics from analysis. Use separate runs for warp/stall metrics.
- Budget the fixed teardown cost; quote relative overhead on the actual
  microbenchmark duration, not the 17.54% short-run worst case.

**Evidence:** Q3–Q11 and `docs/experiment_plan.md` Phase 1.

**Status:** RECOMMENDATION, grounded in measured limits.

### Q13. Which metrics are recommended for the next phase?

**Answer:**

- **Timeline:** Activity `CONCURRENT_KERNEL` fields (start, end, duration,
  stream, correlation ID, grid/block, registers, static/dynamic shared memory)
  plus memcpy/memset records.
- **PM Sampling:** the 10-metric single-pass set in Q5. Treat
  `sm__cycles_active.avg`, `sm__cycles_elapsed.avg`, `gpu__time_duration.sum`,
  `lts__t_sectors.sum`, and `lts__average_t_sector_hit_rate_realtime.pct` as the
  validated subset; do not use `l1tex__t_sector_hit_rate.pct` or
  `gpc__cgas_active_realtime.avg` semantically on GB10.
- **PC Sampling:** the 36 enumerated stall reasons; per-PC attribution is
  available under privilege.
- **Range Profiling:** single-pass counter deltas such as
  `sm__ctas_launched.sum`; multi-pass metrics (`lts__throughput...`) are
  available in principle but were not exercised.
- **Separate warp run:** `smsp__warps_issue_stalled_long_scoreboard.avg` and
  `smsp__warps_issue_stalled_mio_throttle.avg`; each needs ≥2 passes
  individually, so it cannot join the SM set.

**Status:** RECOMMENDATION.

### Q14. Is the system ready to enter Phase 1?

**Answer:** **Yes**, with an operational precondition. Phase 1's timeline,
concurrency, resource-signature, and per-PC stall work can proceed using the
authorized privileged route for counter collection. If privileged execution is not
available for a given experiment, that experiment is restricted to Activity-only
non-root measurements. Any per-kernel stall attribution or bubble root-cause claim
still requires the controlled experiments of Phase 4.

**Status:** PASS (privileged counter route); Activity-only path works non-root.

## Why the verdict is PASS

The earlier PARTIAL PASS verdict was explicitly conditional on PM Sampling being
unmeasured. The "path to a full PASS" in the prior report had five steps; all five
are now complete:

1. Privileged execution was authorized by the project owner.
2. PM Sampling produced real samples with verified trigger, cadence, and overflow.
3. The 4-configuration × 10-run matrix was executed.
4. Task 7 was re-run with PM and both-enabled configurations.
5. This report and the alignment/overhead/deep-profiling reports were updated with
   the measured data.

No data is fabricated, interpolated, or borrowed from another GPU. The remaining
constraints (privileged execution, device-level PM scope, zero-valued metrics,
Nsight Compute init failure) are documented limitations, not missing Phase 0
deliverables.

## Residual limitations of Phase 0

- Counter collection requires privileged execution; non-root remains denied.
- Single host, single user, one driver/CUDA state; no clock/power instrumentation.
- Activity tests used one stream; multi-stream concurrency is Phase 1 work.
- PM Sampling is device-level and was not used for per-kernel attribution.
- Two PM metrics are always zero on GB10 and are excluded from semantic claims.
- Range Profiling was exercised with one single-pass metric via the installed
  official sample; no in-repo multi-pass range pipeline is claimed.
- Nsight Compute counters and replay were not usable in this environment.
- No claim is made that any stall or counter is a bubble root cause; that requires
  the controlled attribution experiments of Phase 4.
- No H100/A100 measurement is used anywhere in this report.

## Reproduce the key results

See the per-report sections:

- PM: `reports/phase0/pm_sampling_validation.md` §8.
- Overhead: `reports/phase0/overhead_evaluation.md` §5.
- Fusion: `reports/phase0/timestamp_alignment.md` §7 plus
  `python3 scripts/phase0/analyze_pm_alignment.py --root data/phase0/processed/overhead_m7 --out data/phase0/processed/alignment_m7`.
- Deep profiling: `reports/phase0/deep_profiling_capability.md` §6.
