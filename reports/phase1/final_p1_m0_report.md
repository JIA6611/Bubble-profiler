# BubbleScope Phase 1 P1-M0 - Final Report

Status: **PASS**
Date: 2026-12-07
Branch: `phase1/operator-microbench`
Scope: P1-M0 microbenchmark infrastructure only. No formal Attention, MLP, or
GEMM resource profiling was started, and Phase 2 was not entered.

## 1. Deliverables

| Milestone | Commit | Result |
|---|---|---|
| M0.1 Planning and infrastructure design | `73fa7f1`, `86602d2` | PASS |
| M0.2 Multi-stream Activity validation | `6ee9215` | PASS |
| M0.3 Benchmark harness implementation | `7668114` | PASS |
| M0.4 Activity and PM Sampling integration | `41e97b6` | PASS |
| M0.5 Experimental validation and final report | this commit | PASS |

The runner is configuration-driven and supports `none`, `activity`, `pm`, and
`both` modes for serial and concurrent multi-stream execution. It reuses the
verified Phase 0 Activity and PM call sequences through wrappers; no Phase 0
collector source was modified.

## 2. Infrastructure

### 2.1 Workloads and execution

- `compute`: FP32 FMA loop, 256 blocks x 256 threads, 4096 iterations.
- `memory`: grid-stride read-modify-write, 512 x 256, 16 MiB.
- `tiny`: 8 blocks x 32 threads, 64 iterations (low-grid, launch-bound).
- Interface: allocate, initialize, warm-up, enqueue, cleanup.
- Serial and concurrent execution; M0.2 validated two independent streams,
  real overlap (13.634 ms, 85.7% of the shorter kernel), event-ordered
  non-overlap (2.88 us gap), and per-stream stage ordering.

### 2.2 Instrumentation lifecycle

```text
setup -> allocation -> initialization -> workload warm-up
  -> Activity enable + labelled post-enable warm-up
  -> PM calibration sampler (PM-active sustained batches)
  -> PM verification sampler (fresh; one timed batch)
  -> PM measurement sampler (fresh)
  -> forced Activity flush
  -> PM start -> measurement marker -> enqueue loop -> one device sync
  -> measurement end -> PM stop/decode/evaluate/CSV -> Activity flush/CSV
  -> summary/metadata -> cleanup
```

- Allocation, initialization, warm-up, and all sampler setup are outside the
  measurement phase.
- PM start/stop are outside the measurement markers and timed separately.
- CUPTI forbids restarting a used PM sampler; calibration, verification, and
  measurement use separate sampler initializations (F1-0010).
- No allocation, synchronization, printing, or file I/O occurs in the measured
  enqueue loop; one final device synchronization is allowed.

### 2.3 Output contract

Each run writes `run_metadata.json`, `workload_phases.csv`,
`activity_trace.csv`, `pm_sampling_trace.csv`, `run_summary.json`, and `logs/`.
`aligned_trace.csv` is derived by analysis. Raw files are retained unchanged.

The PM trace is long-format, one row per (sample, metric), with the exact
12-column header in `docs/phase1/benchmark_schema.md`. It carries
`valid_status` in {`valid`, `boundary`, `outside`, `startup_anomaly`} computed
against the measurement phase. It never carries a kernel, stream, or
correlation identifier. `attribution_scope` is always `device_level`.

## 3. Validation Results

### 3.1 Harness and configuration

The M0.3 harness suite passes 6/6 (serial/concurrent, compute/memory/tiny,
explicit and automatic repetitions). Configuration rejection tests pass for all
negative cases, including missing PM metrics file, bad trigger, nonexistent
metrics file, two streams in serial mode, and zero threads; the minimal valid
config exits 0 and the non-empty output directory is rejected.

### 3.2 PM Sampling

`tests/phase1/validate_pm_sampling.py` passes 5/5 in
`data/phase1/pm_validation/20261207T081632Z`:

- non-root `pm` and `both`: `BLOCKED`, exit 3, error code 35, header-only PM
  CSV, no fabricated samples; `both` retained 691 Activity records;
