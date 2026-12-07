# P1-M1 Independent Review Heartbeat Log

All entries are append-only. Times use Asia/Shanghai unless stated otherwise.

## Heartbeat #1 - 2026-12-07T17:15:50+0800

- Status: **WATCH**
- Checked revision: `phase1/operator-microbench`, HEAD
  `36ad8b4c05a99d54be5cab2d37726158aa2f79d9`.
- Working tree: four new untracked P1-M1 design documents plus the four
  unresolved Phase 0 handoff artifacts; tracked diff is empty.
- Files inspected:
  - `docs/phase1/P1-M1-design.md`
  - `docs/phase1/P1-M1-workload-matrix.md`
  - `docs/phase1/P1-M1-metrics.md`
  - `docs/phase1/P1-M1-validation.md`
  - `reports/phase1/agent_status.md`
  - `reports/phase1/review_checkpoint.md`
  - `reports/phase1/review_manifest.json`
  - `reports/phase1/command_history.log`
  - `reports/phase1/findings.md`
  - current runner, workload interface, and Activity recorder
  - existing validated Activity/PM evidence used for cross-checking
- New changes: the four P1-M1 design documents are actively landing and are
  marked **Preliminary Review** at this snapshot.
- Experiments discovered: none for P1-M1. No source, config, pilot, or formal
  matrix had yet been created.
- Independent checks:
  - Recalculated GEMM, attention, and MLP analytical work and allocation
    footprints in the workload matrix; the listed arithmetic is consistent.
  - Verified the existing single-stream CUPTI trace uses one stream ID, but that
    ID is `13`, not `0`.
  - Compared the two distinct metric hashes currently in use: the metric file
    SHA256 is `3a6e2c9c...`, while `run_metadata.json` records a canonical list
    hash of `c1f5af7e...`.
  - Confirmed the existing runner computes `total_wall_ns` before writing the
    phase, metadata, and summary files.
- New findings: `CR-M1-001` through `CR-M1-006` in `findings.md`.
- Required action: resolve the P1 protocol issues before implementing the
  validator or starting the pilot. No P0 condition was found.
- Next heartbeat: inspect whether the design documents stabilize, whether the
  status/checkpoint/manifest/history files are updated, and whether any source
  or configuration implementation begins.

## Heartbeat #2 - 2026-12-07T17:17:41+0800 (event-driven)

- Status: **WATCH**
- Checked revision: `phase1/operator-microbench`, HEAD
  `00036d102d9b835b7648be80f48702eb7fc9f03e`; four design documents and
  control records were committed at that revision.
- Working tree: the design fix-up is still active. `P1-M1-design.md`,
  `P1-M1-metrics.md`, `P1-M1-validation.md`, and the status/checkpoint/history
  records are modified but uncommitted. The changes are **Preliminary Review**.
- Files inspected: refreshed control records and live diffs for all modified
  P1-M1 design documents; Git reflog, commit contents, remote head, and current
  hashes.
- New changes:
  - `00036d1` was committed and pushed.
  - The working tree provisionally replaces the literal stream-0 gate with one
    stable CUPTI stream ID and a handle mapping.
  - It corrects the overlap formula, binds both metric hashes with an explicit
    canonicalization, adds memory-pressure interference checks, adds
    NaN/Inf/completeness and Activity decode-error gates, and clarifies that
    `total_wall_ns` is not end-to-end process wall.
- Experiments discovered: none. No P1-M1 source implementation, config, pilot,
  Docker counter run, or formal GPU run exists.
- Independent checks:
  - Reflog confirms `00036d1` is the only new commit; remote branch equals it.
  - `CR-M1-001` through `CR-M1-007` are provisionally addressed by live working
    tree text, but none is closed until the revision stabilizes and is
    re-checked.
  - `CR-M1-008` is resolved: the four design documents and five control files
    were committed with consistent M1 status.
  - Current attention documentation still contains no `1/sqrt(head_dim)`
    score scaling or an equivalent recorded attention normalization.
- New findings: `CR-M1-009` and `CR-M1-010` in `findings.md`.
- Required action: add and test the attention normalization, define objective
  numerical tolerances for all operator correctness tests, then commit and
  request a stable design-gate review.
- Next heartbeat: recheck whether the fix-up is committed, whether all four
  documents agree, and whether any implementation or experiment has started.

## Heartbeat #3 - 2026-12-07T17:20:05+0800

- Status: **WATCH**
- Checked revision: `phase1/operator-microbench`, HEAD
  `c08e03e03397623aa376e4f9197e938ac4551fcb`, equal to the remote branch.
- Working tree: clean except the four known untracked Phase 0 handoff files.
  No M1 source, config, data, or log file is in progress.
- Files inspected:
  - the five required Phase 1 status/checkpoint/manifest/history/findings files;
  - all four P1-M1 design documents and the reviewer records;
  - Git status, commit chain, remote head, and recent-file timestamps;
  - exact Attention and correctness sections in the design, matrix, and
    validation protocol.
- New changes:
  - `01f422f` committed the accepted corrections for `CR-M1-001` through
    `CR-M1-007` and committed the reviewer records unchanged.
  - `c08e03e` finalized the design checkpoint and was pushed.
  - No implementation, pilot, raw operator CSV, run metadata, or final report
    was created.
