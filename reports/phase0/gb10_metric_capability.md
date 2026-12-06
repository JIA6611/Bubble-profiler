# GB10 (GB20B) Metric Capability Inventory

Phase 0, milestone M2. Date: 2026-12-06. Host: spark-76b8.
Artifacts:

- `data/phase0/processed/gb10_metric_inventory.csv` / `.json` — 1,496 base metrics
  enumerated from the CUPTI Profiler Host API.
- `data/phase0/processed/metric_pass_results.csv` — 184 derived metric candidates tested
  for hardware passes.
- `data/phase0/processed/pm_sampling_metric_set_v1.txt` — validated 10-metric single-pass set.
- Logs: `reports/phase0/logs/m2_*.log`.

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. Executive Summary

| Question | Answer | Status |
|---|---|---|
| GPU present | NVIDIA GB10, chip name **GB20B**, CC 12.1 | VERIFIED |
| PM Sampling supported by device? | `cuptiProfilerDeviceSupported` → SUPPORTED | VERIFIED |
| PM Sampling usable by this user now? | **NO** — `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` when filling the counter-availability image | VERIFIED |
| Root cause | `RmProfilingAdminOnly: 1` (admin-only performance counters) | VERIFIED (correlated) |
| Metrics enumerable host-side? | YES — 1,496 base metrics via CUPTI Profiler Host API | VERIFIED |
| Derived metrics schedulable in one pass? | 122 of 184 Nsight-derived candidates | VERIFIED (host-side) |
| DRAM metrics? | Not exposed/accepted on GB10; `dram__*` absent from base list, derived names rejected | VERIFIED |
| Range Profiling supported? | Device → SUPPORTED | VERIFIED |
| PC Sampling supported? | Device → SUPPORTED (continuous + kernel-serialized modes in API) | VERIFIED |
| Nsight Compute `--query-metrics` | Blocked by `ERR_NVGPUCTRPERM` (same permission issue) | VERIFIED |

**Overall M2 status: PARTIAL PASS.** Capability is inventoried, but runtime PM Sampling
collection is blocked for the non-root user until permission is granted. This is a
permissions/configuration blocker, not an architecture limitation.

## 2. Method

1. Read installed headers under `/usr/local/cuda/targets/sbsa-linux/include`
   (`cupti_pmsampling.h`, `cupti_profiler_target.h`, `cupti_profiler_host.h`,
   `cupti_pcsampling.h`).
2. Read the official sample `/usr/local/cuda/extras/CUPTI/samples/pm_sampling` and built it
   for `sm_121` with the SBSA include/lib paths.
3. Ran the official sample's `--queryBaseMetrics` path.
4. Built `src/phase0/metric_inventory/probe_device_support.cu` to query device support for
   Range Profiling, PC Sampling, SASS Metrics, and PM Sampling without collecting counters.
5. Built `src/phase0/metric_inventory/enumerate_metrics.cu` to enumerate metrics through
   `cuptiProfilerHostGetBaseMetrics` and to compute `numOfPasses` for config images.
6. Extracted 184 derived metric names from Nsight Compute 2025.3.1's
   `PmSampling.section` and `PmSampling_WarpStates.section`, then tested each through the
   CUPTI host API on GB20B.

Important: `ncu --query-metrics` is **not** a PM Sampling support list. It is Nsight
Compute's metric database and is permission-gated on this host.

## 3. API Distinctions (verified surface)

| Interface | Header | Purpose | GB10 device support | Runtime status |
|---|---|---|---|---|
| CUPTI Activity | `cupti_activity.h` | Kernel/API timeline records | n/a (not gated by `cuptiProfilerDeviceSupported`) | To be tested in M3 |
| CUPTI PM Sampling | `cupti_pmsampling.h` | Periodic device-level hardware metrics | SUPPORTED | **Blocked by privileges** |
| CUPTI PC Sampling | `cupti_pcsampling.h` | Warp/PC stall sampling | SUPPORTED | Not tested; likely privilege-gated |
| CUPTI Range Profiling | `cupti_profiler_target.h` | Multi-pass metrics over user range | SUPPORTED | Not tested; likely privilege-gated |
| CUPTI SASS Metrics | `cupti_sass_metrics.h` | SASS-level metrics | SUPPORTED | Not tested |
| Nsight Compute | `ncu` | Offline/online profile, replay-based | n/a | `ERR_NVGPUCTRPERM` |

