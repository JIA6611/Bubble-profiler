# BubbleScope Phase 1 Status

## Project
BubbleScope - Phase 1, P1-M1 Operator Resource Characterization

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase1/operator-microbench

## Current Milestone
P1-M1 - **PILOT ABORTED; EXTERNAL VLLM TENANT STILL ACTIVE**

## Status
The design gate received Codex `APPROVE` at 2026-12-07T17:25:05+0800
(commit `bf99f4d`) and the user directed implementation to proceed without
another Codex gate. Schema v2, cuBLASLt GEMM, unfused attention, MLP, the
correctness executable, v2 config tests, the operator run driver, interference
monitor, matrix validator, profile builder, and 40 pilot configs are
implemented. The correctness executable exits 0 and `reports/phase1/
correctness.json` records `overall=PASS, exit_code=0`. All 18 negative/positive
config cases and all 40 generated pilot configs pass `--check-config`.

The external `VLLM::EngineCore` process (pid 3181766, user `liz`) is still
active. A first preflight at 2026-12-07T09:35:50Z exited 3 BLOCKED at 95% SM.
A later check saw 0% for five samples, so the pilot started at 09:41:22Z; the
tenant resumed at 70-95% within two minutes and the driver was stopped after
11 completed runs plus one interrupted run. `--allow-partial` validation
reports 11 observed, 1 valid, 10 rejected by `V18.interference`. The partial
matrix is retained only as contamination evidence and is **not** a pilot.

The tenant cannot be stopped by this session: it belongs to another user, and
killing or reprioritizing it is prohibited. No valid pilot/formal performance
matrix exists, and Phase 2 has not been entered. The milestone is not declared
PASS by Claude.

## Environment Check (2026-12-07)
- GPU: NVIDIA GB10, compute capability 12.1, 48 SMs (VERIFIED)
- Driver 580.178.04 (VERIFIED)
- CUDA 13.0 V13.0.88, CUPTI 2025.3.1 (VERIFIED)
- cuBLAS / cuBLASLt 13.1.1.3 installed (VERIFIED)
- No cuDNN, PyTorch, transformers, flash-attn, vLLM, or CUTLASS (VERIFIED)
- `RmProfilingAdminOnly: 1` unchanged; counters require authorized Docker root
- Host `sudo -n` unavailable; no password stored
- Nsight Compute remains unusable
- Shared GB10; a co-tenant vLLM was observed during M0.5

## Completed for P1-M1 Design
- [x] Inspected actual Phase 1 code and docs, not only the final report
- [x] `docs/phase1/P1-M1-design.md` - experiment architecture, operator
      designs, schema v2 proposal, Phase 2 profile structure
- [x] `docs/phase1/P1-M1-workload-matrix.md` - 10 primary configs, shapes,
      dtype, implementation, warm-up, repetitions, modes, run budget
- [x] `docs/phase1/P1-M1-metrics.md` - metric table, derived features,
      attribution rules, confidence tiers, forbidden claims
- [x] `docs/phase1/P1-M1-validation.md` - validity gates, interference
      control, statistics, acceptance criteria
- [x] `reports/phase1/findings.md` - F1-0018 through F1-0025 and H1-H6
- [x] Status, checkpoint, manifest, and command-history updates
- [x] CR-M1-009 attention scaling: exact formula, FP32 QK alpha, required
      `score_scale`/`scale_stage` metadata, matching naive reference
- [x] CR-M1-010 correctness contract: deterministic inputs, test cases, FP32
      stage-accurate reference, BF16 atol/rtol, finite checks, reduction-order
      and repeat determinism, exact command and exit codes
- [x] CR-M1-011 stale interference question resolved to the accepted
      `sm >=5% or mem >=5%` plus device-memory-pressure rule

## Heartbeat / Independent Review Compliance
- Milestone start status is recorded in this file.
- No experiment has started. Before any experiment, the full configs, unique
  run-ID scheme, expected outputs, and acceptance criteria will be written to
  `review_checkpoint.md`.
- Raw data will be saved before summaries; rejected runs will be retained.
- Each run will have a unique run_id and a unique evidence path.
- Commands, environment, config hashes, start/end times will be logged.
- No Codex record will be deleted or overwritten.
- If a Codex ISSUE/BLOCKED is received, dependent experiments pause until it is
  analyzed and answered with ACCEPTED, REJECTED WITH REASON, or DEFERRED.
- No P1-M1 verdict will be declared without independent review.

## Completed for P1-M1 Implementation
- [x] `src/phase1/workload/operator_workloads.cu` - cuBLASLt GEMM, unfused
      QK/softmax/PV attention with FP32 QK alpha, SiLU MLP, operator metadata
- [x] `tests/phase1/operator_correctness_main.cu` - deterministic correctness,
      stage-accurate FP32 reference; exit 0, `overall=PASS`
- [x] Schema v2 config/metadata, config SHA, metric-set SHA, CUPTI stream map
- [x] `tests/phase1/test_operator_configs.py` - 18 hand cases + 40 generated
      configs, all pass
- [x] `scripts/phase1/generate_operator_configs.py` - 40 pilot configs
- [x] `scripts/phase1/run_operator_matrix.sh` - unique run IDs/paths, root
      Docker only for pm/both, preflight contamination gate, monitor per run
- [x] `scripts/phase1/monitor_interference.py` - device/process observation
- [x] `scripts/phase1/validate_operator_matrix.py` - V1-V23 gates, per-run
      `validation.json`, aligned trace, rejected index
- [x] `scripts/phase1/build_operator_profiles.py` - per-cell profiles
- [x] Dry run confirms 80-run pilot plan; validator/profile builder smoke-tested

## In Progress
- Wait until the external tenant exits or is stopped by its owner. Do not
  start another pilot while it is active; the 09:41:22Z partial matrix is not
  usable as a pilot.
- After a clean preflight, run the full 80-run pilot, validate, freeze formal
  repetitions and algorithms, and report the pilot checkpoint.

## Current Blockers
- **BLOCKED (pilot/formal)**: external `VLLM::EngineCore` pid 3181766 (user
  `liz`, ~65 GB reserved, 134% CPU) fluctuates between 0% and 95% SM. It
  resumed during the pilot and invalidated 10 of 11 runs. This session has no
  authority to stop or deprioritize another user's process, and the rules
  prohibit doing so.
- PM counters require the authorized privileged Docker route.
- No fused attention library is installed; M1 uses the labeled unfused
  cuBLAS + custom softmax implementation.
- Co-tenant GPU activity requires per-run monitoring and rejection rules.

## Latest Milestone Commit
P1-M1 implementation at `dab0f5c`
(`phase1(m1): implement operator workloads and correctness harness`). It adds
the operator workloads, correctness harness, schema v2 metadata, 40 pilot
configs, driver, monitor, validator, profile builder, and the BLOCKED pilot
preflight record. No performance run occurred.

## Latest Push Status
`origin/phase1/operator-microbench` = `dab0f5c`; push succeeded and will be
re-verified with `git ls-remote`.

## Next Actions
1. Commit and push the monitor/validator corrections and the aborted-pilot
   evidence record.
2. Wait for `VLLM::EngineCore` pid 3181766 to exit; the owner must stop it.
3. Re-run the preflight and then the full 80-run pilot; validate all 80 runs.
4. Freeze formal repetitions and any pinned algorithms; update the checkpoint.
5. Run the 480-run formal matrix, validate, and build profiles. Do not enter
   Phase 2.

## Last Updated
2026-12-07 (local) - pilot aborted when external tenant resumed; corrections
committed; no valid pilot exists
