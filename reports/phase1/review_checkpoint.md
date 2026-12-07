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
- Codex Heartbeat #2 opened CR-M1-009 (P1, attention normalization),
  CR-M1-010 (P1, correctness tolerance), and CR-M1-011 (P2, stale interference
  open question). All three were accepted, corrected in design text, committed
  at `15ce776`, and pushed; no experiment was running, so none was paused.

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

- `docs/phase1/P1-M1-design.md` - exact attention scaling, deterministic
  correctness protocol, resolved interference question, metadata/profile fields.
- `docs/phase1/P1-M1-workload-matrix.md` - scaling identity and correctness
  command/tolerances per operator.
- `docs/phase1/P1-M1-validation.md` - correctness gate, attention identity gate
  V23, acceptance and failure handling.
- `reports/phase1/findings.md` - F1-0018 through F1-0025, H1-H6; F1-0022
  updated to the accepted `sm`/`mem` contamination rule.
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
- Read Codex Heartbeat #2 and CR-M1-009..011.
- Defined `softmax(QK^T/sqrt(head_dim))V`, FP32 QK alpha, required
  `score_scale`/`scale_stage` metadata, and the matching naive reference.
- Defined deterministic LCG inputs, test shapes, FP32 stage-accurate reference,
  per-case BF16 atol/rtol, finite checks, row-sum bound, forward/reverse
  reduction sensitivity, bit-identical repeats, command, and exit codes.
- Marked the contamination rule resolved and removed the stale SM-only question.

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
| CR-M1-009 attention normalization | P1 | **ACCEPTED** | Attention identity is now `softmax(QK^T/sqrt(D))V`; QK uses FP32 `alpha=1/sqrt(D)` in the epilogue. `score_scale` and `scale_stage=qk_gemm_alpha` are required config/metadata fields checked against `head_dim`, included in the profile identity, and used by the naive reference. No attention pilot ran. |
| CR-M1-010 correctness tolerance | P1 | **ACCEPTED** | Added design section 5.5: fixed LCG seeds/operand order/ranges, two GEMM cases, prefill/decode attention (causal if enabled), two MLP cases, stage-accurate FP32 reference, finite checks, BF16 atol/rtol table, row-sum bound, forward/reverse and three-repeat determinism checks, exact command and exit codes. `correctness.json` evidence is required. |
| CR-M1-011 stale interference question | P2 | **ACCEPTED** | Replaced open question 8 with a resolved statement referencing validation section 3.3. Normative rule is external PID `sm >=5%` or `mem >=5%`, device memory-utilization +10 pp, >1 GiB external change, or process start/stop; SM-only wording is superseded. F1-0022 updated for consistency. |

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
5. `docs/phase1/P1-M1-design.md` section 5.5 - objective correctness and
   numerical acceptance, including attention scaling.
6. `reports/phase1/findings.md` - F1-0018 through F1-0025, H1-H6.

## 12. Incomplete or Unverified

- No M1 implementation, correctness test, pilot, or formal matrix exists.
- No cuBLASLt algorithm stability result exists.
- No fused Attention library is installed; the unfused decision needs user
  confirmation or approval for a separate installation.
- The workload matrix planning durations are unverified hypotheses.
- Open questions 1-7 in `P1-M1-design.md` section 12 remain for Codex/user;
  question 8 is resolved.
- Design commit `00036d1`, review-correction commit `01f422f`, status closure
  `c08e03e`, and CR-M1-009..011 correction `15ce776` are pushed and verified.
  The latest correction changes design text only; no experiment ran.
- Re-review of the corrected design is pending; no design verdict is claimed.

## 13. Snapshot Metadata

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Base HEAD: `36ad8b4`
- HEAD: `15ce776` (`phase1(design): resolve attention identity and correctness review`)
- Working tree: this status-closure commit only; Phase 0 handoff files remain
  intentionally untracked
- Manifest: `reports/phase1/review_manifest.json`
- Verdict: **PENDING INDEPENDENT RE-REVIEW** (not PASS)

## 14. P1-M1 Implementation Checkpoint (2026-12-07)

### 14.1 What was implemented

- `src/phase1/workload/operator_workloads.cu`: cuBLASLt BF16 GEMM with FP32
  compute; unfused attention (batched QK cuBLAS, custom FP32 row-wise softmax,
  batched PV cuBLAS) with an exact FP32 QK alpha; MLP up-GEMM, SiLU, down-GEMM.
- Schema v2 config/metadata: config SHA-256, metric-list SHA-256, metric-file
  SHA-256, operator JSON, `operator_metadata.json`, stream handle to CUPTI ID
  mapping via `cuptiGetStreamId`, and `--check-config`.
- `tests/phase1/operator_correctness_main.cu`: deterministic LCG inputs,
  stage-accurate FP32 reference, BF16 RNE, per-case atol/rtol, finite checks,
  row-sum bounds, three bit-identical repeats.
- `scripts/phase1/generate_operator_configs.py`: 40 pilot configs
  (10 cells x 4 modes) plus `manifest.json` with per-config SHA-256.
- `scripts/phase1/run_operator_matrix.sh`: unique `run_id` and unique evidence
  directory per run, root Docker only for `pm`/`both`, per-run environment
  snapshots and interference monitor, preflight external-tenant gate,
  correctness gate, and no reuse of an existing evidence root.
- `scripts/phase1/monitor_interference.py`: 250 ms device and per-process
  observation. Own-run processes are excluded by the pmon-truncated prefix
  `benchmark_run`; the exclusion is documented in the script.
- `scripts/phase1/validate_operator_matrix.py`: V1-V23 gates, per-run
  `validation.json`, `aligned_trace.csv` for `both`, matrix summary, and a
  `rejected/` index that keeps rejected raw runs in place.