These are distinct mechanisms. PM Sampling is not a replacement for Range Profiling;
Range Profiling may replay and does not preserve original concurrency timing.

## 4. Permission Blocker (primary result)

Evidence:

- `probe_device_support`:
  - `pm_counter_availability_size` → `CUPTI_SUCCESS`, size 9,184 bytes.
  - `pm_counter_availability_fill` → result 35, `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`.
- Official sample:
  - `cuptiPmSamplingGetCounterAvailability` at `pm_sampling.h:360` → error 35.
- `ncu --query-metrics`:
  - `ERR_NVGPUCTRPERM — The user does not have permission to access NVIDIA GPU
    Performance Counters`.
- System state:
  - `/proc/driver/nvidia/params` → `RmProfilingAdminOnly: 1`.
  - User is not root; passwordless sudo is unavailable.

Interpretation: the device and the driver support PM Sampling, but the driver policy
restricts counter access to administrators. The size query does not touch counters, which is
why it succeeds; filling the availability image does, which is why it fails.

Impact: M4 (PM Sampling collector) cannot produce samples as the current user. M5 dual
collection is blocked on the PM side. This must be resolved by an explicit user decision
(e.g. privileged run or driver policy change), not by guessing.

## 5. Metric Enumeration Without Privileges

`cuptiProfilerHostInitialize` accepts the chip name and a **null** counter-availability image
on GB20B. The header describes the availability image as "required for future chip support";
GB20B is already supported by CUPTI 2025.3.1, so host-side enumeration works. This is a
VERIFIED host-side result, not a substitute for runtime collection.

Base metrics (from `gb10_metric_inventory.csv`):

| Metric type | Count |
|---|---|
| COUNTER | 813 |
| RATIO | 623 |
| THROUGHPUT | 60 |
| **Unique total** | **1,496** |

Base names are raw building blocks. They are not directly accepted by
`cuptiProfilerHostConfigAddMetrics`: `sm__cycles_active` returns
`CUPTI_ERROR_INVALID_PARAMETER`, while the derived form `sm__cycles_active.avg` produces a
valid config image. Derived metrics are what Nsight sections use.

## 6. Single-Pass Capability

`cuptiPmSamplingSetConfig` rejects config images that require multiple passes
(`CUPTI_ERROR_NOT_SUPPORTED` per the header). Therefore the schedulability criterion used here
is `cuptiProfilerHostGetNumOfPasses == 1`.

Survey of 184 derived metric names extracted from Nsight Compute PM Sampling sections:

| Outcome | Count |
|---|---|
| Accepted by host config API | 129 |
| Rejected (`CUPTI_ERROR_INVALID_PARAMETER`) | 53 |
| Host state error (`CUPTI_ERROR_UNKNOWN`) | 2 |
| **Single-pass (PM Sampling schedulable)** | **122** |
| Accepted but multi-pass | 7 |

Single-pass metrics by hardware unit prefix:

| Prefix | Count |
|---|---|
| l1tex | 34 |
| lts | 31 |
| sm | 29 |
| smsp | 15 |
| tpc | 5 |
| gpc | 4 |
| gr | 3 |
| gpu | 1 |

### 6.1 Chosen first-round set (validated 1 pass)

`data/phase0/processed/pm_sampling_metric_set_v1.txt`:

```text
sm__cycles_active.avg
sm__cycles_elapsed.avg
sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed
gpu__time_duration.sum
l1tex__t_sector_hit_rate.pct
l1tex__t_sectors.sum
l1tex__t_sectors_lookup_miss.sum
lts__t_sectors.sum
lts__average_t_sector_hit_rate_realtime.pct
gpc__cgas_active_realtime.avg
```

This set covers SM activity, tensor-pipe activity, GPU time, L1/L2 traffic and hit rate, and
CTA activity. It contains no DRAM metric because none is available (Section 7) and no warp
metric because warp counters force a second pass (Section 8).

