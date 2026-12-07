# Task 7 — Profiler Overhead Evaluation

Date: 2026-12-07
Milestone: M7 (completes Task 7 under authorized privileged execution)
Verdict: **PASS** — all four configurations measured with 10 runs each.

## 1. Experiment design

Controlled workload: 5 repetitions of compute → memory → 5 ms host gap, single
stream, 128 MiB buffers, 10 runs per configuration. Configurations are
interleaved within each iteration (none → Activity → PM → Activity+PM) to reduce
time-correlated host drift. CUDA context initialization is excluded from the
measured wall clock.

Because `RmProfilingAdminOnly: 1` denies non-root counter access, the PM and dual
configurations run as root inside `docker run --rm --privileged --gpus all` with
the host root mounted read-only. The no-profiling and Activity configurations use
the same container and loader path, so execution conditions are comparable. No
host driver, CUDA, Nsight, clock, or power-limit setting was changed.

| Configuration | Binary | Runs | Result |
|---|---|---|---|
| No profiling | `workload_runner` | 10 | valid |
| Activity only | `activity_collector` | 10 | validator PASS each run |
| PM Sampling only | `pm_sampling_collector` | 10 | valid, 704–737 samples/run |
| Activity + PM | `dual_collector` | 10 | valid, 715–736 samples/run, 0 dropped |

Artifacts:

- `data/phase0/processed/overhead_m7/{none,activity,pm,both}/run_1..10/`
- `data/phase0/processed/overhead_m7/overhead_summary.json` (schema v2)
- `scripts/phase0/run_privileged_overhead_experiment.sh`
- `scripts/phase0/analyze_overhead.py`
- `reports/phase0/logs/m7_overhead_{none,activity,pm,both}.log`

Host phase durations are `CLOCK_REALTIME` brackets around launch + synchronization;
wall time is steady-clock from just before the workload to after the final PM stop
and Activity flush. Baseline wall covers the workload only, so the profiling wall
deltas are **upper bounds** on steady-state collection cost.

## 2. Results

Phase means over 10 runs; medians are in parentheses. One workload repetition is
about 12.6 ms, so each run is about 63 ms plus fixed setup/teardown.

| Metric | None | Activity | PM only | Activity+PM |
|---|---|---|---|---|
| Compute phase (ms) | 6.884 (6.889) | 6.892 (6.891) | 6.892 (6.888) | 6.905 (6.906) |
| Memory phase (ms) | 0.518 (0.519) | 0.523 (0.520) | 0.520 (0.518) | 0.526 (0.523) |
| Gap phase (ms) | 5.217 (5.190) | 5.203 (5.181) | 5.223 (5.208) | 5.234 (5.236) |
| Wall (ms) | 71.205 (70.359) | 72.238 (72.135) | 73.317 (73.095) | 83.695 (83.481) |
| PM samples/run | — | — | 704–737 (median 716) | 715–736 (median 724) |

Deltas versus no profiling (mean-based):

| Metric | Activity | PM only | Activity+PM |
|---|---|---|---|
| Compute phase | +0.12% | +0.12% | +0.31% |
| Memory phase | +0.95% | +0.26% | +1.48% |
| Gap phase | −0.26% | +0.12% | +0.34% |
| **Wall** | **+1.03 ms (+1.45%)** | **+2.11 ms (+2.97%)** | **+12.49 ms (+17.54%)** |

Activity-only GPU kernel durations (from the trace, 10 runs): compute
6.826 ± 0.006 ms median, memory 0.513 ms median. Host compute (6.892 ms) exceeds
GPU compute by ~66 µs, the launch + synchronization + record-return path; this is
not kernel execution time.

## 3. Interpretation

**VERIFIED:** enabling Activity, PM Sampling, or both changes the measured host
compute/memory/gap phases by at most 1.5% in this workload; the phase
distributions overlap. Under this workload class, the profilers do not materially
stretch the timed phases.

**VERIFIED:** end-to-end wall time increases by +1.45% (Activity), +2.97% (PM),
and +17.54% (both). The wall windows include PM stop, PM CSV materialization, and
the forced Activity flush, so these are upper bounds on steady-state cost, not
per-record rates.

**VERIFIED:** the both-configuration cost is **non-additive**: +12.49 ms versus
+1.03 ms and +2.11 ms individually. The extra is teardown-path work (PM stop with
Activity buffers still enabling record delivery, PM CSV write, forced Activity
flush), not observed in the timed phases. It is a fixed per-process cost on this
run length and should be amortized over longer production runs.

**LIMITATION:** a 17.54% wall delta on a 71 ms workload is not a general overhead
rate. The workload is dominated by a 5 ms sleep per repetition; compute-dense
workloads, more streams, and larger traces may change both fixed and per-record
costs. Re-measure on the Phase 1 operator microbenchmarks before quoting a general
figure.

**RECOMMENDATION:** for Phase 1, use Activity for timeline/bubble detection
(lowest measured wall cost). Use PM Sampling where resource signatures are
required and budget the fixed teardown cost; for long continuous runs the relative
cost falls. Treat the 17.54% both-configuration figure as a worst-case short-run
number.

## 4. Threats to validity

- Single GB10 host, one cooling/power state; 10 runs per configuration.
- Distributions are reported, not significance-tested; interleaving reduces but
  does not eliminate time-correlated drift.
- Host phase means include launch and synchronization, so sub-percent deltas are at
  the edge of timing noise.
- Wall windows differ by configuration (baseline excludes all profiler teardown);
  this is why deltas are labeled upper bounds.
- The privileged container route is required for PM; container startup is outside
  the measured wall window.
- No claim is made that a counter difference is a bubble root cause.

## 5. Reproduce

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j8
scripts/phase0/run_privileged_overhead_experiment.sh 10
python3 scripts/phase0/analyze_overhead.py \
  --root data/phase0/processed/overhead_m7
```

Expected: 10 runs per configuration; every Activity/dual run passes the Activity
validator; every PM/dual run reports `status: OK`, positive populated samples, and
zero overflow; `overhead_summary.json` contains `vs_none` deltas for all three
profiled configurations.
