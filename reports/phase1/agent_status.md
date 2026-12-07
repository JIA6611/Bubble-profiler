# BubbleScope Phase 1 Status

## Project
BubbleScope — Phase 1, P1-M0 Microbenchmark Infrastructure

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase1/operator-microbench

## Current Milestone
M0.4 — Instrumentation Integration — **COMPLETE, COMMIT PENDING**

## Status
M0.1-M0.3 are committed and pushed (`73fa7f1`, `86602d2`, `6ee9215`,
`7668114`). The runner now supports `none`, `activity`, `pm`, and `both`
modes through a reusable Activity recorder and a Phase-0-equivalent PM
Sampling wrapper. PM output is long-format, phase-classified, and
privilege-aware. The M0.4 commit and push are pending.

## Environment Check (2026-12-07)
- GPU: NVIDIA GB10, compute capability 12.1, 48 SMs (VERIFIED)
- Driver 580.178.04 (VERIFIED)
- CUDA 13.0 V13.0.88, CUPTI 2025.3.1 (VERIFIED)
- Nsight Systems 2025.3.2.474, Nsight Compute 2025.3.1.0 (VERIFIED)
- `RmProfilingAdminOnly: 1` unchanged; non-root counters remain blocked
- `sudo -n true` fails (password required); no password stored
- Docker 29.2.1 aarch64, user `zyx` in `docker` group; privileged image
  `nvcr.io/nvidia/k8s/dcgm-exporter:latest` cached (VERIFIED)
- Counters use the Phase 0 authorized privileged-container route only

## Completed
- [x] M0.1 design and review infrastructure (`73fa7f1`, `86602d2`)
- [x] M0.2 Activity recorder and four-scenario validation (`6ee9215`)
- [x] M0.3 strict config parser, workloads, runner, harness (`7668114`)
- [x] PM Sampling wrapper with the verified Phase 0 call sequence
- [x] `pm` and `both` modes; PM calibration, verification, measurement samplers
- [x] Long-format `pm_sampling_trace.csv` with valid/boundary/outside/startup
- [x] Metric-list SHA256, pass count, trigger, interval in metadata
- [x] BLOCKED contract: exit 3, header-only PM CSV, no fabricated samples
- [x] `both` BLOCKED retains the Activity trace
- [x] Five-run PM validation matrix: 5/5 PASS
- [x] M0.3 harness regression after calibration changes: 6/6 PASS
- [x] `reports/phase1/instrumentation_integration.md`

## In Progress
- [ ] M0.4 commit and push (`phase1(profiling): integrate Activity and PM Sampling`)
- [ ] M0.5 four-configuration overhead matrix (≥10 valid runs per workload)
- [ ] M0.5 derived alignment analysis and final P1-M0 report

## Current Blockers
None for M0.4. Host `sudo -n` is unavailable and
`RmProfilingAdminOnly: 1` is unchanged, so counter runs use the authorized
Docker root route. The route is working and validated.

## Latest Milestone Commit
M0.3 at `7668114`, pushed and verified on `origin/phase1/operator-microbench`.

## Latest Push Status
`origin/phase1/operator-microbench` = `7668114`. M0.4 push pending.

## Key M0.4 Results
- Non-root `pm` / `both`: exit 3, `status=BLOCKED`, error code 35,
  header-only PM CSV; `both` still wrote 691 Activity records.
- Root Docker `compute_serial_pm`: OK, 123 samples, 115 valid, 11.6 ms
  measurement, one pass, trigger `time`, zero overflow.
- Root Docker `compute_serial_both`: OK, 130 samples, 122 valid, 12.3 ms.
- Root Docker `tiny_serial_both`: OK, 131 samples, 123 valid, 12.4 ms.
- PM start 1.3-1.4 ms, stop 2.4-2.5 ms, decode 2.7-2.9 ms, CSV 0.9-1.0 ms,
  all reported outside the measurement marker.
- Sample 0 startup anomaly reproduced (multi-day window); excluded by status.
- Validation `overall: PASS` (5/5 runs); harness regression `overall: PASS`.

## Next Actions
1. Commit and push M0.4 (`phase1(profiling): integrate Activity and PM Sampling`).
2. Build the M0.5 matrix: none/activity/pm/both × three workloads × ≥10 valid
   runs, interleaved/randomized.
3. Compute median/p95/stdev/ratios for kernel phase, workload wall, collector
   setup/teardown, and serialization.
4. Derive aligned traces and write `reports/phase1/final_p1_m0_report.md`.
5. Do not start operator resource profiling or Phase 2 before P1-M0 acceptance.

## Last Updated
2026-12-07 (local)
