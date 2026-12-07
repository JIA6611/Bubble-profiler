# Phase 1 Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **P1-M0.4 — Instrumentation Integration**
- Task: CUPTI PM Sampling wrapper, `pm`/`both` modes, warm-up-integrated PM
  lifecycle, long-format PM trace, measurement-window validity classification,
  metric-list identity, privilege failure contract, validators, and evidence.
- M0.3 is committed and pushed at `7668114`; M0.4 commit is pending.

## 2. Last Completed Step

Implemented and validated PM Sampling alongside Activity. The final evidence
matrix is 5/5 PASS: two non-root BLOCKED runs (exit 3, no samples) and three
privileged Docker runs (OK, one pass, zero overflow, 123-131 samples, 115-123
valid, 10.6-12.4 ms measurement). The M0.3 harness suite still passes 6/6.

No formal operator profiling was performed.

## 3. Files Created or Modified This Checkpoint

Created:

- `src/phase1/infrastructure/instrumentation/pm_sampler.h`
- `src/phase1/infrastructure/instrumentation/pm_sampler.cu`
- `src/phase1/infrastructure/hash/sha256.h`
- `configs/phase1/compute_serial_pm.json`
- `configs/phase1/compute_serial_both.json`
- `configs/phase1/tiny_serial_both.json`
- `tests/phase1/validate_pm_sampling.py`
- `scripts/phase1/run_pm_tests.sh`
- `reports/phase1/instrumentation_integration.md`
- `data/phase1/pm_validation/20261207T081632Z/` (5 runs + validation)
- `data/phase1/harness_runs/20261207T081426Z/` (M0.3 regression run)

Modified:

- `src/phase1/runner/benchmark_runner.cu` — PM config, calibration with PM,
  three-sampler lifecycle, PM CSV, classification, metadata/summary, exit codes.
- `src/phase1/runner/CMakeLists.txt` — hash include path.
- `src/phase1/infrastructure/instrumentation/CMakeLists.txt` — PM source.
- `tests/phase1/test_config_validation.py` — PM config cases.
- `docs/phase1/benchmark_schema.md` — trigger, hash canonicalization, PM
  lifecycle, CSV, summary fields.
- `docs/phase1/infrastructure_architecture.md` — lifecycle, PM sampler
  reinitialization, start/stop placement, error handling.
- `docs/phase1/metric_policy.md` — hash canonicalization, PM summary status.
- `reports/phase1/findings.md` — F1-0010 through F1-0013.
- `reports/phase1/agent_status.md`, `review_checkpoint.md`,
  `command_history.log`, `reports/phase1/logs/`.

## 4. Commands Run Since the Previous Checkpoint

- `cmake --build build --target bubblescope_phase1_instrumentation` → fixed
  missing `cupti_target.h`; PASS
- `cmake --build build --target benchmark_runner` → fixed string concatenation;
  PASS
- Non-root smoke runs of `compute_serial_pm` → BLOCKED exit 3 as designed
- Privileged smoke runs via Docker → PM OK; exposed CUPTI start-reuse failure
  and calibration/clock instability
- `scripts/phase1/run_pm_tests.sh` → final 5/5 PASS under
  `data/phase1/pm_validation/20261207T081632Z/`
- `python3 tests/phase1/validate_pm_sampling.py --root ...` → overall PASS
- `python3 tests/phase1/test_config_validation.py ...` → 9 negative cases,
  positive minimal, and non-empty-output rejection PASS
- `scripts/phase1/run_harness_tests.sh` → 6/6 PASS after calibration changes

## 5. Build and Test Status

- Build: PASS (all Phase 0 and Phase 1 targets)
- PM wrapper: single-pass check, GPU time trigger, zero overflow
- PM-only privileged: OK, 123 samples, 115 valid, 11.6 ms
- Activity+PM privileged compute: OK, 130 samples, 122 valid, 12.3 ms
- Activity+PM privileged tiny: OK, 131 samples, 123 valid, 12.4 ms
- Non-root PM/both: BLOCKED exit 3; header-only PM CSV; no fabricated samples
- BLOCKED `both`: Activity retained (691 records)
- PM CSV: exact long header, 10 metrics per sample, no kernel attribution
- Metric SHA256 matches Python `hashlib` of the canonical name list
- Dropped Activity records: zero in every Activity run
- M0.3 harness regression: 6/6 PASS

## 6. Experiments in Progress

None. M0.4 evidence is complete. Exploratory calibration attempts are recorded
in findings F1-0011 but are not part of the final evidence root.

## 7. Known Blockers

- Host `sudo -n` unavailable and `RmProfilingAdminOnly: 1` unchanged; PM
  counters require the authorized Docker root route.
- Nsight Compute remains unusable; not required for P1-M0.
- PM sample 0 carries a corrupted multi-day window on this platform; it is
  labeled `startup_anomaly` and must be excluded by analysis.

## 8. Review These First

1. `src/phase1/infrastructure/instrumentation/pm_sampler.cu` — PM call order,
   pass check, trigger fallback, decode/evaluate, cleanup.
2. `src/phase1/runner/benchmark_runner.cu` — three-sampler lifecycle,
   calibration-with-PM, measurement marker placement, classification, CSV.
3. `tests/phase1/validate_pm_sampling.py` — independent contract checks.
4. `reports/phase1/instrumentation_integration.md` — evidence and verdict.

## 9. Incomplete or Unverified

- M0.4 commit and push are pending.
- Only one privileged run per PM config; overhead distributions are M0.5.
- `aligned_trace.csv` derivation and cross-domain statistics are M0.5.
- PM values are device-level; no per-kernel attribution is claimed.
- Always-zero and exploratory metrics are retained raw but not interpreted.

## 10. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Base HEAD: `7668114` (M0.3); M0.4 commit pending
- Working tree: M0.4 sources, configs, data, docs, and reports uncommitted
- Manifest: `reports/phase1/review_manifest.json`
