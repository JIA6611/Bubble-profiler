# Phase 1 Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **P1-M0.5 - Experimental Validation and Final Report**
- Task: 3 workloads x 4 instrumentation modes x >=10 valid runs, interleaved
  with rotated order; overhead statistics; derived aligned traces; final
  PASS/PARTIAL/BLOCKED report.
- M0.4 is committed and pushed at `41e97b6`; M0.5 is committed with this
  checkpoint.

## 2. Last Completed Step

Ran and analyzed the 12-cell overhead matrix
`data/phase1/matrix/20261207T082349Z`: 168 runs, 166 valid, every cell has at
least 10 valid runs. Derived `aligned_trace.csv` for every valid `both` run;
row counts equal valid PM samples. Wrote `matrix_results.md` and
`final_p1_m0_report.md` (verdict PASS).

No formal operator profiling was performed.

## 3. Files Created or Modified This Checkpoint

Created:

- `configs/phase1/matrix/{compute,memory,tiny}_{none,activity,pm,both}.json`
- `scripts/phase1/run_matrix.sh`
- `scripts/phase1/analyze_matrix.py`
- `reports/phase1/matrix_results.md`
- `reports/phase1/final_p1_m0_report.md`
- `reports/phase1/logs/matrix_run.log`
- `data/phase1/matrix/20261207T082349Z/` (168 runs, aligned traces, summary)

Modified:

- `src/phase1/runner/benchmark_runner.cu` - warm-up bound 10000 -> 100000 for
  clock stabilization.
- `docs/phase1/benchmark_schema.md` - warm-up range.
- `docs/phase1/metric_policy.md` - l1tex is workload-dependent, not globally
  zero; exclusion retained.
- `reports/phase1/findings.md` - F1-0014 through F1-0017.
- `reports/phase1/instrumentation_integration.md` - corrected always-zero
  limitation.
- `reports/phase1/agent_status.md`, `review_checkpoint.md`,
  `command_history.log`, `review_manifest.json`.

## 4. Commands Run Since the Previous Checkpoint

- `cmake --build build -j$(nproc)` -> PASS
- `python3 tests/phase1/test_config_validation.py ...` -> PASS
- `python3 tests/phase1/validate_pm_sampling.py --root .../20261207T081632Z`
  -> 5/5 PASS
- Pilot matrices -> exposed clock-state sensitivity; first full matrix
  discarded
- `ITERATIONS=14 scripts/phase1/run_matrix.sh` -> 168/168 exit 0
- `python3 scripts/phase1/analyze_matrix.py --root .../20261207T082349Z`
  -> 12/12 cells valid, aligned row counts match

## 5. Build and Test Status

- Build: PASS (all Phase 0 and Phase 1 targets)
- M0.3 harness regression: 6/6 PASS; configuration tests PASS
- M0.4 PM validation: 5/5 PASS
- M0.5 matrix: 166/168 valid, 12/12 cells >=10 valid
- Aligned row counts: compute 1618, memory 1748, tiny 2062; all match
- Dropped Activity records: zero in every run
- PM: one pass, trigger `time`, zero overflow in every valid run
- Two excluded runs: compute/both 22.77 ms and memory/pm 9.53 ms phase gate

## 6. Experiments in Progress

None. M0.5 evidence is complete.

## 7. Known Blockers

- Host `sudo -n` unavailable and `RmProfilingAdminOnly: 1` unchanged; PM
  counters require the authorized Docker root route.
- Nsight Compute remains unusable; not required for P1-M0.
- PM sample 0 carries a multi-day window; labeled `startup_anomaly`.
- Shared GB10: a co-tenant vLLM process was resident during the session. It was
  idle before/after the final matrix; per-run tenant utilization was not
  sampled. An earlier matrix attempt during tenant activity was discarded and
  retained outside the repository.

## 8. Review These First

1. `scripts/phase1/analyze_matrix.py` - validity gates, statistics, aligned
   trace derivation.
2. `scripts/phase1/run_matrix.sh` - rotation, fixed repetitions, warm-up,
   privilege split, chown.
3. `reports/phase1/matrix_results.md` - all tables.
4. `reports/phase1/final_p1_m0_report.md` - verdict and limitations.
5. `src/phase1/runner/benchmark_runner.cu` - warm-up bound change only since
   M0.4.

## 9. Incomplete or Unverified

- M0.5 commit and push are pending at checkpoint time; verified at the end of
  the milestone.
- Per-run co-tenant GPU utilization was not recorded; residual interference
  cannot be excluded.
- PM values are device-level; no per-kernel attribution is claimed.
- Excluded and exploratory metrics are retained raw but not interpreted.
- No formal Attention/MLP/GEMM profiling or Phase 2 work was started.

## 10. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Base HEAD: `41e97b6` (M0.4); M0.5 commit pending
- Working tree: M0.5 sources, configs, data, docs, and reports uncommitted
- Manifest: `reports/phase1/review_manifest.json`
