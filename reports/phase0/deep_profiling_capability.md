# Task 6 — Deep Profiling Capability Survey (GB10)

Date: 2026-12-06
Milestone: M6
Verdict: **PARTIAL PASS** — APIs are exposed and partially configurable, but every
counter-sampling start path is blocked for the non-root user.

## 1. Scope

Task 6 asks which deep-profiling mechanisms exist on GB10, how they differ from
PM Sampling and Activity, and which can actually run in this environment. The
survey covers CUPTI PC Sampling, CUPTI Range Profiling, SASS metrics, and the
Nsight Compute replay model. It does not implement a full deep-profiling
pipeline.

## 2. Mechanisms and distinctions

| Mechanism | API | What it measures | Attribution unit | Replay? |
|---|---|---|---|---|
| CUPTI Activity | `cupti_activity.h` | kernel/memcpy/memset start, end, stream, correlation | per record | No |
| CUPTI PM Sampling | `cupti_pmsampling.h` | periodic device counter snapshots | **device-level** time window | No |
| CUPTI PC Sampling | `cupti_pcsampling.h` | PC/warp stall-reason samples | per PC / SASS instruction | No |
| CUPTI Range Profiling | `cupti_range_profiler.h` | counter deltas over a user range | per range | May require passes |
| SASS Metrics | profiler target API | per-instruction metrics | per SASS instruction | Yes (range infrastructure) |
| Nsight Compute | `ncu` | section-based counter collection | kernel/launch/section | **Yes, replay** |

**VERIFIED distinction:** PM Sampling is a time-sampled, device-scoped signal.
PC Sampling attributes stall samples to code locations. Range Profiling collects
counter deltas over a delimited range and may serialize/replay work. Nsight
Compute's replay changes execution timing and must not be treated as the original
concurrent execution time (see `AGENTS.md` safety rules).

## 3. Runtime results on GB10

Probe: `src/phase0/deep_profiling/deep_profiling_probe.cu`. PC Sampling and
Range Profiling were run in separate processes because the blocked PC session
left CUPTI unable to re-initialize the profiler (`CUPTI_ERROR_NOT_INITIALIZED`)
in the same process. The combined-order attempt is preserved in
`reports/phase0/logs/m6_combined_pc_then_range_attempt.log`; it is not used for
either capability result.

### 3.1 PC Sampling

Artifact: `data/phase0/processed/deep_profiling_m6/pc_sampling_probe.json`.

| Stage | Call | Result |
|---|---|---|
| Enable | `cuptiPCSamplingEnable` | **SUCCESS (0)** |
| Stall reasons | `cuptiPCSamplingGetNumStallReasons` | 36 reasons exposed |
| Configure | `cuptiPCSamplingSetConfigurationAttribute` | **SUCCESS (0)** |
| Start | `cuptiPCSamplingStart` | **BLOCKED (35, `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`)** |
| Stop / GetData | — | not called (start failed) |
| Disable | `cuptiPCSamplingDisable` | 999 `CUPTI_ERROR_UNKNOWN` after failed start |
| Samples | — | 0 collected |

**VERIFIED:** the GB10 driver exposes 36 PC-sampling stall reasons and accepts a
continuous-mode configuration from a non-root process.

**VERIFIED:** the permission gate for PC Sampling is at **start**, not enable or
configure. This differs from PM Sampling, which fails earlier at counter
availability.

**LIMITATION:** no PC samples, stall attribution, or SASS correlation exist for
this host/user.

### 3.2 Range Profiling

Artifact: `data/phase0/processed/deep_profiling_m6/range_profiling_probe.json`.

| Stage | Call | Result |
|---|---|---|
| Initialize | `cuptiProfilerInitialize` | SUCCESS |
| Chip name | `cuptiDeviceGetChipName` | SUCCESS, `GB20B` |
| Availability size | `cuptiProfilerGetCounterAvailability` (null image) | SUCCESS, 9,184 bytes |
| Availability fill | `cuptiProfilerGetCounterAvailability` (fill) | **BLOCKED (35)** |
| Config/Start | — | not reached |

**VERIFIED:** Range Profiling shares the same counter-availability permission
boundary as PM Sampling.

**LIMITATION:** no range metrics, pass counts at runtime, or replay measurements.

### 3.3 Nsight Compute

Artifacts: `reports/phase0/logs/m6_ncu_query_metrics.log`,
`m6_nsight_versions.log`.

- Nsight Compute 2025.3.1 is installed.
- `ncu --query-metrics` reaches the device and then fails with `ERR_NVGPUCTRPERM`,
  the Nsight Compute equivalent of the CUPTI error 35.
- `ncu --list-sets` works (static section metadata); the `pmsampling` set is
  advertised with an estimated 411 metrics. This is a database view, not proof of
  runtime collection (see F-0012).

### 3.4 Nsight Systems

Artifacts: `reports/phase0/logs/m6_nsys_probe.log`, `m6_nsight_versions.log`.

- Nsight Systems 2025.3.2 profiled `/bin/true` successfully (exit 0, 112 KiB
  report written to `/tmp`, not committed).
- Warnings: CPU IP/backtrace sampling and CPU context-switch tracing are not
  supported in this environment; those features are disabled by nsys.
- **VERIFIED:** timeline tracing (the Activity-class path) works without counter
  privileges; deep counter collection does not.

## 4. Answers

| Question | Answer | Status |
|---|---|---|
| Is PC Sampling supported on GB10? | Device support SUPPORTED; enable/configure succeed; start blocked by permission | PARTIAL |
| Are stall reasons enumerable? | Yes, 36 reasons exposed without privileges | VERIFIED |
| Is Range Profiling supported? | Device support SUPPORTED; availability fill blocked | PARTIAL |
| Are SASS metrics available? | Device support SUPPORTED; runtime gated by the same counter permission | BLOCKED |
| Does Nsight Compute work? | Static queries work; metric queries fail `ERR_NVGPUCTRPERM`; no replay | BLOCKED |
| Does Nsight Systems timeline work? | Yes, with CPU sampling limitations | VERIFIED |
| Can any deep profiler attribute stalls per kernel today? | No | BLOCKED |
| Can Nsight Compute replay times be used as concurrency evidence? | No, by rule and by measurement | LIMITATION |

## 5. Implication for BubbleScope

**RECOMMENDATION:** Phase 1 can proceed with bubble **detection** from Activity
timelines (gaps, stream overlap, dependency edges) without any privilege change.
Bubble **attribution** to stalls or counters requires the counter-permission
decision; PC Sampling is the most direct route to per-warp stall attribution, and
Range Profiling is the route to pass-based counter deltas. Neither can be claimed
until a privileged run or policy change is approved.

**LIMITATION:** this survey did not test PC Sampling or Range Profiling under a
privileged user. Their success paths, overhead, buffer limits, and GB10-specific
behavior remain unverified.

## 6. Reproduce

```
cmake --build build -j8
./build/src/phase0/deep_profiling/deep_profiling_probe --skip-pc \
  --json data/phase0/processed/deep_profiling_m6/range_profiling_probe.json
./build/src/phase0/deep_profiling/deep_profiling_probe --skip-range \
  --json data/phase0/processed/deep_profiling_m6/pc_sampling_probe.json
nsys profile --force-overwrite true -o /tmp/bs_nsys_probe /bin/true
ncu --query-metrics
```

Expected on this host: Range availability fill error 35; PC start error 35;
`ncu --query-metrics` reports `ERR_NVGPUCTRPERM`; nsys succeeds.
