# Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **M3 — CUPTI Activity Collector** (deliverables verified)
- Task: commit and push `phase0(activity): implement CUPTI Activity collector`, then start M4.

## 2. Last Completed Step

The Activity collector ran on the controlled workload and the trace validator passed:
10 kernel records (5 compute + 5 memory), 1 memset, 0 dropped records, 61.23 ms span.
Activity tracing required no elevated privileges, unlike PM Sampling.

## 3. Files Created or Modified This Checkpoint

Created:

- `src/phase0/workload/controlled_workload.h`
- `src/phase0/workload/controlled_workload.cu`
- `src/phase0/workload/CMakeLists.txt`
- `src/phase0/activity_collector/activity_collector.cu`
- `src/phase0/activity_collector/CMakeLists.txt`
- `tests/phase0/validate_activity_trace.py`
- `scripts/phase0/run_activity_experiment.sh`
- `reports/phase0/activity_validation.md`
- `data/phase0/processed/activity_m3/activity_trace.csv`
- `data/phase0/processed/activity_m3/activity_summary.json`
- `data/phase0/processed/activity_m3/host_phases.csv`
- `reports/phase0/logs/m3_activity_run.log`
- `reports/phase0/logs/m3_validation.log`

Modified:

- `CMakeLists.txt` (workload + activity collector subdirectories)
- `docs/development_roadmap.md` (M3 status, timestamp note)
- `reports/phase0/findings.md`, `command_history.log`, `agent_status.md`

## 4. Commands Run Since the Previous Checkpoint

All successful:

- `cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121`
- `cmake --build build -j20`
- `activity_collector --out data/phase0/processed/activity_m3`
- `validate_activity_trace.py --reps 5 --gap-us 5000` → PASS
- `stat`/`date` comparison of activity timestamps to file mtime
- `run_activity_experiment.sh /tmp/activity_script_test 3 2000` → PASS
- rebuild, rerun, revalidate canonical configuration → PASS

## 5. Build and Test Status

- Build: **PASS** (workload static library and `activity_collector`).
- Trace validation: **PASS** (`reports/phase0/logs/m3_validation.log`).
- Reproduction script: **PASS** at two configurations.
- No unit test framework is used yet; the validator is a standalone script.

## 6. Experiments in Progress

None. The canonical M3 experiment is complete; its artifacts are in
`data/phase0/processed/activity_m3/`.

## 7. Known Blockers

- `RmProfilingAdminOnly: 1` still blocks non-root PM Sampling and Nsight Compute counter
  queries. M4 code can be written, but runtime collection needs a user decision.

## 8. Review These First

1. `reports/phase0/activity_validation.md` — results, measurements, limitations.
2. `data/phase0/processed/activity_m3/activity_trace.csv` — actual kernel timeline.
3. `tests/phase0/validate_activity_trace.py` — acceptance checks.
4. `src/phase0/activity_collector/activity_collector.cu` — CUPTI API use and callbacks.
5. `data/phase0/processed/activity_m3/activity_summary.json` — run metadata.

## 9. Incomplete or Unverified

- Exact CUPTI timestamp ↔ `CLOCK_REALTIME` offset: unmeasured (M5).
- Overlapping/concurrent kernels: not exercised; workload is single-stream.
- Profiling overhead: not measured yet (M7).
- PM Sampling and dual collection: blocked (M4/M5).
- M3 commit/push pending at snapshot time.

## 10. Snapshot Metadata

- Timestamp: 2026-12-06 19:30 (Asia/Shanghai)
- Branch: `phase0/gb10-feasibility`
- HEAD at snapshot: `5f026a8526930644b251e0b95bc3df4a71a9cd6b` (M2 review snapshot)
- Manifest: `reports/phase0/review_manifest.json`
