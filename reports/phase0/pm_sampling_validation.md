# CUPTI PM Sampling Validation on GB10

Phase 0, milestone M4. Date: 2026-12-06. Revised: 2026-12-07. Host: spark-76b8.

Artifacts:

- `src/phase0/pm_sampling_collector/pm_sampling_collector.cu` — collector.
- `data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json` — non-root blocker evidence.
- `data/phase0/processed/privileged_m7/pm_probe/` — privileged PM-only run.
- `data/phase0/processed/overhead_m7/{pm,both}/run_1..10/` — privileged PM and dual matrix.
- `data/phase0/processed/alignment_m7/` — fused PM ↔ Activity alignment output.
- `reports/phase0/logs/m7_privileged_pm_probe.log`, `m7_overhead_pm.log`,
  `m7_overhead_both.log`, `m7_pm_smoke.log` — run logs.
- `data/phase0/processed/pm_sampling_metric_set_v1.txt` — 10-metric single-pass set (M2).

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 0. Privileged update (2026-12-07) — runtime collection PASS

The project owner authorized privileged execution on 2026-12-07. No host driver or
system configuration was changed: the collectors run as root inside
`docker run --rm --privileged --gpus all` with the host root filesystem mounted
read-only for loader/library access. The host `RmProfilingAdminOnly` remains `1`.

**VERIFIED:** PM Sampling now runs end to end on GB10 under the authorized
privileged execution route.

| Item | Privileged result | Status |
|---|---|---|
| Counter-availability fill (9,184 bytes) | SUCCESS | VERIFIED |
| `cuptiPmSamplingEnable` / `SetConfig` / `Start` / `Stop` | SUCCESS | VERIFIED |
| Trigger mode used | `GPU_TIME_INTERVAL` (`trigger=time`) | VERIFIED |
| Sampling interval | 100,000 ns requested | VERIFIED |
| PM-only probe (`--reps 3`) | **450 populated samples, 450 CSV rows** | VERIFIED |
| Hardware-buffer overflow | **0** | VERIFIED |
| PM-only matrix (10 runs, 5 reps each) | 704–737 samples/run, min 704 / median 716 / max 737 | VERIFIED |
| Dual Activity+PM matrix (10 runs) | 715–736 samples/run, median 724; 20 kernels/run; 0 dropped Activity records | VERIFIED |
| Sample cadence (dual runs) | median **100,008 ns** per run; p95 100,041 ns | VERIFIED |
| Activity + PM coexist in one process | **Yes**, with samples from both sources | VERIFIED |

Evidence:

- `data/phase0/processed/privileged_m7/pm_probe/pm_sampling_summary.json` —
  `status: OK`, `trigger: time`, `samples.populated: 450`, `overflow: 0`.
- `reports/phase0/logs/m7_privileged_pm_probe.log` —
  `samples=450 rows=450 trigger=time interval=100000 overflow=0`.
- `reports/phase0/logs/m7_privileged_dual_probe.log` —
  `activity_kernels=20 dropped=0 pm_status=OK pm_samples=1357`.
- `data/phase0/processed/alignment_m7/pm_alignment_summary.json` — 10 dual runs,
  7,241 valid PM samples after excluding one startup anomaly per run.

**Scope and limitation:** PM Sampling is device-level. The fused trace places
samples on the host/Activity timeline; it does not attribute a sample to a single
kernel. The 10-metric set contains two metrics that evaluate to zero on GB10
(`l1tex__t_sector_hit_rate.pct`, `gpc__cgas_active_realtime.avg`); they are
retained raw and excluded from semantic claims.

## 1. Non-root result (historical M4 record)

**The PM Sampling collector is implemented and builds, but runtime collection is BLOCKED
by driver counter permissions for the non-root user.** This section is retained as the
permission-boundary record; §0 supersedes it for the authorized privileged run.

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

## 5. What Remains Unverified or Limited

The privileged run verifies trigger, start/stop, sample counts, cadence, overflow,
and timestamp alignment. Remaining limits:

- **Privilege requirement:** non-root execution still stops at counter availability
  (error 35). Counter collection requires the authorized privileged route or a driver
  policy change.
- **Device-level scope:** PM samples are not attributable to one kernel. During
  overlap, only device/execution-group statements are valid.
- **Metric semantics:** two of the ten metrics always evaluate to zero on GB10
  (`l1tex__t_sector_hit_rate.pct`, `gpc__cgas_active_realtime.avg`); no semantic claim
  is made for them. `sm__cycles_active.avg`, `sm__cycles_elapsed.avg`,
  `gpu__time_duration.sum`, `lts__t_sectors.sum`, and
  `lts__average_t_sector_hit_rate_realtime.pct` show the expected compute/memory/gap
  contrast (see `timestamp_alignment.md` §0).
- **Single workload class:** one controlled compute/memory/gap workload on one GB10.
- **No root-cause claim:** a PM signal difference is not evidence that a stall causes a
  bubble; that requires the controlled attribution experiments of Phase 4.

## 6. Expected Output Schema (once unblocked)

`pm_sampling_trace.csv`:

```text
sample_index,start_ns,end_ns,duration_ns,<metric 1>,<metric 2>,...
```

One row per populated sample; values are doubles from
`cuptiProfilerHostEvaluateToGpuValues`. `pm_sampling_summary.json` adds sample counts,
overflow flag, decode stop reason, trigger used, interval, and metric list.

## 7. Unblock Status (2026-12-07)

1. **Privileged one-off run — EXECUTED.** The user authorized rooted execution; the
   collectors ran in a privileged Docker container. The host remained unchanged and
   `RmProfilingAdminOnly` is still `1`. This route is sufficient for Phase 0 and for
   counter-based experiments when privileged execution is acceptable operationally.
2. **Change `RmProfilingAdminOnly` to 0 — NOT ATTEMPTED.** No driver module parameter,
   driver, CUDA, Nsight, clock, or power-limit change has been made.
3. **PM-blocked Phase 0 — NO LONGER APPLICABLE.** PM Sampling produces samples and fuses
   with Activity under the privileged route.

## 8. Reproduce

Non-root (expected to stop at counter availability with exit 3):

```bash
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"
./build/src/phase0/pm_sampling_collector/pm_sampling_collector \
  --out data/phase0/processed/pm_sampling_m4
echo $?   # 3 = blocked by CUPTI_ERROR_INSUFFICIENT_PRIVILEGES
```

Privileged (authorized route; run from the repository root):

```bash
docker run --rm --privileged --gpus all -v /:/host:ro -v "$PWD:/work" -w /work \
  --entrypoint /host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 \
  nvcr.io/nvidia/k8s/dcgm-exporter:latest \
  --library-path /host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib \
  /work/build/src/phase0/pm_sampling_collector/pm_sampling_collector \
  --out /work/data/phase0/processed/privileged_m7/pm_probe \
  --reps 3 --gap-us 5000 --interval-ns 100000 --max-samples 10000
```
