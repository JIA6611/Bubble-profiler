# P1-M0.3 — Benchmark Harness Implementation and Validation

- Date: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Run root: `data/phase1/harness_runs/20261207T080434Z/`
- Scope: config-driven runner, workload lifecycle, synthetic workloads, phase
  markers, Activity integration for `none` and `activity` modes.
- Verdict: **PASS** for the M0.3 harness; `pm`/`both` modes are delivered in
  M0.4 and are rejected with exit code 5 until then.

## 1. Implementation

New components (Phase 0 sources untouched):

| Component | Path | Purpose |
|---|---|---|
| Strict JSON parser | `src/phase1/infrastructure/config/json_parser.h` | Objects/arrays/strings/numbers/bools/null, duplicate-key rejection, depth limit |
| Workload interface | `src/phase1/workload/workload.h` | `allocate` / `initialize` / `warmup` / `enqueue` / `cleanup` |
| Synthetic workloads | `src/phase1/workload/synthetic_workloads.cu` | compute FMA chain, memory grid-stride streaming, tiny low-grid |
| Benchmark runner | `src/phase1/runner/benchmark_runner.cu` | config validation, lifecycle, calibration, measurement, outputs |
| Reference configs | `configs/phase1/*.json` | serial/concurrent, none/activity, compute/memory/tiny, auto-calibration |
| Output validator | `tests/phase1/validate_harness.py` | metadata, phases, Activity attribution, counts, streams, grid/block |
| Config tests | `tests/phase1/test_config_validation.py` | invalid configs must exit 5 before GPU work |
| Driver | `scripts/phase1/run_harness_tests.sh` | runs all reference configs and validators |

Lifecycle implemented as designed:

`setup → allocation → initialization → warmup (pre-warmup, Activity enable,
post-enable warm-up, calibration) → measurement (enqueue loop, one final
synchronize) → collection (forced Activity flush, disable, CSV close) →
cleanup`.

The measured loop contains only `workload->enqueue(stream)`. No allocation,
synchronization, logging, or I/O occurs inside it. Serial mode uses stream 0;
concurrent mode assigns repetitions round-robin across streams and synchronizes
once at the end.

### 1.1 Phase attribution

CUPTI decodes Activity buffers when they are delivered, not when the kernel
runs. Writing `phase_id` at buffer-completion time therefore attributes every
row to the phase that is current at the final flush. The runner forces a flush
at the warm-up/measurement boundary:

1. enable Activity with the warm-up `phase_id`;
2. run 3 labelled warm-up launches per stream;
3. run calibration (with instrumentation active);
4. force a flush, so warm-up rows are written with the warm-up id;
5. switch to the measurement id and run the measured loop;
6. final forced flush writes measurement rows with the measurement id.

Validated result: warm-up rows carry phase 3, measurement rows phase 4, and no
row carries any other phase. See finding F1-0008.

### 1.2 Calibration

`repetitions == 0` selects automatic calibration. Ten probe launches (or two
per stream) are enqueued, synchronized once, and the per-launch wall time is
derived from the aggregate. The formula is
`reps = round(phase_target_ms × probe_count / elapsed)`, clamped to
`[10, 1,000,000]`. Calibration runs **after** Activity is enabled so the
repetition count includes instrumentation cost; a single probe and a
pre-enable calibration both systematically underestimated the phase duration.
See finding F1-0009.

## 2. Validation Runs

| Run | Mode | Streams | Repetitions | Measurement (ms) | Activity rows | Dropped | Result |
|---|---|---|---:|---:|---:|---:|---|
| compute_serial_none_001 | none | 1 | 200 | 12.790 | 0 | 0 | PASS |
| compute_serial_activity_001 | activity | 1 | 200 | 15.829 | 203 (3 warm-up) | 0 | PASS |
| compute_concurrent_activity_001 | activity | 2 | 400 | 16.149 | 406 (6 warm-up) | 0 | PASS |
| memory_concurrent_activity_001 | activity | 2 | 100 | 74.041 | 106 (6 warm-up) | 0 | PASS |
| tiny_serial_activity_001 | activity | 1 | 2000 | 6.383 | 2003 (3 warm-up) | 0 | PASS |
| compute_auto_calibration_001 | activity | 1 | 518 (auto, 15 ms target) | 17.697 | 531 (13 warm-up) | 0 | PASS |

All checks in `harness_validation.json` passed:

- required files exist; `run_metadata.v1` and `run_summary.v1` schemas valid;
- phases are exactly `setup, allocation, initialization, warmup, measurement,
  collection, cleanup` with contiguous ids and monotonic timestamps;
- measurement duration is non-zero and repetitions are positive and consistent
  between metadata and summary;
- grid/block in metadata match the summary and every Activity record;
- measurement kernel count equals repetitions; concurrent runs use exactly the
  configured number of stream IDs;
- correlation IDs are unique, dropped records are zero, and the summary record
  count equals the CSV row count;
- `none` mode writes no `activity_trace.csv` and reports Activity disabled.

### 2.1 Configuration tests

All negative cases exit 5 before creating output: malformed JSON, wrong schema,
unknown workload type, serial mode with two streams, zero threads, and
`pm_sampling=true` (not available until M0.4). A minimal valid config exits 0
and writes the three required outputs. A non-empty output directory is rejected
without `--force`, and the existing file is preserved.

## 3. Observations

1. `compute` serial Activity measurement is 15.8 ms versus 12.8 ms in `none`
   mode at the same 200 repetitions: Activity raises per-launch host cost, as
   expected in Phase 0. The M0.5 matrix will quantify this with repeated,
   randomized runs.
2. Activity adds a one-time activation cost and about 0.9–2.0 ms per forced
   warm-up flush; both are inside the warm-up phase and excluded from the
   measurement phase.
3. The memory workload uses 64 MiB per launch; 100 concurrent repetitions take
   74 ms, so its measurement window is dominated by GPU streaming rather than
   launch overhead. This is the intended contrast to `tiny`.
4. Auto-calibration lands at 17.7 ms for a 15 ms target (+18%). The residual is
   the final device synchronize and run-to-run variance; M0.5 uses fixed
   repetition counts for the overhead matrix and reports distributions.
5. Wall time includes CUDA context startup (~0.4–0.5 s) and collection
   teardown; kernel phase duration and measurement phase duration are reported
   separately.

## 4. Data and Reproduction

- Run: `scripts/phase1/run_harness_tests.sh`.
- Outputs per run: `run_metadata.json`, `workload_phases.csv`,
  `activity_trace.csv` (activity only), `run_summary.json`, `logs/runner.log`.
- Aggregate: `harness_validation.json`, `harness_validation.md`.
- Log: `reports/phase1/logs/harness_validation.log`.
- Raw run total: 648 KiB; no oversized traces.
- All Activity runs execute as user `zyx`; no privileged access.

## 5. Limitations

- Only `none` and `activity` are implemented; `pm` and `both` are rejected
  until M0.4.
- One run per configuration; this validates functionality, not stability.
- Host phase timestamps are `CLOCK_REALTIME`; Activity timestamps are CUPTI
  GPU-domain. Cross-domain alignment is deferred to the M0.5 aligned trace.
- No hardware counters are claimed for per-kernel attribution; PM remains
  device-level.
- The synthetic workloads are microbenchmarks, not operator replications.

## 6. Verdict

**PASS** for P1-M0.3. The runner is configuration-driven, validates inputs
strictly, executes serial and concurrent synthetic workloads with a clean
measured loop, labels warm-up and measurement phases correctly in Activity,
and emits schema-conformant outputs with zero dropped records.
