# BubbleScope Phase 0 Status

## Project
BubbleScope

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase0/gb10-feasibility

## Current Milestone
M1 - Environment Inspection

## Status
IN_PROGRESS

## Completed
- [x] Remote repository checked (empty, public, no prior commits)
- [x] Local clone created at ~/projects/Bubble-profiler
- [x] Agent and research documentation scaffolded
- [x] M0 committed as f34ded671120a2d4f0e4a7fe6def288868bdcd49
- [x] M0 pushed: main and phase0/gb10-feasibility both on origin
- [x] Environment inventory script and environment.json generated

## In Progress
- [ ] M1 environment report commit and push

## Latest Findings
- GPU: NVIDIA GB10, compute capability 12.1, aarch64 SBSA, unified memory.
- Driver 580.178.04; CUDA 13.0 (V13.0.88); CUPTI 2025.3.1 (API 130001);
  Nsight Systems 2025.3.2; Nsight Compute 2025.3.1.
- CUPTI headers: /usr/local/cuda-13.0/targets/sbsa-linux/include (the legacy
  extras/CUPTI/include path does not exist on this install).
- `RmProfilingAdminOnly: 1` — performance-counter profiling may require privileges.
  Largest current risk for PM Sampling; must be tested, not assumed.
- Network: github.com DNS is misresolved (20.6.7.17, unreachable). origin uses
  ssh://git@ssh.github.com:443/JIA6611/Bubble-profiler.git.

## Current Blockers
- None yet. Profiling-permission risk is tracked; no experiment has been blocked so far.

## Latest Commit
f34ded671120a2d4f0e4a7fe6def288868bdcd49 — chore(init): bootstrap BubbleScope repository

## Latest Push Status
SUCCESS — origin/main and origin/phase0/gb10-feasibility at f34ded6 (verified with ls-remote).

## Next Actions
- Commit and push M1.
- Begin M2: GB10 metric capability inventory.

## Last Updated
2026-12-06 19:25 (local)
