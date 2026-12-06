# BubbleScope Phase 0 Status

## Project
BubbleScope

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase0/gb10-feasibility

## Current Milestone
M4 - CUPTI PM Sampling Collector

## Status
IMPLEMENTED — RUNTIME BLOCKED (counter privileges); commit pending

## Completed
- [x] M0 repository bootstrap, committed f34ded6, pushed
- [x] M1 environment inspection, committed c292f19, pushed
- [x] Live Independent Review Protocol added to AGENTS.md (section 11.1)
- [x] `probe_device_support` built and run: all four profiler APIs SUPPORTED on GB20B
- [x] Official `pm_sampling` sample run: fails at availability fill with error 35
- [x] 1,496 base metrics enumerated host-side (`gb10_metric_inventory.csv/json`)
- [x] 184 derived metrics pass-surveyed (`metric_pass_results.csv`): 122 single-pass
- [x] Validated 10-metric single-pass set (`pm_sampling_metric_set_v1.txt`)
- [x] `gb10_metric_capability.md` written with VERIFIED/ASSUMPTION markers
- [x] Review checkpoint, manifest generator, and evidence logs in place
- [x] Controlled compute/memory/gap workload implemented (`src/phase0/workload`)
- [x] CUPTI Activity collector implemented and built for `sm_121`
- [x] Collection run: 10 kernels + 1 memset, 0 dropped records, 61.23 ms span
- [x] Trace validator passes; reproduction script tested at two configurations
- [x] `activity_validation.md` written with measured durations and limitations
- [x] PM Sampling collector implemented with full documented API sequence
- [x] Blocked run writes honest summary (status BLOCKED, no CSV, exit 3)
- [x] `pm_sampling_validation.md` written; unverified stages listed

## In Progress
- [ ] Commit and push M4 `phase0(pmsampling): implement CUPTI PM collector`

## Latest Findings
- PM Sampling collector reproduces the M2 blocker: availability fill error 35, no samples.
- PM stages after availability fill are implemented but unexecuted (unverified).
- CUPTI Activity works for the non-root user: 10 kernel records, 0 dropped, validator PASS.
- Compute kernel ~6.79 ms, memory kernel ~0.52 ms, GPU gap ~5.65 ms for a 5 ms host sleep.
- Activity timestamps are consistent with Unix-epoch ns; the exact CLOCK_REALTIME offset
  is unmeasured (M5 task). Host phase CSV currently uses CLOCK_MONOTONIC.
- Device support: RANGE_PROFILING, PC_SAMPLING, SASS_METRICS, PM_SAMPLING all SUPPORTED.
- Runtime PM Sampling is **blocked for the non-root user**:
  `cuptiPmSamplingGetCounterAvailability` size query OK (9,184 bytes), fill call returns
  `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` (35). `ncu --query-metrics` fails `ERR_NVGPUCTRPERM`.
  Correlated with `RmProfilingAdminOnly: 1`.
- Host-side enumeration works without privileges: 1,496 base metrics; 122 of 184 tested
  derived metrics build a 1-pass config image.
- No `dram__*` metrics on GB10; L1TEX/LTS are the memory proxies.
- SM + warp metrics cannot share a 1-pass config; Long Scoreboard and MIO Throttle stalls
  need 2 passes individually.

## Current Blockers
- **PM Sampling runtime (M4/M5):** requires a user decision — privileged run, changing
  `RmProfilingAdminOnly`, or accepting a documented PM-blocked Phase 0. No sudo or system
  change has been attempted.

## Latest Commit
2ececa80a72d60d98f4cd5777c45f83e8fbf2496 — phase0(activity): implement CUPTI Activity collector (M3)
M4 commit pending at the time of writing.

## Latest Push Status
SUCCESS — origin/phase0/gb10-feasibility at 2ececa8 (M3).

## Next Actions
1. Commit and push M4.
2. M5: measure CUPTI↔CLOCK_REALTIME offset; dual fusion remains blocked on counter access.
3. Obtain a user decision on the PM Sampling permission blocker before claiming fusion.

## Last Updated
2026-12-06 19:30 (local)
