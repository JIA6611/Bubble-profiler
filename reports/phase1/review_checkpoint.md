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
- Design milestone committed at `00036d1` and pushed to
  `origin/phase1/operator-microbench`; remote head verified by `git ls-remote`.
- Codex Heartbeat #1 reviewed the preliminary design and opened CR-M1-001
  through CR-M1-008 (no P0). All eight were addressed in the design text; no
  experiment was running, so no experiment was paused.
- The Codex review records under `docs/phase1/codex_review/` are committed
  unchanged; they are not edited or deleted.
- Review corrections committed at `01f422f` and pushed; remote head verified.

## 5. Files Created or Modified This Checkpoint

Created:

- `docs/phase1/P1-M1-design.md`
- `docs/phase1/P1-M1-workload-matrix.md`
- `docs/phase1/P1-M1-metrics.md`
- `docs/phase1/P1-M1-validation.md`
- `docs/phase1/codex_review/{heartbeat_log,findings,milestone_verdicts,
  experiment_cross_validation}.md` (created by the independent reviewer,
  committed unchanged)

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
- Regenerated `review_manifest.json`; committed and pushed `00036d1`.
- Read Codex Heartbeat #1 and findings CR-M1-001..008.
- Verified the metric-file SHA256 and canonical metric-list SHA256 independently.
- Corrected stream-ID, overlap, metric-identity, interference, missing-value,
  wall-time, Activity-decode, and control-record text; added no GPU work.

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

Heartbeat #1 (2026-12-07T17:15:50+0800) status WATCH, no P0. All findings are
answered below. No experiment was running; dependent experiments were already
not started.

| Issue | Sev | Response | Action and evidence |
|---|---|---|---|
| CR-M1-001 stream-ID gate | P1 | **ACCEPTED** | Replaced literal stream `0` with one stable CUPTI stream ID plus handle mapping; the ID need not be `0` (M0 uses `13`). Updated metrics, V7, A6, matrix contract. |
| CR-M1-002 overlap formula | P1 | **ACCEPTED** | Defined `overlap_ns = max(0, S-U)` and `gap_ns = max(0, P-U)`; added synthetic disjoint/touching/overlap/gap tests. |
| CR-M1-003 metric identity | P1 | **ACCEPTED** | Added both exact hashes and full canonicalization: file `3a6e2c9c...`, canonical `c1f5af7e...`; V12 updated. Independently recomputed both. |
| CR-M1-004 bandwidth tenant | P1 | **ACCEPTED** | Added per-process `mem >= 5%` and device `utilization.memory` +10 pp rules; conservative rejection of sustained external memory activity. |
| CR-M1-005 missing core values | P1 | **ACCEPTED** | Added V21: 100% finite coverage of required metrics, no NaN/Inf, zero-elapsed <=5%, per-metric counts; no coercion to zero. |
| CR-M1-006 total_wall | P2 | **ACCEPTED** | Relabeled as runner-measured, excluding final serialization; added driver `process_wall_ns`; V22. |
| CR-M1-007 Activity parse gate | P2 | **ACCEPTED** | Added decode/callback error count requirement and zero-error gate to design/V6; implementation will expose it in stats/metadata. |
| CR-M1-008 stale controls | P2 | **ACCEPTED** | Status, checkpoint, manifest, history, and findings are updated; design is committed and declared final for review. Snapshot predated completion. |

All responses are design corrections; none required a GPU rerun because no M1
experiment has started. Status remains WATCH/PENDING until the next independent
heartbeat.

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
- Design commit `00036d1` and review-correction commit `01f422f` are pushed
  and verified. The correction changes design text only; no experiment ran.
- Re-review of the corrected design is pending; no design verdict is claimed.

## 13. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Base HEAD: `36ad8b4`
- HEAD: `01f422f`; design `00036d1` plus review corrections `01f422f`
- Working tree: this status-closure commit only; Phase 0 handoff files remain
  intentionally untracked
- Manifest: `reports/phase1/review_manifest.json`
- Verdict: **PENDING INDEPENDENT RE-REVIEW** (not PASS)
