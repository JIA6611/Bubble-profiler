# BubbleScope Phase 0 Status

## Project
BubbleScope

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase0/gb10-feasibility

## Current Milestone
M2 - GB10 Metric Capability Inventory

## Status
IN_PROGRESS (deliverables complete; commit pending)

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

## In Progress
- [ ] Commit M2 `phase0(metrics): document GB10 profiling capabilities` and push

## Latest Findings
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
c292f19bcecab8eca0e1c35507a16cb7f958293b — phase0(env): document GB10 and CUDA environment (M1)
M2 commit pending at the time of writing.

## Latest Push Status
SUCCESS through c292f19 (M1), verified on origin/phase0/gb10-feasibility.

## Next Actions
1. Commit and push M2.
2. Start M3 CUPTI Activity collector (not blocked by counter permissions).
3. Ask the user for a decision on the PM Sampling permission blocker before M4/M5.

## Last Updated
2026-12-06 19:26 (local)
