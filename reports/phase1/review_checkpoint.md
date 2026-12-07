# Phase 1 Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **P1-M0.3 — Benchmark Harness Implementation**
- Task: strict config parser, workload lifecycle, synthetic workloads,
  config-driven runner, phase markers, Activity integration, output schemas,
  validators.
- M0.2 is committed and pushed at `6ee9215`.

## 2. Last Completed Step

Implemented and validated the runner across six reference configurations and
seven negative configuration cases. All output, phase-attribution, stream,
grid/block, and dropped-record checks pass. The M0.3 commit is pending.

## 3. Files Created or Modified This Checkpoint

Created:

- `src/phase1/infrastructure/config/json_parser.h`
- `src/phase1/workload/workload.h`
- `src/phase1/workload/synthetic_workloads.cu`
- `src/phase1/workload/CMakeLists.txt`
- `src/phase1/runner/benchmark_runner.cu`
- `src/phase1/runner/CMakeLists.txt`
- `configs/phase1/` (six reference configs)
- `tests/phase1/validate_harness.py`
- `tests/phase1/test_config_validation.py`
- `scripts/phase1/run_harness_tests.sh`
- `reports/phase1/harness_validation.md`
- `data/phase1/harness_runs/20261207T080434Z/` (six runs + validators)

Modified:

- `src/phase1/infrastructure/instrumentation/activity_recorder.{h,cu}`
  (`set_phase_id` for the warm-up/measurement boundary)
- `CMakeLists.txt` (workload and runner targets)
- `reports/phase1/agent_status.md`, `review_checkpoint.md`, `findings.md`,
  `command_history.log`

## 4. Commands Run Since the Previous Checkpoint

- `cmake --build build --target benchmark_runner` → first build passed after
  fixing forward declaration and measurement timestamps
- `python3 tests/phase1/test_config_validation.py` → all cases PASS
- `scripts/phase1/run_harness_tests.sh` → six reference runs PASS
- Debug iterations: phase attribution bug fixed by boundary flush; calibration
  fixed by ten probes with instrumentation active
- `python3 tests/phase1/validate_harness.py --root ...` → overall PASS

## 5. Build and Test Status

- Build: PASS (runner, workloads, instrumentation, all Phase 0 targets)
- Reference configs: 6/6 PASS; negative configs: 7/7 PASS
- Activity phase attribution: warm-up rows phase 3, measurement rows phase 4
- Dropped records: zero in every Activity run
- Concurrent runs: configured stream count observed, round-robin distribution
- `none` mode: no Activity CSV and Activity disabled in summary
- Phase 0 collectors remain unmodified and buildable

## 6. Experiments in Progress

None. M0.3 validation data is complete under the run root.

## 7. Known Blockers

- `pm` and `both` modes are intentionally rejected until M0.4.
- PM Sampling requires the authorized Docker root route
  (`RmProfilingAdminOnly: 1`, no host sudo).
- Nsight Compute remains unusable; not required for P1-M0.

## 8. Review These First

1. `src/phase1/runner/benchmark_runner.cu` — lifecycle, phase boundary,
   calibration, measured loop, outputs.
2. `src/phase1/workload/synthetic_workloads.cu` — workload kernels and
   allocation/initialization.
3. `src/phase1/infrastructure/config/json_parser.h` — strict config parsing.
4. `reports/phase1/harness_validation.md` — evidence and two findings.

## 9. Incomplete or Unverified

- M0.3 commit and push are pending.
- One run per configuration; no timing distribution or overhead ratio yet.
- PM Sampling, long-format PM trace, and boundary labeling are M0.4.
- Cross-domain alignment of CUPTI timestamps and host phase timestamps is
  deferred to M0.5.
- Wall time includes context startup and teardown; only measurement phase and
  kernel busy time are isolated.

## 10. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Base HEAD: `6ee9215` (M0.2); M0.3 commit pending
- Working tree: M0.3 sources, configs, data, and reports uncommitted
- Manifest: `reports/phase1/review_manifest.json`
