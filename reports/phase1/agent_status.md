# BubbleScope Phase 1 Status

## Project
BubbleScope - Phase 1, P1-M1 Operator Resource Characterization

## Repository
JIA6611/Bubble-profiler

## Current Branch
phase1/operator-microbench

## Current Milestone
P1-M1 - **DESIGN CORRECTED; AWAITING CODEX RE-REVIEW AND USER APPROVAL**

## Status
The four P1-M1 design documents are written. Codex Heartbeat #1 findings
CR-M1-001..008 and Heartbeat #2 findings CR-M1-009..011 have been accepted and
corrected in the documents. The attention identity now explicitly uses
`softmax(QK^T/sqrt(head_dim))V` with FP32 QK alpha, and correctness has an
objective deterministic protocol with per-case BF16 tolerances. No operator
workload has been implemented, no GPU experiment has run, and Phase 2 has not
been entered. The milestone is not declared PASS by Claude; it waits for
independent re-review and user approval.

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

## In Progress
- Wait for the next independent Codex heartbeat and user approval. No
  experiment is running. Heartbeat #1 opened CR-M1-001..008 (no P0) and
  Heartbeat #2 opened CR-M1-009..011 (P1/P1/P2); all eleven were addressed in
  the design text and are recorded in `review_checkpoint.md`.
- Codex's latest design gate is APPROVE WITH CHANGES, explicitly not approval
  to begin implementation. No schema/workload implementation or pilot may start
  until re-review.

## Current Blockers
None for the design milestone. For future execution:
- PM counters require the authorized privileged Docker route.
- No fused attention library is installed; M1 must use a clearly labeled
  unfused cuBLAS + custom softmax implementation unless the user approves an
  installation.
- Co-tenant GPU activity requires per-run monitoring and rejection rules.

## Latest Milestone Commit
P1-M1 design at `00036d1`; review corrections at `01f422f`; status closure at
`c08e03e`; CR-M1-009..011 corrections at `15ce776`
(`phase1(design): resolve attention identity and correctness review`). The
latest commit changes design and control text only.

## Latest Push Status
`origin/phase1/operator-microbench` = `15ce776`; verified with
`git ls-remote`.

## Next Actions
1. Independent Codex re-review of the corrected design, especially CR-M1-009
   and CR-M1-010.
2. User response to open questions 1-7 in `P1-M1-design.md` section 12.
3. Only after independent approval: implement schema v2, operator workloads,
   metadata, monitor, correctness test, and analysis; then run the pilot.
4. Correctness executable must exit 0 before any pilot or formal run.
5. Do not launch the formal matrix or enter Phase 2 before approval.

## Last Updated
2026-12-07 (local)