### 6.2 Set-combination findings

- SM + Tensor + GPU time → 1 pass.
- Adding L1 hit rate and L2 sectors → still 1 pass.
- Adding FMA pipe → 1 pass in the tested 4-metric context (but 2 passes in a larger set;
  scheduling is context-dependent, so the final set is validated as a whole).
- Adding `l1tex__throughput...` → 6-7 passes (not usable).
- SM + any warp metric (`warps_active`, `warps_eligible`, stalls) → 2+ passes.
- Combining warp metrics → 2-3 passes.

**RECOMMENDATION:** freeze the 10-metric set for the first M4/M5 experiment. Warp/scheduler
analysis requires a separate metric config and a separate collection run, and its samples are
device-level.

## 7. DRAM / Memory Findings

- **VERIFIED:** no `dram__*` metric appears in the 1,496 base metrics.
- **VERIFIED:** `dram__throughput.avg.pct_of_peak_sustained_elapsed` returns
  `CUPTI_ERROR_INVALID_PARAMETER` on GB20B.
- **INTERPRETATION (ASSUMPTION):** GB10's unified-memory architecture does not expose discrete
  DRAM counters through this path; memory behavior must be inferred from L1TEX/LTS counters and
  host-side UMA effects.
- **LIMITATION:** the brief asks for DRAM activity; on GB10 it is not available through PM
  Sampling as tested. L2 (LTS) sector counts and hit rates are the closest supported proxies.
- **VERIFIED:** `lts__throughput.avg.pct_of_peak_sustained_elapsed` is accepted but requires
  3 passes, so it is not PM-Samplable; it belongs to Range Profiling.
- **VERIFIED:** shared-memory bank-conflict and L1TEX wavefront counters are individually
  single-pass, but they were not included in the first set.

## 8. Compute and Scheduler Findings

Compute:

- `sm__cycles_active.avg` — 1 pass.
- `sm__cycles_elapsed.avg` — 1 pass (in the chosen set).
- `sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed` — 1 pass.
- Tensor sub-pipe HMMA/IMMA active counters — individually 1 pass; adding HMMA to the chosen
  set pushed it to 2 passes, so it was excluded.
- FMA/FMA-heavy pipe counters — individually accepted; combining constraints are
  context-dependent.
- `gpc__cgas_active_realtime.avg` — 1 pass.

Scheduler / warp state (individually tested):

| Metric | Passes | PM-Samplable |
|---|---|---|
| `smsp__warps_active.avg` | 1 (alone) | Yes, alone |
| `smsp__warps_eligible.avg` | 1 (alone) | Yes, alone |
| `smsp__warps_issue_stalled_barrier.avg` | 1 | Yes |
| `smsp__warps_issue_stalled_short_scoreboard.avg` | 1 | Yes |
| `smsp__warps_issue_stalled_math_pipe_throttle.avg` | 1 | Yes |
| `smsp__warps_issue_stalled_lg_throttle.avg` | 1 | Yes |
| `smsp__warps_issue_stalled_long_scoreboard.avg` | 2 | **No** |
| `smsp__warps_issue_stalled_mio_throttle.avg` | 2 | **No** |
| `smsp__warps_issue_stalled_wait.avg` | 1 | Yes |

**LIMITATION:** combining any warp metric with an SM metric requires at least 2 passes, so a
single PM Sampling config cannot collect SM utilization and warp stalls together. Long
Scoreboard and MIO Throttle are not PM-Samplable at all (2 passes). Phase 4 must account for
this either by separate sampling runs or by using PC Sampling (if permitted) for stalls.

## 9. Trigger Modes and Sampling Semantics

- **VERIFIED (header):** trigger modes are
  `CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL` and
  `CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_TIME_INTERVAL`.
- **VERIFIED (header):** `GPU_TIME_INTERVAL` is not supported on Turing/GA100; it is supported
  from GA10x onward. GB10 is sm_121, so it is expected to be supported.
- **ASSUMPTION:** GB10 accepts `GPU_TIME_INTERVAL` at runtime; this is not yet tested because
  sampling is privilege-blocked.