- `scripts/phase1/build_operator_profiles.py`: per-cell profiles with
  device-level PM window features, run-level medians/IQR/p95/CV/bootstrap CI,
  activity busy fraction, mode overhead, clock instability, and
  `low_kernel_resolution`.

### 14.2 Verification actually performed

| Check | Command | Result |
|---|---|---|
| Build | `cmake --build build -j --target benchmark_runner phase1_operator_correctness` | exit 0 |
| Correctness | `./build/tests/phase1/phase1_operator_correctness --json reports/phase1/correctness.json` | exit 0, `overall=PASS` |
| Config tests | `python3 tests/phase1/test_operator_configs.py build/src/phase1/runner/benchmark_runner` | 18/18 cases and 40/40 generated configs pass |
| Pilot plan | `run_operator_matrix.sh --stage pilot --dry-run` | 80 planned runs, exit 0 |
| Validator smoke | synthetic 2-row root built from Activity smoke runs | no crash; rejected gates reported honestly |
| Profiles smoke | `build_operator_profiles.py` on the same root | 2 profiles written |
| Preflight | `run_operator_matrix.sh --stage pilot` | exited 3 BLOCKED; no run launched |

The earlier Activity smoke tests (implementation-only, not performance
evidence) confirmed: GEMM = one cutlass BF16 kernel per repetition; attention =
QK + `bubblescope_attention_softmax_kernel` + PV (3 per repetition, all on the
mapped CUPTI stream); MLP = up GEMM + `bubblescope_silu_kernel` + down GEMM
(3 per repetition, all on the mapped CUPTI stream). These smoke outputs are
not part of the matrix evidence root and are not used for any performance
claim.

### 14.3 Frozen pilot plan and expected outputs

- 10 cells x 4 modes x 2 iterations = **80 runs**.
- Per-run expected files: `run_metadata.json`, `run_summary.json`,
  `workload_phases.csv`, `activity_trace.csv` (activity/both),
  `pm_sampling_trace.csv` (pm/both), `environment_pre.txt`,
  `environment_post.txt`, `interference_monitor.csv`, driver log capture, and
  a validator-written `validation.json`; `both` also yields
  `aligned_trace.csv`.
- Acceptance for the pilot: all 80 runs parse; every non-rejected run passes
  V1-V23; rejected runs stay in place and are indexed; PM runs have >=100 valid
  100 us windows with >=0.80 valid ratio; no sustained external tenant.
  A pilot duration outside 10-21 ms is recorded but not rejected, because the
  pilot is used to calibrate formal repetitions.

### 14.4 Actual pilot result

- Not launched. At 2026-12-07T09:35:50Z the external tenant check found
  `pid=3181766 name=VLLM::EngineCore sm=95` on both preflight samples. The
  driver exited 3 with `BLOCKED: external GPU tenant active; no performance run
  launched`.
- Evidence: `data/phase1/operator_matrix/pilot/20261207T093550Z/
  preflight_interference.txt`.
- The tenant was not killed, paused, or modified.

### 14.5 Known limitations / honest gaps

- No pilot or formal matrix exists yet; no performance conclusion is possible.
- The validator and profile builder have only been smoke-tested on
  implementation smoke runs, not on a complete pilot.
- PM remains device-level and window-level; no sample is attributed to one
  kernel. The aligned trace is a boundary/overlap descriptor, not a per-kernel
  metric split.
- No fused attention library is installed; the implementation is explicitly
  labeled `cublas_batched_unfused`.
- The low-grid Tiny baseline is expected to have low kernel-resolution PM
  alignment; that limitation will be recorded, not hidden.

## 15. Snapshot After Implementation Commit

- Timestamp: 2026-12-07 (Asia/Shanghai)
- Branch: `phase1/operator-microbench`
- Implementation HEAD: `dab0f5c`
  (`phase1(m1): implement operator workloads and correctness harness`)
- Remote: pushed `bf99f4d..dab0f5c`; re-verify with `git ls-remote`.
- Correctness: exit 0, `reports/phase1/correctness.json` `overall=PASS`.
- Config tests: 18/18 hand cases and 40/40 generated pilot configs pass.
- Pilot: **NOT RUN** - external `VLLM::EngineCore` pid 3181766 at 95% SM;
  preflight exit 3; evidence under
  `data/phase1/operator_matrix/pilot/20261207T093550Z/`.
- Working tree after this status closure: only the four intentionally
  untracked Phase 0 handoff files remain.
- Verdict: **IMPLEMENTATION PRESENT; EXPERIMENTS BLOCKED** - not PASS.

## 16. Pilot Attempt Aborted by External Tenant (2026-12-07T09:41-09:42Z)

- Preflight at 09:41:22Z: VLLM::EngineCore pid 3181766 sampled 0% SM five
  times; pilot allowed to start under the frozen rule.
- During the pilot the tenant resumed at 70-95% SM. The driver was stopped
  after 11 completed runs plus one interrupted run.
- Evidence root: `data/phase1/operator_matrix/pilot/20261207T094122Z/`.
- `--allow-partial` validation: **11 observed, 1 valid, 10 rejected**, all 10
  by `V18.interference` with the external pid/name recorded.
- This is **not a pilot**: 1/80 runs is valid, and no repetition calibration
  or formal decision may use it. Raw runs are retained.
- The session cannot stop another user's process. Only the owner (`liz`) or an
  administrator can free the GPU.
- Corrections made while inspecting the real run output:
  - root-Docker own-run process appears as `ld-linux-aarch6` in pmon and is now
    excluded from the external-tenant rule (F1-0030);
  - repo-relative run paths are resolved correctly by the validator (F1-0031).
