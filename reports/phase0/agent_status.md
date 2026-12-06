# BubbleScope Phase 0 Status

## Project
BubbleScope

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase0/gb10-feasibility

## Current Milestone
M5 - Activity and PM Sampling Alignment — PARTIAL PASS (PM fusion blocked)

## Status
M5 IMPLEMENTED AND MEASURED (Activity↔host) — PM FUSION BLOCKED BY COUNTER
PRIVILEGES; commit pending

## Completed
- [x] M0 repository bootstrap, committed f34ded6, pushed
- [x] M1 environment inspection, committed c292f19, pushed
- [x] Live Independent Review Protocol added to AGENTS.md (section 11.1)
- [x] M2 metric capability, committed 5a8cfaa, pushed
- [x] `probe_device_support` built and run: all four profiler APIs SUPPORTED on GB20B
- [x] Official `pm_sampling` sample run: fails at availability fill with error 35
- [x] 1,496 base metrics enumerated host-side (`gb10_metric_inventory.csv/json`)
- [x] 184 derived metrics pass-surveyed (`metric_pass_results.csv`): 122 single-pass
- [x] Validated 10-metric single-pass set (`pm_sampling_metric_set_v1.txt`)
- [x] `gb10_metric_capability.md` written with VERIFIED/ASSUMPTION markers
- [x] Controlled compute/memory/gap workload implemented (`src/phase0/workload`)
- [x] M3 CUPTI Activity collector implemented, committed 2ececa8, pushed
- [x] M3 collection: 10 kernels + 1 memset, 0 dropped, 61.23 ms span; validator PASS
- [x] `activity_validation.md` written with measured durations and limitations
- [x] M4 PM Sampling collector implemented, committed ec8b4ff, pushed
- [x] Blocked PM run writes honest summary (status BLOCKED, no CSV, exit 3)
- [x] `pm_sampling_validation.md` written; unverified stages listed
- [x] M5 `clock_offset_probe` implemented and built; 2,000 samples measured
- [x] CUPTI↔CLOCK_REALTIME offset: median 0 ns, p05/p95 -8/+8 ns, MAD 8 ns
- [x] M5 `dual_collector` implemented: Activity + PM attempt in one process
- [x] Dual 10-rep run: 20 kernels, 0 dropped, PM blocked at availability fill
- [x] `analyze_alignment.py` joins Activity kernels to CLOCK_REALTIME host phases
- [x] `timestamp_alignment.md` written with measured pairings and BLOCKED fusion

## In Progress
- [ ] Commit and push M5 `phase0(alignment): validate Activity and PM Sampling fusion`

## Latest Findings
- CUPTI Activity timestamps are numerically on `CLOCK_REALTIME`: offset median 0 ns,
  p05/p95 ±8 ns over 2,000 bracketed samples; identity mapping needs no epoch correction.
- Activity↔host pairing: launch-to-kernel-start median 22.6 µs (p95 69.2 µs); kernel-end
  to host-return median 1.1 µs (p95 1.9 µs). These are scheduling latencies, not clock error.
- A process whose PM Sampling initialization fails at counter availability still collects
  valid Activity records (20 kernels, 0 dropped); failure isolation verified.
- PM Sampling never started: no PM samples, timestamp domain, sample latency, overflow
  behavior, or sample-to-kernel mapping could be measured.
- Activity works for the non-root user; PM Sampling is blocked by
  `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` (35) correlated with `RmProfilingAdminOnly: 1`.
- No `dram__*` metrics on GB10; 122 of 184 derived metrics build a 1-pass config.

## Current Blockers
- **PM Sampling runtime (M5 fusion, Task 7 PM overhead):** requires a user decision —
  privileged run, changing `RmProfilingAdminOnly`, or accepting a documented PM-blocked
  Phase 0. No sudo or system change has been attempted.
- No fused `aligned_trace.csv` will be produced until PM samples exist.

## Latest Commit
ec8b4ffc0a916e5576e13a52ba714dc3e2e5a885 — phase0(pmsampling): implement CUPTI PM collector (M4)
M5 commit pending at the time of writing.

## Latest Push Status
SUCCESS — origin/phase0/gb10-feasibility at ec8b4ff (M4).

## Next Actions
1. Commit and push M5 as an honest partial result.
2. M6 Task 6: deep profiling capability survey (PC Sampling / Range Profiling).
3. M6 Task 7: overhead evaluation for configurations that can run (none, Activity).
4. Obtain a user decision on the PM Sampling permission blocker before any fusion claim.

## Last Updated
2026-12-06 19:35 (local)
