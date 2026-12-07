# BubbleScope Phase 0 Status

## Project
BubbleScope

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase0/gb10-feasibility

## Current Milestone
M7 — Privileged completion of Phase 0 — **PASS**

## Status
PHASE 0 COMPLETE (PASS, privileged counter route) — Activity, PM Sampling,
Activity+PM fusion, four-configuration overhead, PC Sampling, and Range
Profiling are all measured on GB10. Counter collection requires the authorized
privileged container route; non-root remains blocked.

## Completed
- [x] M0 repository bootstrap, committed f34ded6
- [x] M1 environment inspection, committed c292f19
- [x] Live Independent Review Protocol added to AGENTS.md (section 11.1)
- [x] M2 metric capability, committed 5a8cfaa
- [x] `probe_device_support`: RANGE/PCS/SASS/PM all SUPPORTED on GB20B
- [x] 1,496 base metrics inventoried; 129/184 derived accepted, 122 single-pass
- [x] 10-metric single-pass PM set validated (`pm_sampling_metric_set_v1.txt`)
- [x] M3 Activity collector, committed 2ececa8; validator PASS
- [x] M4 PM collector, committed ec8b4ff; non-root BLOCKED summary retained
- [x] M5 clock offset measured: median 0 ns, p05/p95 −8/+8 ns
- [x] M5 dual collector failure isolation, committed 6b861ee
- [x] M6 Task 6 survey, Task 7 two-config overhead, Task 8 report, committed 11f251c
- [x] M7 privileged PM-only run: 450 samples, 0 overflow
- [x] M7 privileged dual matrix: 10 runs, 20 kernels + ~720 PM samples/run,
      0 dropped, 0 overflow
- [x] M7 four-configuration overhead matrix: none/activity/pm/both × 10 runs
- [x] M7 PM↔Activity fusion: 7,241 valid samples, 100,008 ns cadence,
      50.8% midpoints inside kernels
- [x] M7 PC Sampling: 23,777 samples in probe; 219–1,324 in dedicated runs;
      36 stall reasons; split-buffer zero-sample bug fixed
- [x] M7 Range Profiling: availability fill success; official sample collects
      3 ranges, 1 pass, `sm__ctas_launched.sum` = 196, verification passed
- [x] M7 reports updated: final feasibility, PM, alignment, overhead,
      deep profiling, findings
- [x] README and roadmap updated with PASS verdict and privileged precondition

## In Progress
- [ ] None. Phase 1 not started; awaiting user confirmation.

## Key Results
- GPU: NVIDIA GB10 (GB20B), CC 12.1; driver 580.178.04; CUDA 13.0; CUPTI 2025.3.1.
- Activity: 10/10 Activity runs and 10/10 dual runs valid, 0 dropped records.
- Activity timestamps are CLOCK_REALTIME ns; identity mapping needs no epoch correction.
- Activity↔host pairing: launch median 22.6 µs, p95 69.2 µs; return median 1.1 µs.
- PM Sampling (privileged): 450 samples in probe; 704–737 samples/run in matrix;
  cadence median 100,008 ns; 0 overflow.
- Fusion: 7,241 valid samples; compute/gap `sm__cycles_active.avg` 224,896 vs 450;
  memory `lts__t_sectors.sum` 763,717 vs 4,405 in compute.
- Overhead (wall vs none): Activity +1.45%, PM +2.97%, both +17.54%; phase deltas
  ≤1.48%; wall includes teardown and is an upper bound.
- PC Sampling (privileged): 36 stall reasons, per-PC samples, 0 dropped.
- Range Profiling (privileged): availability fill OK; 1-pass range metric collected.
- Two PM metrics are always zero on GB10 (`l1tex__t_sector_hit_rate.pct`,
  `gpc__cgas_active_realtime.avg`); excluded from semantic claims.
- Nsight Compute counters remain unusable (host `ERR_NVGPUCTRPERM`, container
  metric-layer init failure); CUPTI profiling works independently.

## Current Blockers
- **Non-root counter permission:** `RmProfilingAdminOnly: 1`. Counter collection
  works only through the authorized privileged container route. No host policy
  change was made. A future non-root workflow needs a driver policy decision.
- **Nsight Compute:** not usable for counters in this environment; not required by
  Phase 0 because CUPTI Range/PC/PM work.
- **PM scope:** device-level only; no per-kernel attribution.

## Latest Milestone Commit
M7 commits on `phase0/gb10-feasibility`: `847edfe` (PM/dual traces),
`e0d997f` (fusion), `af0f051` (PC/Range), `5da19ad` (reports). M6 baseline is
`11f251c`.

## Latest Push Status
M7 commits `847edfe..cb80b06` pushed to `origin/phase0/gb10-feasibility`
(remote HEAD verified equal to local HEAD). M0–M6 were pushed previously.

## Next Actions
1. User confirmation before starting Phase 1.
2. If Phase 1 proceeds, use the privileged route for counter work and re-measure
   overhead on the operator microbenchmarks.
3. Keep the non-root Activity-only path available for experiments where privileged
   execution is not acceptable.

## Last Updated
2026-12-07 (local)