- privileged Docker `pm`, `both`, and tiny `both`: `OK`, one config pass,
  trigger `time`, zero overflow, 123-131 samples, 115-123 valid, 10.6-12.4 ms
  measurement windows;
- metric-list SHA256 matches the canonical 10-name list; core five present;
  no `dram__*`; no per-kernel attribution columns.

### 3.3 Overhead matrix

Evidence: `data/phase1/matrix/20261207T082349Z/` (168 runs, 166 valid).
Detailed tables: `reports/phase1/matrix_results.md`.

Three workloads x four modes x 14 interleaved iterations with rotated starting
mode and workload. Fixed repetitions and identical warm-up volume per workload
(5000 compute, 1000 memory, 50000 tiny launches); the warm-up is deliberately
large to stabilize clocks. All 12 cells have at least 10 valid runs.

| Workload | Mode | Phase med (ms) | Phase p95 | Wall med (ms) | Wall/phase |
|---|---|---:|---:|---:|---:|
| compute | none | 11.61 | 12.16 | 357.7 | 31.0 |
| compute | activity | 12.54 | 13.41 | 377.4 | 29.9 |
| compute | pm | 11.00 | 11.78 | 659.4 | 59.7 |
| compute | both | 12.58 | 13.26 | 665.6 | 52.8 |
| memory | none | 12.13 | 12.90 | 294.0 | 24.7 |
| memory | activity | 12.29 | 13.09 | 311.5 | 25.1 |
| memory | pm | 11.81 | 12.43 | 598.2 | 51.4 |
| memory | both | 12.58 | 13.70 | 606.9 | 48.2 |
| tiny | none | 10.96 | 10.98 | 307.1 | 28.1 |
| tiny | activity | 15.97 | 18.74 | 328.7 | 20.7 |
| tiny | pm | 10.56 | 11.65 | 605.7 | 56.9 |
| tiny | both | 14.86 | 16.55 | 618.1 | 42.2 |

Overhead ratios against `none` (medians):

| Workload | Activity phase | PM phase | Both phase | PM wall | Both wall |
|---|---:|---:|---:|---:|---:|
| compute | 1.08 | 0.95 | 1.08 | 1.84 | 1.86 |
| memory | 1.01 | 0.97 | 1.04 | 2.03 | 2.06 |
| tiny | 1.46 | 0.96 | 1.36 | 1.97 | 2.01 |

Collector costs (median, outside the measurement phase):

- PM start 1.34-1.37 ms, stop 2.43-2.50 ms, decode/evaluate 2.62-2.88 ms,
  CSV write 0.85-1.14 ms, teardown 12.4-13.1 ms.
- Activity flush 0.34-5.25 ms (5.25 ms for 5000 tiny kernels), CSV 0.02-0.03 ms.
- Collection phase 18.9-24.2 ms for PM modes, near zero for `none`.

Interpretation: at fixed workload volume, PM Sampling does not materially
lengthen the measured enqueue phase; its cost is the roughly 19-24 ms collector
lifecycle and a near-doubling of process wall. Activity adds little for compute
and memory but 1.46x phase time for the launch-bound tiny workload. The
wall/phase ratio is dominated by the deliberate warm-up and is not GPU idle.

### 3.4 Alignment

`aligned_trace.csv` is derived for `both` runs only. Row counts equal valid PM
samples in every case:

| Workload | Valid samples | inside_kernel | boundary | between_kernels |
|---|---:|---:|---:|---:|
| compute | 1618 | 28 | 1431 | 159 |
| memory | 1748 | 67 | 1523 | 158 |
| tiny | 2062 | 0 | 1874 | 188 |

Most 100 us PM windows span multiple kernels, so most alignments are
`boundary`; no sample is attributed to one kernel. `pm`-only runs have no
Activity records and no aligned trace is fabricated.

### 3.5 PM metric observations

Valid-sample medians are device-level and are not used to rank operators:
`gpu__time_duration.sum` is 100,000 ns (the sampling window);
`sm__cycles_elapsed.avg` is about 253k cycles (consistent with 100 us at
2.5 GHz); compute and memory keep `lts` hit rates near 99%, while tiny shows
66-73%. The excluded `gpc__cgas_active_realtime.avg` stays zero.
`l1tex__t_sector_hit_rate.pct` stays zero for compute/tiny but reads about 49%
for memory; it remains excluded from interpretation (F1-0017).

