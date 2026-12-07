# Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **M7 — Privileged Completion of Phase 0**, verdict **PASS**
- Task: PM Sampling, Activity+PM fusion, four-configuration overhead, PC Sampling,
  and Range Profiling completed under the user-authorized privileged route.

## 2. Last Completed Step

Ten interleaved runs per configuration measured wall time none 71.205 ms,
Activity 72.238 ms (+1.45%), PM 73.317 ms (+2.97%), and Activity+PM 83.695 ms
(+17.54%), with phase deltas ≤1.48%. PM samples were fused with Activity:
7,241 valid samples, 100,008 ns median cadence, 50.8% midpoints inside kernels.
PC Sampling collected 23,777 samples in the probe and 219–1,324 per dedicated
run (36 stall reasons, 0 dropped). Range Profiling collected 3 ranges at 1 pass
with `sm__ctas_launched.sum` = 196 and passed verification. The zero-sample PC
bug was traced to sharing one `CUpti_PCSamplingData` between configuration and
`GetData`; distinct objects are required on GB10.

## 3. Files Created or Modified This Checkpoint

Created:

- `scripts/phase0/run_privileged_overhead_experiment.sh`
- `scripts/phase0/analyze_pm_alignment.py`
- `src/phase0/deep_profiling/pc_sampling_collector.cu`
- `data/phase0/processed/overhead_m7/` (40 runs + `overhead_summary.json`)
- `data/phase0/processed/alignment_m7/{aligned_trace.csv,pm_alignment_summary.json}`
- `data/phase0/processed/privileged_m7/{pm_probe,dual_probe,pc_collector,deep_profiling}/`
- `reports/phase0/logs/m7_*.log`

Modified:

- `src/phase0/deep_profiling/deep_profiling_probe.cu` (split PC buffers; diagnostic fields)
- `src/phase0/deep_profiling/CMakeLists.txt` (collector target)
- `src/phase0/pm_sampling_collector/pm_sampling_collector.cu` (`collection_wall_ns`)
- `src/phase0/dual_collector/dual_collector.cu` (`collection_wall_ns`)
- `scripts/phase0/analyze_overhead.py` (schema v2, four configurations)
- `reports/phase0/{final_feasibility_report,pm_sampling_validation,timestamp_alignment,overhead_evaluation,deep_profiling_capability,findings,agent_status}.md`
- `README.md`, `docs/development_roadmap.md`

## 4. Commands Run Since the Previous Checkpoint

- `scripts/phase0/run_privileged_overhead_experiment.sh 10` → 40 runs, all validators PASS
- `python3 scripts/phase0/analyze_overhead.py --root data/phase0/processed/overhead_m7` → exit 0
- `python3 scripts/phase0/analyze_pm_alignment.py --root .../overhead_m7 --out .../alignment_m7` → 7,241 valid samples
- Privileged `pm_sampling_collector` probe → 450 samples, 0 overflow
- Privileged `dual_collector` probe → 20 kernels, 0 dropped, 1,357 PM samples
- Privileged `deep_profiling_probe --skip-range` → 23,777 PC samples
- Privileged `deep_profiling_probe --skip-pc` → availability fill success
- Privileged upstream `range_profiling` sample → 3 ranges, 1 pass, verification passed
- Privileged `pc_sampling_collector` × 3 → 219/220/1,324 samples
- Privileged `ncu --version` / `--query-metrics` → metric-layer init failure (logged)

## 5. Build and Test Status

- Build: **PASS** for all targets (`pc_sampling_collector` added).
- Activity validator: **PASS** on all 10 Activity and 10 dual overhead runs.
- PM validation: **PASS**, `status: OK`, positive samples, 0 overflow in all 20 PM/dual runs.
- Fusion analysis: **PASS**, 7,241 valid samples.
- PC Sampling: **PASS** under privilege, 0 dropped.
- Range Profiling: **PASS** (official sample), availability fill **PASS** (in-repo probe).
- Nsight Compute: **LIMITATION**, counters unusable in this environment.

## 6. Experiments in Progress

None.

## 7. Known Blockers

- Non-root counter access is still denied by `RmProfilingAdminOnly: 1`; all counter
  work uses the authorized privileged container route. No host policy change.
- Nsight Compute metric collection cannot initialize on the host/container route.
- PM Sampling remains device-level; no per-kernel attribution is claimed.

## 8. Review These First

1. `reports/phase0/final_feasibility_report.md` — verdict and 14 answers.
2. `data/phase0/processed/overhead_m7/overhead_summary.json` — four-config statistics.
3. `data/phase0/processed/alignment_m7/pm_alignment_summary.json` — fusion evidence.
4. `data/phase0/processed/privileged_m7/deep_profiling/pc_sampling_probe.json` — PC success.
5. `reports/phase0/logs/m7_range_sample.log` — Range collection and verification.
6. `src/phase0/deep_profiling/pc_sampling_collector.cu` — split-buffer fix.

## 9. Incomplete or Unverified

- Non-root counter execution (blocked by policy; not required for the privileged PASS).
- Multi-pass Range metrics and in-repo Range collection pipeline (survey-level only).
- Nsight Compute counter/replay results (unusable).
- Per-kernel PM attribution and bubble root-cause attribution (out of Phase 0 scope).

## 10. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase0/gb10-feasibility`
- Milestone HEAD: M7 privileged completion commit(s); M6 baseline `11f251c`
- Working tree: clean after the M7 commits and status snapshot
- Manifest: `reports/phase0/review_manifest.json`
