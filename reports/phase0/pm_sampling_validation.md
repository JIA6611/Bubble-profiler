# CUPTI PM Sampling Validation on GB10

Phase 0, milestone M4. Date: 2026-12-06. Host: spark-76b8.

Artifacts:

- `src/phase0/pm_sampling_collector/pm_sampling_collector.cu` — collector.
- `data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json` — blocker evidence.
- `reports/phase0/logs/m4_pm_sampling_run.log` — run log.
- `data/phase0/processed/pm_sampling_metric_set_v1.txt` — 10-metric single-pass set (M2).

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. Result

**The PM Sampling collector is implemented and builds, but runtime collection is BLOCKED
by driver counter permissions on this host.**

| Item | Result | Status |
|---|---|---|
| Collector builds for `sm_121` | Yes | VERIFIED |
| Metric set accepted as a 1-pass config (host-side) | Yes (M2) | VERIFIED |
| Counter-availability size query | Succeeds (9,184 bytes) | VERIFIED |
| Counter-availability image fill | **Fails** error 35, `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` | VERIFIED |
| PM Sampling enable / start / samples | Not reached | BLOCKED |
| Blocked summary written with real error | Yes, exit code 3 | VERIFIED |
| No fabricated samples/CSV | Confirmed: no `pm_sampling_trace.csv` on the blocked path | VERIFIED |

This is the same blocker isolated in M2 and reproduced by the official CUDA 13.0 sample.
It is a host permission policy (`RmProfilingAdminOnly: 1`), not a GB10 capability gap.

## 2. Implemented API Sequence

Verified against `cupti_pmsampling.h`, `cupti_profiler_host.h`, and the installed official
sample `/usr/local/cuda/extras/CUPTI/samples/pm_sampling`:

```text
cuInit
cuptiProfilerInitialize
cuptiDeviceGetChipName                          -> GB20B
cuptiPmSamplingGetCounterAvailability(size)     -> 9184 bytes
cuptiPmSamplingGetCounterAvailability(fill)     -> BLOCKED HERE (error 35)
--- below this line: implemented, not executed on this host ---
cuptiProfilerHostInitialize(chip, availability)
cuptiProfilerHostConfigAddMetrics(10 metrics)
cuptiProfilerHostGetConfigImageSize / GetConfigImage
cuptiProfilerHostGetNumOfPasses                 -> must be 1
cuptiPmSamplingEnable
cuptiPmSamplingSetConfig(trigger, interval, hw buffer)
cuptiPmSamplingGetCounterDataSize
cuptiPmSamplingCounterDataImageInitialize
cuptiPmSamplingStart
  ... controlled workload ...
cuptiPmSamplingStop
cuptiPmSamplingDecodeData
cuptiPmSamplingGetCounterDataInfo
  for each sample: cuptiPmSamplingCounterDataGetSampleInfo +
                   cuptiProfilerHostEvaluateToGpuValues
cuptiPmSamplingDisable
cuptiProfilerHostDeinitialize / cuptiProfilerDeInitialize
```

The collector refuses a config with `numOfPasses != 1`, as `cuptiPmSamplingSetConfig`
documents that multi-pass images are unsupported.

## 3. Metric Set

`data/phase0/processed/pm_sampling_metric_set_v1.txt` (validated 1 pass in M2):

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

Device-level, 100 µs default interval, 10,000-sample capacity, 16 MiB hardware buffer,
`KEEP_OLDEST` append mode. Trigger defaults to `auto`: try `GPU_TIME_INTERVAL`, fall back to
`GPU_SYSCLK_INTERVAL` only if the API rejects the time-based mode. No silent metric
substitution occurs.

## 4. Blocker Evidence

`pm_sampling_summary.json`:

```json
{
  "status": "BLOCKED",
  "stage": "counter_availability",
  "chip_name": "GB20B",
  "error": {
    "call": "cuptiPmSamplingGetCounterAvailability(fill)",
    "code": 35,
    "string": "CUPTI_ERROR_INSUFFICIENT_PRIVILEGES"
  },
  "blocked": true,
  "metric_count": 10,
  "samples": {"total": 0, "populated": 0, "completed": 0},
  "csv_rows": 0
}
```

The process exits with code 3. `pm_sampling_trace.csv` is intentionally **not created**,
because no samples exist. Downstream code must treat a missing CSV plus a BLOCKED summary
as "not collected", never as "zero activity".

Corroboration:

- M2 official sample: same call, same error 35 (`m2_official_sample_query.log`).
- M2 device probe: size query success, fill error 35 (`m2_device_support_probe.log`).
- `ncu --query-metrics`: `ERR_NVGPUCTRPERM`.
- `/proc/driver/nvidia/params`: `RmProfilingAdminOnly: 1`; user is non-root; `sudo -n`
  requires a password.

## 5. What Has NOT Been Verified

Because execution stops at the availability fill, the following are **unverified**:

- Whether `GPU_TIME_INTERVAL` is accepted at runtime on GB10.
- Whether `cuptiPmSamplingEnable`, `SetConfig`, and `Start` succeed for this metric set.
- Actual sample count, interval stability, and hardware-buffer overflow behavior.
- Whether PM sample timestamps share a domain with CUPTI Activity timestamps.
- Metric value evaluation via `cuptiProfilerHostEvaluateToGpuValues`.

The code for these stages follows the installed official sample and headers but has not run
on this host. It must not be described as working until it produces samples.

## 6. Expected Output Schema (once unblocked)

`pm_sampling_trace.csv`:

```text
sample_index,start_ns,end_ns,duration_ns,<metric 1>,<metric 2>,...
```

One row per populated sample; values are doubles from
`cuptiProfilerHostEvaluateToGpuValues`. `pm_sampling_summary.json` adds sample counts,
overflow flag, decode stop reason, trigger used, interval, and metric list.

## 7. Unblock Options (user decision required)

1. **Privileged one-off run.** The user runs the collector (or the official sample) with
   sufficient privileges while the non-root agent remains the experiment owner. No system
   configuration is changed by the agent.
2. **Change `RmProfilingAdminOnly` to 0** (requires a driver/module parameter decision and
   likely a reboot). This is a system-level change; it must be explicitly approved and is
   outside the agent's permitted actions.
3. **Accept a PM-blocked Phase 0.** Continue with Activity-based collection, document the
   limitation, and carry PM Sampling to a later phase on a host where counters are enabled.

No `sudo`, driver, CUDA, Nsight, clock, or power-limit change has been made.

## 8. Reproduce

```bash
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"
./build/src/phase0/pm_sampling_collector/pm_sampling_collector \
  --out data/phase0/processed/pm_sampling_m4
echo $?   # 3 = blocked by CUPTI_ERROR_INSUFFICIENT_PRIVILEGES
```
