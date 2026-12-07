# P1-M0.2 — Multi-stream Activity Validation

- Date: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Host: NVIDIA DGX Spark, NVIDIA GB10, compute capability 12.1 (48 SMs)
- Driver 580.178.04, CUDA 13.0 V13.0.88, CUPTI 2025.3.1
- Run root: `data/phase1/multistream/20261207T075858Z/`
- Instrumentation: CUPTI Activity (`CONCURRENT_KERNEL`, `MEMCPY`, `MEMSET`)
- Verdict: **PASS**

## 1. Purpose

Validate that the Phase 1 Activity integration produces a correct multi-stream
timeline before it is used by the benchmark harness. The validation must prove
kernel name, timestamps, duration, stream ID, correlation ID, grid/block,
dropped-record accounting, and actual GPU overlap, and must separate host
launch delay from GPU idle time.

This is a timeline-correctness experiment, not a resource-profiling or
overhead measurement.

## 2. Implementation

New Phase 1 code (Phase 0 collectors untouched):

- `src/phase1/infrastructure/instrumentation/activity_recorder.{h,cu}` —
  reusable Activity wrapper. Same CUPTI call order as the verified Phase 0
  collector: register callbacks, enable the three record kinds, forced flush,
  disable, CSV close. Adds `run_id` and `phase_id` to the Phase 0 CSV schema
  and tracks dropped records, buffer completions, stream IDs, and busy time.
- `src/phase1/multistream/multistream_validation.cu` — four-scenario driver.
- `tests/phase1/validate_multistream.py` — trace validator.
- `scripts/phase1/run_multistream_validation.sh` — scenario runner.

The workload kernels are single-block `clock64()` spin loops with
`extern "C"` linkage so CUPTI reports stable names. Each scenario runs a
context warm-up **before** the Activity recorder is enabled, then records the
measured launches. One block per kernel makes cross-stream overlap physically
possible on the 48-SM GB10 without resource saturation.

## 3. Scenarios

| ID | Scenario | Launches | Purpose |
|---|---|---|---|
| A | Two independent streams | 2 spin kernels, 8 M cycles each | Observe the naturally occurring overlap and host launch delay |
| B | Real overlap | 2 spin kernels, 40 M cycles each | Require ≥ 50% overlap of the shorter kernel |
| C | CUDA event dependency | kernel on stream 1 → event → stream 2 waits → kernel | Require ordering and zero overlap |
| D | Multiple kernels per stream | stages 1→2→3 on each of 2 streams | Require per-stream order and non-overlap |

All runs: phase_id 0, grid `(1,1,1)`, block `(64,1,1)`, zero dropped records.

## 4. Results

### 4.1 Timeline summary

| Scenario | Kernels | Streams | Dropped | Wall (ms) | GPU span (ms) | Busy union (ms) | GPU idle | Overlap / gap |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| A | 2 | 2 | 0 | 5.566 | 5.455 | 5.455 | 0 ns | overlap 0.911 ms (28.6% of shorter) |
| B | 2 | 2 | 0 | 18.297 | 18.184 | 18.184 | 0 ns | overlap 13.634 ms (85.7% of shorter) |
| C | 2 | 2 | 0 | 12.039 | 11.936 | 11.933 | 2.88 µs | gap 2.88 µs, no overlap |
| D | 6 | 2 | 0 | 8.705 | 8.598 | 8.583 | 14.66 µs | per-stream order held |

### 4.2 Check results

All checks in `data/phase1/multistream/20261207T075858Z/validation_summary.json`
passed: kernel count, kernel names, zero dropped records, unique correlation
IDs, `end_ns >= start_ns`, `duration_ns == end_ns - start_ns`, grid/block
match, phase attribution, and reported stream IDs.

Scenario-specific checks:

- **A** — two distinct streams and two valid records; overlap observed.
  Overlap is reported, not required, because independent streams may be
  host-limited.
- **B** — overlap 13.634 ms ≥ 50% of the 15.91 ms shorter kernel; GPU busy
  fraction of span 1.000. This is real concurrent execution, not replay.
- **C** — the second kernel starts 2.88 µs **after** the first kernel ends;
  overlap is zero and the summed kernel durations equal the GPU span within
  tolerance. The event dependency is visible in the timeline.
- **D** — each stream contains exactly stages 1→2→3 in start order, and each
  subsequent kernel starts after the previous one ends. Cross-stream kernels
  overlap, as expected.

### 4.3 Host launch delay versus GPU idle

The host-side launch cost is measured around each `cudaLaunchKernel` call;
GPU-side busy/idle is measured only from CUPTI timestamps, in the GPU clock
domain. The two clocks are never subtracted from each other.

| Scenario | First launch after Activity enable | Subsequent launches | Collector flush | CSV close |
|---|---:|---:|---:|---:|
| A | 1626.6 µs | 7.8 µs | 0.612 ms | 0.046 ms |
| B | 1794.8 µs | 11.1 µs | 0.943 ms | 0.056 ms |
| C | 1612.2 µs | 6.2 µs | 0.677 ms | 0.046 ms |
| D | 1513.5 µs | 2.7–14.9 µs | 0.840 ms | 0.049 ms |

Key observations:

1. The first measured launch pays a **1.5–1.8 ms host-side cost** after the
   Activity recorder is enabled, while later launches cost 3–15 µs. This is a
   host/launch-path effect, not GPU execution.
2. GPU idle is zero in A and B and only 2.88 µs in C and 14.66 µs in D. A's
   reduced overlap (28.6%) is caused by the first-launch delay shifting the
   second kernel, not by GPU serialization.
3. `cuptiActivityFlushAll(FORCED)` costs 0.61–0.94 ms and CSV close costs
   ~0.05 ms. These must be reported separately from kernel and workload wall
   time in the M0.5 overhead matrix.
4. A post-enable warm-up launch is required in the harness so that the
   one-time activation cost is attributed to a labelled warm-up phase, not to
   the measured enqueue loop.

## 5. Data and Reproducibility

- Build: `cmake -S . -B build && cmake --build build --target multistream_validation`
- Run: `scripts/phase1/run_multistream_validation.sh`
- Raw outputs: `activity_trace.csv` and `summary.json` per scenario, plus
  `validation_summary.{json,md}`, all under the run root.
- Log: `reports/phase1/logs/multistream_validation.log`.
- Activity collection runs as user `zyx`; no privileged access was required.
- The Phase 0 activity, PM, and dual collectors still build unchanged
  (`cmake --build build` succeeded for all targets).

## 6. Limitations

- One run per scenario; this is correctness evidence, not a distribution.
- Single-block spin kernels isolate timeline semantics; they do not model
  realistic occupancy or memory behavior.
- Activity timestamps are GPU-domain; host and GPU clock domains are compared
  only as durations, never by cross-domain subtraction.
- PM Sampling was not active in this validation; combined Activity+PM
  boundary behavior is M0.4.
- No claim is made about per-kernel hardware counters; PM remains device-level.

## 7. Verdict

**PASS.** The Phase 1 Activity recorder produces valid multi-stream timelines:
correct kernel metadata, two stream IDs, unique correlation IDs, zero dropped
records, genuine overlap in scenario B, strict event ordering in scenario C,
and per-stream sequential execution in scenario D. Host launch delay and GPU
idle are separately quantified.
