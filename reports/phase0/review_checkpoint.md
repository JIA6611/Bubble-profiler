# Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **M6 — Phase 0 Completion**, verdict **PARTIAL PASS**
- Task: commit and push `phase0(report): complete GB10 feasibility evaluation`.

## 2. Last Completed Step

Task 6 established that PC Sampling enable/configuration succeed for a non-root
user (36 stall reasons) but `cuptiPCSamplingStart` fails with error 35; Range
Profiling fails at counter availability; `ncu --query-metrics` reports
`ERR_NVGPUCTRPERM`; Nsight Systems timeline profiling works. Task 7 measured 10
interleaved trials per configuration: Activity wall +4.45% (72.011 → 75.214 ms),
with all Activity runs validator PASS. Task 8 wrote the 14-question final report.

## 3. Files Created or Modified This Checkpoint

Created:

- `src/phase0/deep_profiling/deep_profiling_probe.cu`
- `src/phase0/deep_profiling/CMakeLists.txt`
- `src/phase0/workload/workload_runner.cu`
- `scripts/phase0/run_overhead_experiment.sh`
- `scripts/phase0/analyze_overhead.py`
- `reports/phase0/deep_profiling_capability.md`
- `reports/phase0/overhead_evaluation.md`
- `reports/phase0/final_feasibility_report.md`
- `data/phase0/processed/deep_profiling_m6/{pc_sampling_probe.json,range_profiling_probe.json}`
- `data/phase0/processed/overhead_m6/` (20 run directories + `overhead_summary.json`)
- `reports/phase0/logs/m6_{deep_profiling,pc,range,nsys,ncu,overhead,alignment}*.log`

Modified:

- `CMakeLists.txt` (deep_profiling subdirectory)
- `src/phase0/workload/CMakeLists.txt` (workload_runner target)
- `README.md` (Phase 0 result)
- `docs/development_roadmap.md` (M6, exit criteria, constraints)
- `reports/phase0/{findings.md,command_history.log,agent_status.md}`

## 4. Commands Run Since the Previous Checkpoint

- `cmake -S . -B build -DCMAKE_BUILD_TYPE=Release`; `cmake --build build -j8`
- `deep_profiling_probe --skip-pc` / `--skip-range` → exit 0 in both modes
- `nsys profile /bin/true` → exit 0; `ncu --query-metrics` → `ERR_NVGPUCTRPERM`
- `scripts/phase0/run_overhead_experiment.sh 10` → exit 0
- `scripts/phase0/analyze_overhead.py` → exit 0, `overhead_summary.json`

## 5. Build and Test Status

- Build: **PASS** for all targets.
- Activity validator: **PASS** on all 10 overhead runs and M5 dual run.
- Task 6 probes: **PASS as probes**, profiling denied at documented gates.
- Task 7: **PARTIAL** (2 of 4 configurations runnable).
- Task 8: **COMPLETE** with PARTIAL PASS verdict.

## 6. Experiments in Progress

None. No counter-based experiment can proceed without a permission decision.

## 7. Known Blockers

- `RmProfilingAdminOnly: 1` denies PM/PC/Range/Nsight Compute counter access.
- PM/PC/Range success paths and overhead remain unverified; no fused trace exists.

## 8. Review These First

1. `reports/phase0/final_feasibility_report.md` — 14 answers and verdict.
2. `data/phase0/processed/deep_profiling_m6/pc_sampling_probe.json` — PC gate at start.
3. `data/phase0/processed/overhead_m6/overhead_summary.json` — 10+10 trial statistics.
4. `reports/phase0/deep_profiling_capability.md` — mechanism distinctions.
5. `reports/phase0/overhead_evaluation.md` — method and threats to validity.

## 9. Incomplete or Unverified

- PM samples, PM timestamp domain, sample cadence/overflow, sample-to-kernel mapping.
- Running Activity+PM coexistence; fused `aligned_trace.csv`.
- PC Sampling / Range Profiling success paths under privilege.
- PM and both-enabled overhead.
- M6 commit/push pending at snapshot time.

## 10. Snapshot Metadata

- Timestamp: 2026-12-06 19:41 (Asia/Shanghai)
- Branch: `phase0/gb10-feasibility`
- HEAD at snapshot: `6b861ee` (M5)
- Working tree: M6 changes uncommitted at snapshot
- Manifest: `reports/phase0/review_manifest.json`
