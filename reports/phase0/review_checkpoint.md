# Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **M5 — Activity and PM Sampling Alignment** (partial: Activity↔host
  verified; PM fusion blocked)
- Task: commit and push `phase0(alignment): validate Activity and PM Sampling fusion`,
  then start M6.

## 2. Last Completed Step

The clock-offset probe measured `CLOCK_REALTIME_ns - cuptiGetTimestamp_ns` over 2,000
bracketed samples: median 0 ns, p05/p95 -8/+8 ns. The dual collector then enabled
Activity and attempted PM Sampling in one process; PM stopped at the availability fill
(error 35), the run continued Activity-only, and 20 kernels were validated with zero
dropped records. `analyze_alignment.py` joined Activity kernels to the new
`CLOCK_REALTIME` host phases: launch-to-start median 22.6 µs, kernel-end-to-host-return
median 1.1 µs.

## 3. Files Created or Modified This Checkpoint

Created:

- `src/phase0/alignment/clock_offset_probe.cu`
- `src/phase0/alignment/CMakeLists.txt`
- `src/phase0/dual_collector/dual_collector.cu`
- `src/phase0/dual_collector/CMakeLists.txt`
- `scripts/phase0/analyze_alignment.py`
- `data/phase0/processed/alignment_m5/clock_offset_samples.csv`
- `data/phase0/processed/alignment_m5/clock_offset_summary.json`
- `data/phase0/processed/alignment_m5/dual/{activity_trace.csv,host_phases.csv,dual_summary.json,activity_host_alignment.csv,activity_host_alignment.json}`
- `reports/phase0/timestamp_alignment.md`
- `reports/phase0/logs/m5_{clock_offset,dual_run,dual_validation,alignment_analysis}.log`

Modified:

- `CMakeLists.txt` (alignment and dual_collector subdirectories)
- `src/phase0/workload/controlled_workload.cu` (host phases now `CLOCK_REALTIME`)
- `tests/phase0/validate_activity_trace.py` (accepts dual summary schema)
- `docs/development_roadmap.md` (M5 status)
- `reports/phase0/{findings.md,command_history.log,agent_status.md}`

## 4. Commands Run Since the Previous Checkpoint

- `cmake --build build -j8` → exit 0 for all binaries
- `clock_offset_probe --out data/phase0/processed/alignment_m5 --samples 2000` → exit 0
- `dual_collector --out .../dual --reps 10 --gap-us 5000 --interval-ns 100000` → exit 0,
  PM blocked, Activity-only fallback
- `validate_activity_trace.py ... --reps 10 --gap-us 5000` → PASS
- `analyze_alignment.py ... --reps 10` → exit 0

## 5. Build and Test Status

- Build: **PASS** for all six binaries (probe, enumerate, workload lib, Activity, PM,
  clock probe, dual).
- Activity validation on the 10-rep dual run: **PASS** (20 kernels, 1 memset, 0 dropped).
- Clock-offset measurement: **PASS** (identity mapping supported).
- PM Sampling runtime: **BLOCKED** at `cuptiPmSamplingGetCounterAvailability(fill)`.
- PM fusion: **BLOCKED**; no fused trace exists.

## 6. Experiments in Progress

None. The 4-configuration × ≥10-rep fusion matrix was not started because PM Sampling
cannot start.

## 7. Known Blockers

- `RmProfilingAdminOnly: 1` blocks non-root counter access. Needs a user decision:
  privileged run, driver policy change, or accepting a PM-blocked Phase 0.

## 8. Review These First

1. `reports/phase0/timestamp_alignment.md` — measured clock result and fusion verdict.
2. `data/phase0/processed/alignment_m5/clock_offset_summary.json` — offset distribution.
3. `data/phase0/processed/alignment_m5/dual/dual_summary.json` — PM blocker plus valid
   Activity counts in one run.
4. `src/phase0/dual_collector/dual_collector.cu` — failure isolation and no fabricated
   PM samples.
5. `scripts/phase0/analyze_alignment.py` — pairing and atomic output logic.

## 9. Incomplete or Unverified

- PM sample timestamp domain, cadence, overflow, and sample-to-kernel mapping.
- Running Activity + PM Sampling coexistence (PM never started).
- Four-configuration fusion matrix and PM/both overhead.
- M5 commit/push pending at snapshot time.

## 10. Snapshot Metadata

- Timestamp: 2026-12-06 19:36 (Asia/Shanghai)
- Branch: `phase0/gb10-feasibility`
- HEAD at snapshot: `ec8b4ffc0a916e5576e13a52ba714dc3e2e5a885` (M4)
- Working tree: M5 changes uncommitted at snapshot
- Manifest: `reports/phase0/review_manifest.json`
