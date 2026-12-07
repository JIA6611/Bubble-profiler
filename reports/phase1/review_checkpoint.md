# Phase 1 Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1) and
the Codex Heartbeat Reviewer.

## 1. Current Milestone and Task

- Milestone: **P1-M1 - Operator Resource Characterization (design stage)**
- Task: inspect the real code and docs, then write the experiment design,
  workload matrix, metric policy, and validation/acceptance protocol. No GPU
  experiments, no operator implementation, no Phase 2.
- Base commit: `36ad8b4` (P1-M0 complete)
- Branch: `phase1/operator-microbench`

## 2. Expected Results (declared before the work)

| Expected item | Expected evidence |
|---|---|
| Four design documents | `docs/phase1/P1-M1-{design,workload-matrix,metrics,validation}.md` |
| Operator coverage | Real GEMM, real Attention (prefill/decode), MLP, Memory, Tiny |
| Implementation identities | cuBLASLt GEMM; unfused cuBLAS+softmax Attention; two-GEMM+SiLU MLP; no false FlashAttention claim |
| Workload matrix | Shapes, dtype, layout, implementation, stream config, warm-up, repetitions, modes, run budget |
| Metrics | Ten-metric frozen set, derived features, device-level scope, no DRAM claim, no per-kernel PM attribution |
| Validation | Per-run gates, overhead, tenant/clock control, statistics, PASS/PARTIAL/BLOCKED definitions |
| Findings | New limitations/recommendations/hypotheses in `findings.md` |
| No experiment | No GPU matrix, no code changes to runner/workloads/collectors, no Phase 2 |
| Review state | Design waits for Codex and user; Claude does not declare PASS |

## 3. Acceptance Criteria for This Design Milestone

| ID | Criterion | Status |
|---|---|---|
| D1 | Four documents exist, are internally consistent, and answer the eight research questions | Provisional PASS (self-check) |
| D2 | GEMM/Attention/MLP are specified as real implementations, with no synthetic FMA substituted for GEMM | Provisional PASS |
| D3 | Attention is correctly labeled unfused because no fused library is installed | Provisional PASS |
| D4 | PM is device-level only; no per-kernel attribution; no DRAM bandwidth claim | Provisional PASS |
| D5 | Workload matrix has concrete shapes, dtype, implementation, warm-up, repetitions, modes, run budget | Provisional PASS |
| D6 | Validation defines gates, interference, statistics, acceptance, rerun/retention | Provisional PASS |
| D7 | No experiment was run and no Phase 2 work was started | Verified |
| D8 | Codex independent review and user approval | **PENDING** |

The design milestone is not final until D8. Claude's status is provisional.

## 4. Actual Results

- Created `docs/phase1/P1-M1-design.md`.
- Created `docs/phase1/P1-M1-workload-matrix.md`.
- Created `docs/phase1/P1-M1-metrics.md`.
- Created `docs/phase1/P1-M1-validation.md`.
- Appended F1-0018 through F1-0024 and hypotheses H1-H6 to
  `reports/phase1/findings.md`.
- No source/config/data file under `src/phase1`, `configs/phase1`, or
  `data/phase1` was modified.
- No GPU command was executed for M1; no operator matrix exists.
- No Phase 2, LMTracer, bubble-detector, or kernel-zoo work was started.

## 5. Files Created or Modified This Checkpoint

Created:

- `docs/phase1/P1-M1-design.md`
- `docs/phase1/P1-M1-workload-matrix.md`
- `docs/phase1/P1-M1-metrics.md`
- `docs/phase1/P1-M1-validation.md`

Modified:

- `reports/phase1/findings.md` - F1-0018 through F1-0024, H1-H6.
- `reports/phase1/agent_status.md`
- `reports/phase1/review_checkpoint.md`
- `reports/phase1/command_history.log`
- `reports/phase1/review_manifest.json`

## 6. Commands Run Since the Previous Checkpoint

- Read `reports/phase1/{agent_status.md,review_checkpoint.md,command_history.log,
  review_manifest.json,findings.md,final_p1_m0_report.md}` and
  `docs/phase1/benchmark_schema.md`.
- Read `scripts/phase1/update_review_manifest.py`.
- `grep`/`ls` inspection of `src/phase1/runner/benchmark_runner.cu`,
  `src/phase1/workload/synthetic_workloads.cu`, cuBLAS headers/libraries, and
  the frozen metric list.
- `python3` calculation of analytical FLOPs/footprints for the matrix.
- Wrote the design documents and status files.
- Regenerated `review_manifest.json`; commit and push at milestone end.

No CUDA program, benchmark, Docker counter run, or experiment was executed.

## 7. Build and Test Status

- No source change, so no build or test was required for this design milestone.
- Last verified state remains M0.5: build PASS; harness 6/6; config tests PASS;
  PM validation 5/5; matrix 166/168 valid, 12/12 cells >=10 valid.
- Those results are P1-M0 evidence, not P1-M1 evidence.

## 8. Experiments in Progress

None. No M1 experiment has started.

## 9. Known Blockers and Limitations

- Host `sudo -n` unavailable; PM counters require the authorized Docker route.
- `RmProfilingAdminOnly: 1` unchanged; no host configuration change.
- No cuDNN/PyTorch/transformers/flash-attn/vLLM/CUTLASS; Attention must be the
  unfused implementation described in the design.
- cuBLASLt heuristic stability on GB10 is unverified; the pilot must pin and
  verify `algo_id` or document a fallback.
- Planning durations and repetition counts are hypotheses; the pilot must
  measure them before the formal matrix.
- Shared GB10 co-tenancy requires the monitor/rejection protocol; no
  per-run tenant sampling existed in M0.5.
- PM cannot resolve per-kernel or per-stage attribution.

## 10. Codex Issues and Responses

No Codex ISSUE or BLOCKED message was received in this design window. If one
arrives, it will be recorded here with severity and one of ACCEPTED, REJECTED
WITH REASON, or DEFERRED, and dependent experiments will pause.

## 11. Review These First

1. `docs/phase1/P1-M1-design.md` - architecture, operator identities, schema
   v2, Phase 2 profile contract, open questions.
2. `docs/phase1/P1-M1-workload-matrix.md` - concrete shapes, expected
   composition, reps, run budget.
3. `docs/phase1/P1-M1-metrics.md` - device-level scope, exclusions, derived
   features, forbidden claims.
4. `docs/phase1/P1-M1-validation.md` - gates, interference, statistics,
   acceptance.
5. `reports/phase1/findings.md` - F1-0018 through F1-0024, H1-H6.

## 12. Incomplete or Unverified

- No M1 implementation, correctness test, pilot, or formal matrix exists.
- No cuBLASLt algorithm stability result exists.
- No fused Attention library is installed; the unfused decision needs user
  confirmation or approval for a separate installation.
- The workload matrix planning durations are unverified hypotheses.
- Open questions in `P1-M1-design.md` section 12 remain for Codex/user.
- The final design commit hash and push verification are recorded in the
  follow-up status commit and `command_history.log`.

## 13. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Base HEAD: `36ad8b4`
- Working tree: design docs and status updates pending commit
- Manifest: `reports/phase1/review_manifest.json`
- Verdict: **PENDING INDEPENDENT REVIEW** (not PASS)
