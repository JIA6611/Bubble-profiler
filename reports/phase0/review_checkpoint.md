# Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **M4 — CUPTI PM Sampling Collector** (implemented; runtime blocked)
- Task: commit and push `phase0(pmsampling): implement CUPTI PM collector`, then M5.

## 2. Last Completed Step

The PM Sampling collector reproduced the M2 permission blocker in-process at
`cuptiPmSamplingGetCounterAvailability(fill)` (error 35). It wrote a BLOCKED summary with
zero samples and did not create a trace CSV. The Activity path remains verified.

## 3. Files Created or Modified This Checkpoint

Created:

- `src/phase0/pm_sampling_collector/pm_sampling_collector.cu`
- `src/phase0/pm_sampling_collector/CMakeLists.txt`
- `reports/phase0/pm_sampling_validation.md`
- `data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json`
- `reports/phase0/logs/m4_pm_sampling_run.log`

Modified:

- `CMakeLists.txt` (PM Sampling subdirectory)
- `docs/development_roadmap.md` (M4 blocked status)
- `reports/phase0/findings.md`, `command_history.log`, `agent_status.md`

## 4. Commands Run Since the Previous Checkpoint

- `cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121`; `cmake --build build -j20`
- `pm_sampling_collector --out data/phase0/processed/pm_sampling_m4` → exit 3, BLOCKED
- Inspected `pm_sampling_summary.json` (0 samples, no CSV)
- Read PM Sampling headers and the official sample to verify the API sequence

## 5. Build and Test Status

- Build: **PASS** for all four binaries.
- PM Sampling runtime: **BLOCKED** at the counter-availability fill.
- No PM samples exist; no PM validation of values, interval, or timestamps has run.
- Activity validation from M3 remains **PASS**.

## 6. Experiments in Progress

None. M4 stopped at the documented permission boundary.

## 7. Known Blockers

- `RmProfilingAdminOnly: 1` blocks non-root counter access. M5 fusion and PM overhead need
  a user decision: privileged run, driver policy change, or accepting a PM-blocked result.

## 8. Review These First

1. `reports/phase0/pm_sampling_validation.md` — implemented vs unverified stages.
2. `data/phase0/processed/pm_sampling_m4/pm_sampling_summary.json` — blocker evidence.
3. `src/phase0/pm_sampling_collector/pm_sampling_collector.cu` — API sequence and refusal
   to fabricate data.
4. `reports/phase0/logs/m4_pm_sampling_run.log` — exact error and exit path.

## 9. Incomplete or Unverified

- Trigger mode, enable/config/start, sample cadence, overflow, and value evaluation:
  implemented but unexecuted.
- PM↔Activity timestamp relation: unmeasured.
- Dual collection and overhead evaluation: not implemented/measured.
- M4 commit/push pending at snapshot time.

## 10. Snapshot Metadata

- Timestamp: 2026-12-06 19:31 (Asia/Shanghai)
- Branch: `phase0/gb10-feasibility`
- HEAD at snapshot: `2ececa80a72d60d98f4cd5777c45f83e8fbf2496` (M3)
- Manifest: `reports/phase0/review_manifest.json`