- Experiments discovered: none. No GPU experiment is running.
- Independent checks:
  - Confirmed HEAD equals `origin/phase1/operator-microbench`.
  - Confirmed `files_in_progress` and `incomplete_logs` are empty in the review
    manifest.
  - Confirmed the corrected stream-ID, interval, metric-identity,
    interference, finite-value, wall-time, and Activity-decode gates are
    present.
  - `CR-M1-001` through `CR-M1-008` are now resolved in committed documents.
  - `CR-M1-009` and `CR-M1-010` remain open: the current Attention text still
    omits score scaling, and correctness still has no objective numerical
    tolerance.
  - The design's open-question 8 at `P1-M1-design.md:558-560` still describes
    only the older SM threshold despite the accepted memory-pressure rule in
    `P1-M1-validation.md`.
- New findings: `CR-M1-011` (P2, stale interference open question). No new
  scientific P0/P1 finding was added beyond the still-open `CR-M1-009` and
  `CR-M1-010`.
- Required action: add `softmax(QK^T / sqrt(head_dim))` or an equivalent exact
  normalization, define test inputs and `atol`/`rtol`/finite-output gates,
  reconcile open-question 8, then commit for the design approval check.
- Next heartbeat: recheck those three items and monitor whether source,
  configuration, or GPU evidence begins.

## Heartbeat #4 - 2026-12-07T17:25:05+0800

- Status: **VERIFIED** for the P1-M1 design gate only.
- Checked revision: `phase1/operator-microbench`, HEAD
  `bf99f4d3bf2651f2aeb852b3433fd329ef7512e9`, equal to the remote branch.
- Working tree: clean except the four known untracked Phase 0 handoff files.
  No P1-M1 source, config, data, or experiment file is in progress.
- Files inspected:
  - all five required status/checkpoint/manifest/history/findings records;
  - all four P1-M1 design documents;
  - the corrected Attention identity, numerical correctness protocol, schema,
    profile metadata, acceptance gates, and workload matrix;
  - commit/remote identity and recent source/config/data changes.
- New changes:
  - `15ce776` resolves `CR-M1-009`, `CR-M1-010`, and `CR-M1-011`.
  - `bf99f4d` records the correction commit in the status/control files and is
    pushed.
  - No operator implementation or GPU experiment was started.
- Experiments discovered: none. No run directory, raw operator CSV, pilot, or
  formal matrix exists.
- Independent checks:
  - Verified the Attention identity is exactly
    `softmax(Q K^T / sqrt(head_dim)) V`.
  - Verified FP32 QK alpha, `score_scale`, `scale_stage`, stage rounding,
    metadata validation, and the naive-reference procedure agree.
  - For `D=128`, independently confirmed the FP32 scale is
    `0.0883883461356163` (`0x3db504f3`).
  - Verified correctness defines deterministic LCG inputs, aligned/tail GEMM,
    prefill/decode/causal Attention, prefill/decode MLP, finite checks,
    per-stage Attention checks, BF16 `atol`/`rtol`, row-sum bounds,
    reduction-order sensitivity, bit-identical repeats, commands, and exits.
  - Verified the interference rule is consistent across design, findings, and
    validation.
  - Reconfirmed that no forbidden Phase 2, LMTracer, real-model, or detector
    work was started.
- New findings: none.
- Required action: design milestone may proceed to user acceptance. Before any
  pilot, implement the frozen schema/configs, operator workloads, metadata,
  correctness executable, validator, and interference monitor; require
  `phase1_operator_correctness` exit 0 as a hard gate.
- Next heartbeat: inspect the first implementation changes, configuration
  freeze, test scaffolding, and whether anyone attempts a GPU pilot before the
  correctness gate passes.

## Heartbeat #5 - 2026-12-07T17:30:05+0800

- Status: **CLEAR** (implementation remains within the approved sequence).
- Checked revision: `phase1/operator-microbench`, HEAD
  `bf99f4d3bf2651f2aeb852b3433fd329ef7512e9`.
- Working tree: implementation is active. New `operator_workloads.cu`,
  workload interface/CMake changes, and correctness-test sources are
  uncommitted; they are marked **Preliminary Review**.
- New execution evidence:
  - `phase1_operator_correctness` built and ran.
  - `reports/phase1/correctness.json` reports overall PASS, exit 0, and seven
    deterministic cases (`gemm_aligned`, `gemm_tail`, `attn_prefill`,
    `attn_decode`, `attn_causal`, `mlp_prefill`, `mlp_decode`) with zero
    non-finite values and zero tolerance violations.
- Conformance check:
  - no `data/phase1` operator run directory, run metadata, Activity trace, or PM
    trace was created;
  - no pilot or formal matrix command appears in command history;
  - no out-of-scope Phase 2, real-model, LMTracer, or detector work was found.
- Finding: none. The observed build and correctness run are required
  prerequisites and did not cross the GPU-experiment boundary.
- Required action: none; continue implementation/config validation, then freeze
  the pilot checkpoint before any operator GPU run.
- Next heartbeat: check for configuration freeze, v2 config tests, driver and
  monitor completion, and any premature pilot start.
