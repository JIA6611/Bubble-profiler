# BubbleScope Phase 1 Status

## Project
BubbleScope - Phase 1, P1-M0 Microbenchmark Infrastructure

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase1/operator-microbench

## Current Milestone
P1-M0 - **COMPLETE, AWAITING USER ACCEPTANCE**

## Status
M0.1-M0.4 are committed and pushed (`73fa7f1`, `86602d2`, `6ee9215`,
`7668114`, `41e97b6`). M0.5 experimental validation is complete in the working
tree and committed with this status update. Formal operator profiling and
Phase 2 have not started.

## Environment Check (2026-12-07)
- GPU: NVIDIA GB10, compute capability 12.1, 48 SMs (VERIFIED)
- Driver 580.178.04 (VERIFIED)
- CUDA 13.0 V13.0.88, CUPTI 2025.3.1 (VERIFIED)
- Nsight Systems 2025.3.2.474, Nsight Compute 2025.3.1.0 (VERIFIED)
- `RmProfilingAdminOnly: 1` unchanged; non-root counters remain blocked
- `sudo -n true` fails (password required); no password stored
- Docker 29.2.1 aarch64, user `zyx` in `docker` group; privileged image
  `nvcr.io/nvidia/k8s/dcgm-exporter:latest` cached (VERIFIED)
- Shared host: a co-tenant vLLM process (`liz`) was resident during M0.5; it
  was idle before/after the final matrix (see limitations)

## Completed
- [x] M0.1 design and review infrastructure (`73fa7f1`, `86602d2`)
- [x] M0.2 Activity recorder and four-scenario validation (`6ee9215`)
- [x] M0.3 strict config parser, workloads, runner, harness (`7668114`)
- [x] M0.4 PM Sampling wrapper, `pm`/`both` modes, BLOCKED contract (`41e97b6`)
- [x] M0.5 12-cell overhead matrix: 168 runs, 166 valid, 12/12 cells >=10
- [x] Derived `aligned_trace.csv` for all valid `both` runs; row counts match
- [x] Median/p95/stdev/ratios for phase, wall, collection, serialization
- [x] `reports/phase1/matrix_results.md`
- [x] `reports/phase1/final_p1_m0_report.md` - verdict PASS

## In Progress
- None. P1-M0 awaits user acceptance.

## Current Blockers
None for P1-M0. Host `sudo -n` is unavailable and
`RmProfilingAdminOnly: 1` is unchanged, so counter runs use the authorized
Docker root route. The route is working and validated.

## Latest Milestone Commit
M0.4 at `41e97b6`; M0.5 commit is this status update.

## Latest Push Status
`origin/phase1/operator-microbench` = `41e97b6` before the M0.5 push.
M0.5 push is performed and verified at the end of the milestone.

## Key M0.5 Results
- Matrix `data/phase1/matrix/20261207T082349Z`: 14 iterations x 12 configs,
  166/168 runs valid, every cell >=10 valid.
- Phase medians: compute 11.0-12.6 ms, memory 11.8-12.6 ms, tiny 10.6-16.0 ms.
- PM cost is lifecycle-dominated: collection 18.9-24.2 ms, wall 1.84-2.10x
  `none`; PM phase itself 0.95-0.97x at fixed repetitions.
- Activity: 1.06-1.07x wall; tiny phase 1.46x (launch-bound).
- PM collector medians: start 1.34-1.37 ms, stop 2.43-2.50 ms, decode
  2.62-2.88 ms, CSV 0.85-1.14 ms, teardown 12.4-13.1 ms.
- Aligned rows = valid samples: compute 1618, memory 1748, tiny 2062.
- `l1tex__t_sector_hit_rate.pct` is nonzero on memory; remains excluded.
- Two runs excluded by the 10-21 ms PM phase gate; all cells still valid.

## Next Actions
1. User acceptance of P1-M0.
2. Only after acceptance: define formal Attention/MLP/GEMM profiling scope.
3. Do not start Phase 2 before acceptance.

## Last Updated
2026-12-07 (local)