- **VERIFIED (header):** samples carry `startTimestamp` and `endTimestamp` from
  `cuptiPmSamplingCounterDataGetSampleInfo`; hardware buffer overflow is reported via the
  `overflow` field of `cuptiPmSamplingDecodeData`.
- **LIMITATION:** PM samples are device-level. Under concurrent kernels they cannot be
  attributed to a single kernel. The alignment layer must store the active kernel set.

## 10. Range Profiling, PC Sampling, and Nsight Compute

- **VERIFIED:** `cuptiProfilerDeviceSupported` reports SUPPORTED for RANGE_PROFILING,
  PC_SAMPLING, SASS_METRICS, and PM_SAMPLING on GB10, with architecture/SLI/vGPU/CC/CMP/WSL all
  SUPPORTED.
- **VERIFIED (header):** PC Sampling defines `COLLECTION_MODE_CONTINUOUS` (kernels not
  serialized) and `COLLECTION_MODE_KERNEL_SERIALIZED` (kernels serialized). The correlation ID
  field is documented as valid only for serialized mode.
- **VERIFIED (header):** PC Sampling exposes stall reasons via
  `cuptiPCSamplingGetNumStallReasons` / `cuptiPCSamplingGetStallReasons`.
- **ASSUMPTION:** PC Sampling and Range Profiling are privilege-gated like PM Sampling; not
  yet tested.
- **VERIFIED:** Nsight Compute's static set `pmsampling` exists with an estimated 411 metrics
  across the `PmSampling` and `PmSampling_WarpStates` sections; this is NC's own set, not a
  CUPTI PM Sampling support list.
- **VERIFIED:** `ncu --query-metrics` fails with `ERR_NVGPUCTRPERM` as the current user.
- **LIMITATION:** Range Profiling / NC replay can serialize or replay kernels; timings from
  those modes must not be treated as original concurrent execution timings.

## 11. Answers to the Brief's Metric Questions

1. GPU supports PM Sampling: **YES at device level**, blocked at user-permission level.
2. PM Sampling metric support: 1,496 base metrics enumerated host-side; 122 of 184 tested
   derived metrics are single-pass schedulable; runtime sample collection unverified.
3. GPU_TIME_INTERVAL trigger: **supported by the API and expected on GB10**, runtime unverified.
4. Single-pass metric sets: the validated 10-metric set in Section 6.1.
5. Set contents: SM cycles active/elapsed, tensor-pipe percent, GPU time, L1/L2 sectors and hit
   rates, GPC CTA activity.
6. Metrics requiring Range Profiling: multi-pass/derived throughput metrics such as
   `lts__throughput...`, and any config with `numOfPasses > 1`. Long Scoreboard / MIO Throttle
   stalls cannot be PM-sampled at all.
7. PC Sampling metrics: PC and stall-reason distributions; continuous vs serialized trade-off;
   runtime unverified.
8. Permission/configuration limits: `RmProfilingAdminOnly: 1` blocks counters for non-root;
   `ncu --query-metrics` fails; PM availability fill fails with error 35.

## 12. Next Steps

1. Obtain explicit user approval for one of: (a) a temporary privileged collection run, or
   (b) changing `RmProfilingAdminOnly` (requires a system-level decision), or (c) accepting a
   PM-Sampling-blocked Phase 0.
2. Meanwhile, proceed with M3 (CUPTI Activity), which does not require counters and is not
   blocked.
3. Once counters are accessible, run the official sample and the M4 collector with
   `pm_sampling_metric_set_v1.txt` at a 100 us interval, and record actual sample timestamps.
4. Re-test `GPU_TIME_INTERVAL` and `GPU_SYSCLK_INTERVAL` against Activity timestamps in M5.

## 13. Reproduce

```bash
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"

./build/src/phase0/metric_inventory/probe_device_support
./build/src/phase0/metric_inventory/enumerate_metrics
./build/src/phase0/metric_inventory/enumerate_metrics --passes
./build/src/phase0/metric_inventory/enumerate_metrics \
  --metrics-file data/phase0/processed/candidate_metrics_ncu_pmsampling.txt
./scripts/phase0/validate_metric_sets.sh
```
