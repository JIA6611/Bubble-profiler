# BubbleScope Phase 0 Status

## Project
BubbleScope

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase0/gb10-feasibility

## Current Milestone
M6 - Phase 0 Completion — **PARTIAL PASS**

## Status
PHASE 0 COMPLETE (PARTIAL PASS) — Activity and Activity↔host alignment verified;
counter-based profiling (PM, PC, Range) blocked by privileges; M6 committed and pushed

## Completed
- [x] M0 repository bootstrap, committed f34ded6, pushed
- [x] M1 environment inspection, committed c292f19, pushed
- [x] Live Independent Review Protocol added to AGENTS.md (section 11.1)
- [x] M2 metric capability, committed 5a8cfaa, pushed
- [x] `probe_device_support`: RANGE/PCS/SASS/PM all SUPPORTED on GB20B
- [x] 1,496 base metrics inventoried; 129/184 derived accepted, 122 single-pass
- [x] 10-metric single-pass PM set validated (`pm_sampling_metric_set_v1.txt`)
- [x] M3 Activity collector, committed 2ececa8, pushed; validator PASS
- [x] M4 PM collector, committed ec8b4ff, pushed; honest BLOCKED summary
- [x] M5 clock offset measured: median 0 ns, p05/p95 -8/+8 ns
- [x] M5 dual collector: PM failure isolated, 20 Activity kernels, 0 dropped
- [x] M5 alignment report and analysis tooling, committed 6b861ee, pushed
- [x] M6 Task 6: PC Sampling enable+configure succeed, Start error 35; Range
      availability fill error 35; ncu `ERR_NVGPUCTRPERM`; nsys timeline works
- [x] M6 Task 7: overhead, 10 interleaved trials/config; Activity wall +4.45%
- [x] M6 Task 8: 14-question final report with PARTIAL PASS verdict
- [x] README and roadmap updated with Phase 0 result and Phase 1 guidance

## In Progress
- [ ] None. Awaiting user decision on counter privileges before counter-based work.

## Key Results
- GPU: NVIDIA GB10 (GB20B), CC 12.1; driver 580.178.04; CUDA 13.0; CUPTI 2025.3.1.
- Activity is reliable for non-root: 10/10 Task 7 runs validated, 0 dropped records.
- Activity timestamps are CLOCK_REALTIME ns; identity mapping needs no epoch correction.
- Activity↔host pairing: launch median 22.6 µs, p95 69.2 µs; return median 1.1 µs.
- Activity overhead: compute +0.27%, memory +0.88%, gap +1.15%, wall +4.45%.
- PM Sampling: no samples; blocked at counter availability (error 35).
- PC Sampling: enable and configuration succeed (36 stall reasons); Start blocked (35).
- Range Profiling: availability fill blocked (35). Nsight Compute metric query blocked.
- No DRAM metrics; SM+warp metrics cannot share a single PM pass.

## Current Blockers
- **Counter permission:** `RmProfilingAdminOnly: 1` denies non-root counter access.
  Needs a user decision: privileged run, policy change, or accepting the PM-blocked
  Phase 0 result. No sudo or system change has been attempted.
- No fused Activity+PM trace, PM timestamp domain, or PM overhead exists.

## Latest Milestone Commit
11f251c — phase0(report): complete GB10 feasibility evaluation (M6)
Later commits (c9e569c, 3909e51) are review/status snapshots.

## Latest Push Status
SUCCESS — origin/phase0/gb10-feasibility at 3909e51 (M6 and review snapshots pushed).

## Next Actions
1. User decision on counter privileges for PM/PC/Range collection.
2. If approved: run the 4-configuration × ≥10-rep fusion matrix and complete PM
   timestamp/sample validation, then update the final report.
3. Phase 1 may begin on Activity-only microbenchmarks without waiting.

## Last Updated
2026-12-06 19:40 (local)
