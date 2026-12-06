# CUPTI Activity Validation on GB10

Phase 0, milestone M3. Date: 2026-12-06. Host: spark-76b8.

Artifacts:

- `src/phase0/workload/controlled_workload.{h,cu}` — controlled workload.
- `src/phase0/activity_collector/activity_collector.cu` — collector.
- `data/phase0/processed/activity_m3/activity_trace.csv` — kernel timeline.
- `data/phase0/processed/activity_m3/activity_summary.json` — run summary.
- `data/phase0/processed/activity_m3/host_phases.csv` — host-side phase marks.
- `tests/phase0/validate_activity_trace.py` — trace validator.
- `scripts/phase0/run_activity_experiment.sh` — reproduction script.
- Logs: `reports/phase0/logs/m3_activity_run.log`, `m3_validation.log`.

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. Result

**Activity collection PASSES on GB10 without elevated privileges.**

| Check | Result | Status |
|---|---|---|
| Collector builds for `sm_121` | Yes | VERIFIED |
| CUPTI Activity requires profiling privileges | **No** — no privilege error | VERIFIED |
| Kernel records collected | 10 (5 compute + 5 memory) | VERIFIED |
| Memset records | 1 (buffer initialization) | VERIFIED |
| Dropped records | 0 | VERIFIED |
| Kernel `start < end`, duration > 0 | All records | VERIFIED |
| Expected phase order per repetition | 5/5 compute→memory→gap | VERIFIED |
| Trace validator | PASS | VERIFIED |
| Deterministic reproduction script | PASS (also at reps=3, gap=2 ms) | VERIFIED |

This contrasts with PM Sampling, which is blocked by counter privileges (M2). Activity
tracing is a separate, non-counter mechanism and is usable now.

## 2. API Sequence (verified against installed headers)

```text
cudaFree(nullptr)                          // create CUDA context
cuptiActivityRegisterCallbacks(request, completed)
cuptiActivityEnable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL)
cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMCPY)
cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMSET)
  ... workload ...
cudaStreamSynchronize(0)
cuptiActivityFlushAll(CUPTI_ACTIVITY_FLAG_FLUSH_FORCED)
cuptiActivityDisable(<each kind>)
```

Record parsing uses `cuptiActivityGetNextRecord` in the buffer-completed callback and casts to
`CUpti_ActivityKernel10`, `CUpti_ActivityMemcpy6`, and `CUpti_ActivityMemset4`, as documented
in the installed CUDA 13.0 header.

Notes:

- `CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL` is used instead of the legacy
  `CUPTI_ACTIVITY_KIND_KERNEL`; the header states it does not break kernel concurrency.
- Buffer size is 8 MiB; this run produced one buffer for 11 records.
- Dropped-record count is queried per buffer with `cuptiActivityGetNumDroppedRecords`.
- The collector checks every CUDA/CUPTI return code and aborts on failure.

## 3. Controlled Workload

One stream, per repetition:

1. Compute kernel: 256 blocks × 256 threads × 200,000 iterations, four independent FMA chains.
2. Memory kernel: 1,024 blocks × 256 threads, grid-stride reads over 128 MiB of `float4`.
3. Host gap: 5,000 µs sleep with no GPU work queued, after a stream synchronize.

The workload performs a 128 MiB `cudaMemsetAsync` before the first repetition; this is the
single memset record and is excluded from phase validation.

## 4. Measured Timeline (reps = 5)

GPU durations from `activity_trace.csv`:

| Rep | Compute (ms) | Memory (ms) | GPU gap to next compute (ms) |
|---|---|---|---|
| 0 | 6.749 | 0.499 | 5.633 |
| 1 | 6.786 | 0.551 | 5.548 |
| 2 | 6.801 | 0.513 | 5.827 |
| 3 | 6.802 | 0.508 | 5.590 |
| 4 | 6.802 | 0.510 | (trace ends) |
| mean | 6.788 | 0.516 | 5.650 |

Memset duration: 0.655 ms. Kernel busy-time sum: 36.52 ms. Trace span: 61.23 ms.
GPU-active fraction over the span: 59.6%. These are descriptive statistics of one run, not
an overhead or bubble measurement.

Host-side phase means from `host_phases.csv`:

