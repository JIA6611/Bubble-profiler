# Task 7 — Profiler Overhead Evaluation

Date: 2026-12-06
Milestone: M6
Verdict: **PARTIAL PASS** — no-profiling and Activity configurations measured;
PM Sampling and Activity+PM configurations remain BLOCKED.

## 1. Experiment design

Controlled workload: 5 repetitions of compute → memory → 5 ms host gap, single
stream, 128 MiB buffers, run for 10 trials per configuration. Trials were
interleaved (baseline, then Activity, per iteration) to reduce host drift bias.
CUDA context initialization is excluded from both wall clocks.

| Configuration | Binary | Status |
|---|---|---|
| No profiling | `workload_runner` | 10/10 valid |
| Activity only | `activity_collector` | 10/10 valid, validator PASS each run |
| PM Sampling only | `pm_sampling_collector` | **BLOCKED** (counter privileges) |
| Activity + PM | `dual_collector` | **BLOCKED** (PM side cannot start) |

Artifacts: `data/phase0/processed/overhead_m6/` (`none/run_1..10`,
`activity/run_1..10`, `overhead_summary.json`), logs in
`reports/phase0/logs/m6_overhead_*.log`.

## 2. Results

Host phase durations are `CLOCK_REALTIME` brackets around launch + synchronization;
wall time is steady-clock from just before the workload to after the final flush.

| Metric | No profiling (mean ± stdev) | Activity (mean ± stdev) | Delta | Delta % |
|---|---|---|---|---|
| Compute phase | 6.878 ± 0.015 ms | 6.897 ± 0.010 ms | +0.019 ms | +0.27% |
| Memory phase | 0.5206 ± 0.0085 ms | 0.5252 ± 0.0063 ms | +0.0047 ms | +0.88% |
| Gap phase | 5.388 ± 0.058 ms | 5.450 ± 0.075 ms | +0.062 ms | +1.15% |
| **Workload wall** | **72.011 ± 0.473 ms** | **75.214 ± 0.536 ms** | **+3.203 ms** | **+4.45%** |

Activity-only GPU kernel durations (from the trace, 10 runs):

| Kernel | mean ± stdev | p05 | p95 |
|---|---|---|---|
| compute | 6.806 ± 0.008 ms | 6.800 ms | 6.814 ms |
| memory | 0.517 ± 0.006 ms | 0.507 ms | 0.525 ms |

Host-phase compute (6.897 ms) exceeds GPU compute (6.806 ms) by ~91 µs, the
launch + synchronization + record-return path; this is not kernel execution time.

## 3. Interpretation

**VERIFIED:** In this workload, enabling CUPTI Activity changes measured host
compute and memory phases by less than 0.03 ms and 0.005 ms respectively, with
overlapping distributions. The gap phase is host sleep and shows larger variance
(58–75 µs stdev) than the profiler delta.

**VERIFIED:** End-to-end workload wall time increased by 3.20 ms (+4.45%) with
Activity enabled. Because the run contains 10 kernels and 1 memset, and the CSV
holds only 11 records, this is not per-record parsing cost. It is consistent with
one-time Activity enable/flush path overhead per process, but this experiment
does not isolate fixed from per-repetition cost.

**LIMITATION:** a 4.45% wall delta on a 72 ms workload is not a general overhead
rate. The workload is dominated by a 5 ms sleep per repetition; a compute-dense
workload could see a different relative cost. Longer runs, more streams, and
larger buffers may change both fixed and per-record costs.

**RECOMMENDATION:** treat Activity as a low-perturbation timeline source for
bubble detection on this workload class, but re-measure overhead on the Phase 1
operator microbenchmarks before quoting a general figure.

## 4. Missing configurations

**BLOCKED:** PM Sampling only and Activity + PM cannot be measured because
`cuptiPmSamplingGetCounterAvailability(fill)` returns
`CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` (35). No overhead number is estimated,
interpolated, or borrowed from another GPU. Once counter access is granted, the
same script structure can be extended with the PM and dual configurations; the
dual collector's Activity path already runs, but its PM side would need to
succeed for a meaningful both-enabled measurement.

## 5. Threats to validity

- Single GB10 host, one non-root user, one cooling/power state.
- 10 trials per configuration; distributions are reported, not significance-tested.
- Interleaving reduces but does not eliminate time-correlated drift.
- Host phase means include launch and synchronization, so small deltas are at the
  edge of timing noise.
- Wall time includes one Activity flush; the flush cost is not separately
  instrumented.

## 6. Reproduce

```
cmake --build build -j8
scripts/phase0/run_overhead_experiment.sh 10
python3 scripts/phase0/analyze_overhead.py \
  --root data/phase0/processed/overhead_m6
```

Expected: 10 baseline and 10 Activity runs; all Activity runs validator PASS;
`overhead_summary.json` written; PM configurations listed as blocked.
