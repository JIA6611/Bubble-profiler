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