| Phase | Host mean (ms) | GPU mean (ms) | Difference |
|---|---|---|---|
| compute | 6.880 | 6.788 | ~0.092 ms (sync + launch + record latency) |
| memory | 0.524 | 0.516 | ~0.008 ms |
| gap | 5.552 | ~5.65 (GPU idle, incl. host overhead) | — |

The host phase clock is `CLOCK_MONOTONIC` (steady_clock), while the CUPTI timestamps are a
different domain (Section 5). The host/GPU comparison above is within-phase and does not
assume a shared epoch.

## 5. Timestamp Domain Observation (important for M5)

- **VERIFIED:** `activity_trace.csv` start values are in nanoseconds and are numerically
  consistent with **Unix epoch nanoseconds**. Example: first activity timestamp
  `1796556461914165562` ns = `2026-12-06T11:27:41.914Z`; the trace file was written at
  `11:27:41.98Z` (68 ms later). The run itself was at 19:27:41 local (UTC+8).
- **VERIFIED:** CUPTI timestamps are therefore not a free-running counter with an arbitrary
  epoch on this host; they are at least second-aligned with CLOCK_REALTIME.
- **ASSUMPTION:** the exact nanosecond offset between CUPTI timestamps and
  `CLOCK_REALTIME` may be nonzero. M5 must measure it with a controlled comparison
  (`cuptiGetTimestamp` + `clock_gettime(CLOCK_REALTIME)` in the same process) rather than
  assuming identity.
- **LIMITATION:** the workload's host phase CSV uses `CLOCK_MONOTONIC`; M5 must switch to
  `CLOCK_REALTIME` (or record both) for cross-domain alignment. This is a planned M5 change,
  not a data correction.

## 6. Trace Schema

`activity_trace.csv` columns:

```text
record_type,name,start_ns,end_ns,duration_ns,device_id,context_id,stream_id,
correlation_id,grid_x,grid_y,grid_z,block_x,block_y,block_z,
registers_per_thread,static_shared_mem_bytes,dynamic_shared_mem_bytes,
bytes,copy_kind,memory_kind
```

- `record_type` is `kernel`, `memcpy`, or `memset`.
- `start_ns`/`end_ns` are CUPTI activity nanoseconds (see Section 5).
- Kernel names are the CUPTI-reported mangled names; the phase is identifiable by the
  `phase0_compute_kernel` / `phase0_memory_kernel` substrings.
- Fields that do not apply are zero or empty; consumers must branch on `record_type`.

## 7. Validation Logic

`tests/phase0/validate_activity_trace.py` fails if any of the following holds:

- summary schema/device/CUPTI version mismatch, or dropped records > 0;
- CSV row count differs from the summary;
- compute or memory kernel count differs from `--reps`, or kernel order is not
  compute→memory per repetition;
- any record has zero timestamps, `end <= start`, or an inconsistent duration;
- the GPU gap after a repetition is below half the requested host gap;
- host gap rows are missing or shorter than 80% of the requested sleep;
- timestamps are not plausible Unix-epoch nanoseconds.

Result: **PASS** (`reports/phase0/logs/m3_validation.log`).

## 8. Limitations

- **LIMITATION:** the workload is single-stream and has no concurrent kernels, so this run
  does not exercise `CONCURRENT_KERNEL` overlap. Overlap is required in M5 and in later
  bubble work.
- **LIMITATION:** kernel names are mangled; Phase 3 semantic mapping will need
  demangling/operator mapping.
- **LIMITATION:** one run is not an overhead measurement. M7 will measure overhead over
  ≥10 repetitions per configuration against a no-instrumentation baseline.
- **ASSUMPTION:** activity records are complete for this simple workload; the zero dropped
  count supports this but does not prove it for long or high-rate workloads.
- **LIMITATION:** host phase brackets include synchronization and launch latency; they are
  context, not GPU execution time.

## 9. Next Steps

1. M4 PM Sampling collector: code can be implemented, but runtime collection is blocked by
   `RmProfilingAdminOnly: 1` (see `gb10_metric_capability.md`). Requires a user decision.
2. M5: add a two-stream configuration, measure the CUPTI↔CLOCK_REALTIME offset, and run
   Activity + PM Sampling in one process if privileges are granted.
3. M7: overhead evaluation with and without Activity enabled, ≥10 repetitions.

## 10. Reproduce

```bash
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"
./scripts/phase0/run_activity_experiment.sh data/phase0/processed/activity_m3 5 5000
```