## 4. Findings Summary

- F1-0007/F1-0008: Activity first-launch and flush costs must be outside the
  measurement phase; buffers are decoded at delivery, so a forced flush labels
  phases correctly.
- F1-0010: PM sampler objects cannot be restarted; use three fresh samplers.
- F1-0011: calibration must run with PM active and at the target duration.
- F1-0012: PM sample 0 has a multi-day window; retain raw, label
  `startup_anomaly`, exclude from statistics.
- F1-0013: insufficient privileges produce `BLOCKED`, exit 3, no samples.
- F1-0014: fixed-repetition matrix needs sustained identical warm-up.
- F1-0015: PM cost is lifecycle-dominated, not a uniform loop slowdown.
- F1-0016: alignment is device-level and mostly boundary-spanning.
- F1-0017: l1tex hit rate is workload-dependent, not globally zero.

Full log: `reports/phase1/findings.md`.

## 5. Limitations

- PM Sampling is device-level. No sample is attributed to a single kernel,
  stream, or operator.
- GB10 has no `dram__*` metrics; L1TEX/LTS are cache traffic, not DRAM
  bandwidth.
- `l1tex__t_sector_hit_rate.pct` and `gpc__cgas_active_realtime.avg` remain
  excluded from interpretation. The l1tex metric is not globally zero.
- The tensor metric is exploratory and retained raw only.
- Nsight Compute counter collection remains unusable in this environment.
- Host `sudo -n` is unavailable; counters use the authorized privileged Docker
  route. `RmProfilingAdminOnly` was not changed.
- PM sample 0 is a platform startup anomaly and is excluded by status.
- The GB10 is shared. A co-tenant vLLM process was resident during the session;
  it was idle before and after the final matrix, but per-run tenant utilization
  was not sampled. An earlier matrix attempt ran during tenant activity, showed
  roughly 2x slower early iterations, and was discarded (retained outside the
  repository). Residual interference cannot be fully excluded; medians and p95
  are reported instead of best runs.
- The matrix uses fixed repetitions; absolute phase times are workload- and
  clock-state-dependent and are not a GPU specification.

## 6. Acceptance

| Requirement | Result |
|---|---|
| Reuse Phase 0 Activity/PM code without modifying collectors | PASS |
| JSON configuration-driven runner with workload interface | PASS |
| Serial and concurrent multi-stream; scenarios A-D | PASS |
| Warm-up/allocation before PM; 10-20 ms measurement; no I/O in loop | PASS |
| Phase markers, boundary/anomaly labeling, no cross-phase attribution | PASS |
| Modes none/activity/pm/both; 10-metric set; core five preserved | PASS |
| No `dram__*`; excluded metrics not interpreted | PASS |
| Unified outputs plus derived aligned trace | PASS |
| Four configs x three workloads x >=10 valid runs, interleaved/rotated | PASS (166/168 valid, 12/12 cells) |
| Median/p95/stdev/ratios for phase, wall, teardown, serialization | PASS |
| Raw data preserved, validators reproducible, evidence checksummed | PASS |
| No formal operator profiling or Phase 2 started | PASS |

Verdict: **PASS** for P1-M0.

## 7. Reproduction

```bash
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"
python3 tests/phase1/test_config_validation.py \
  build/src/phase1/runner/benchmark_runner
scripts/phase1/run_harness_tests.sh
scripts/phase1/run_pm_tests.sh
ITERATIONS=14 scripts/phase1/run_matrix.sh
python3 scripts/phase1/analyze_matrix.py \
  --root data/phase1/matrix/20261207T082349Z
```

The privileged steps use the Phase 0 Docker route documented in
`docs/phase1/execution_protocol.md`. No driver, CUDA, Nsight, profiling-admin,
clock, or power setting was changed.

## 8. Next Step

P1-M0 is complete and awaits user acceptance. Formal Attention/MLP/GEMM
resource profiling and Phase 2 must not start until that acceptance.
