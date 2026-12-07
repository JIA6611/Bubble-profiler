# BubbleScope Phase 1 Status

## Project
BubbleScope — Phase 1, P1-M0 Microbenchmark Infrastructure

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase1/operator-microbench

## Current Milestone
M0.3 — Benchmark Harness Implementation — **COMPLETE, COMMIT PENDING**

## Status
M0.1 and M0.2 are committed and pushed (`86602d2`, `6ee9215`). The
configuration-driven runner, workload interface, three synthetic workloads,
phase markers, Activity integration, output schemas, and validators are
implemented and pass. PM Sampling modes (`pm`, `both`) are rejected until
M0.4.

## Environment Check (2026-12-07)
- GPU: NVIDIA GB10, compute capability 12.1, 48 SMs (VERIFIED)
- Driver 580.178.04 (VERIFIED)
- CUDA 13.0 V13.0.88, CUPTI 2025.3.1 (VERIFIED)
- Nsight Systems 2025.3.2.474, Nsight Compute 2025.3.1.0 (VERIFIED)
- `RmProfilingAdminOnly: 1` unchanged; non-root counters remain blocked
- `sudo -n true` fails (password required); no password stored
- Docker 29.2.1 aarch64, user `zyx` in `docker` group; privileged image
  `nvcr.io/nvidia/k8s/dcgm-exporter:latest` is cached (VERIFIED)
- Counters therefore use the Phase 0 authorized privileged-container route

## Completed
- [x] M0.1 design and review infrastructure, committed/pushed (`73fa7f1`, `86602d2`)
- [x] M0.2 Activity recorder and four-scenario validation, committed/pushed (`6ee9215`)
- [x] Strict JSON config parser with duplicate-key and depth checks
- [x] Workload interface and compute/memory/tiny synthetic workloads
- [x] Config-driven runner with serial/concurrent streams
- [x] Phase markers `setup` through `cleanup` in `workload_phases.csv`
- [x] Activity integration with forced phase-boundary flush
- [x] Calibration with instrumentation active and ten probes
- [x] Six reference runs plus negative config tests: all PASS
- [x] `reports/phase1/harness_validation.md`

## In Progress
- [ ] M0.3 commit and push
- [ ] M0.4 PM Sampling integration (`pm`, `both`, root Docker route)
- [ ] M0.4 long-format PM CSV and boundary/validity labeling
- [ ] M0.5 four-configuration overhead matrix and final report

## Current Blockers
None for M0.3. M0.4 PM Sampling requires the authorized Docker root route
because host `sudo -n` is unavailable and `RmProfilingAdminOnly: 1` is
unchanged.

## Latest Milestone Commit
M0.2 at `6ee9215`, pushed and verified on `origin/phase1/operator-microbench`.

## Latest Push Status
`origin/phase1/operator-microbench` = `6ee9215`. M0.3 push pending.

## Key Harness Results
- `none` vs `activity` compute, 200 reps: 12.790 ms vs 15.829 ms
- Concurrent 2-stream compute, 400 reps: 16.149 ms, 2 stream IDs
- Memory 64 MiB, 2 streams, 100 reps: 74.041 ms
- Tiny 2000 reps: 6.383 ms
- Auto-calibration: 518 reps, 17.697 ms for a 15 ms target
- All runs: zero dropped Activity records; warm-up phase 3 and measurement
  phase 4 correctly separated
- Negative config tests: 7 expected exit-5 cases and non-empty output rejection

## Next Actions
1. Commit and push M0.3 (`phase1(harness): implement benchmark runner`).
2. Implement PM Sampling wrapper and `pm`/`both` modes (M0.4).
3. Run PM in the authorized Docker route and classify sample validity.
4. Run the 4-config × ≥10-run overhead matrix and write the final M0 report.
5. Do not start operator resource profiling or Phase 2 before P1-M0 acceptance.

## Last Updated
2026-12-07 (local)
