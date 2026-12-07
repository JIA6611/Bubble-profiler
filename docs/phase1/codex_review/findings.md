# P1-M1 Independent Findings

All entries are append-only. Findings remain open until new evidence explicitly
closes them.

## CR-M1-001 - P1 - Incorrect CUPTI stream-ID gate

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence:
  - `docs/phase1/P1-M1-metrics.md:90` says the baseline `stream_ids` must be
    `{0}`.
  - `docs/phase1/P1-M1-validation.md:133` and `:249` require stream `0`.
  - The validated single-stream trace
    `data/phase1/matrix/20261207T082349Z/compute/activity/run_00/activity_trace.csv`
    has one distinct CUPTI stream ID, `13`.
  - The validated multi-stream report shows IDs `13` and `14` in
    `data/phase1/multistream/20261207T075858Z/validation_summary.json:11-14`.
- Impact: implementing the written gate would reject valid one-stream runs or
  pressure the implementation to use the default stream, violating the intended
  executor design and possibly introducing synchronization behavior.
- Required fix: require exactly one stable CUPTI stream ID for the measurement,
  explicitly require it to differ from the default-stream ID when applicable,
  and record an application-stream-to-CUPTI-stream mapping or correlation
  evidence. Update the metric and acceptance text consistently.
- Rerun needed: no experiment has started. Re-review before the pilot.

## CR-M1-002 - P1 - Overlap derivation has the wrong sign and semantics

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence: `docs/phase1/P1-M1-metrics.md:91-92` defines
  `overlap_ns = union minus sum of kernel durations`. For two fully overlapping
  kernels of duration `D`, this yields `D - 2D = -D`, although overlap is `D`.
- Impact: negative or misnamed overlap values can invalidate or invert overlap
  interpretation. The one-stream baseline should not mask a formula that will
  be reused for concurrency work.
- Required fix: define interval union `U` and total kernel duration `S`; compute
  `overlap_ns = max(0, S - U)`, and separately compute
  `gap_ns = max(0, phase_span - U)`. Add synthetic interval tests.
- Rerun needed: none for the current design; required before accepting derived
  timeline metrics.

## CR-M1-003 - P1 - Frozen metric identity is not fully specified

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence:
  - `docs/phase1/P1-M1-metrics.md:44-46` and `:151` require the metric list and
    SHA256 to match the frozen set but do not define canonicalization or name
    the expected list hash.
  - The metric file SHA256 is
    `3a6e2c9c4138a9fbfe504cee34c51b71760b0eb5bb2f33ce762ef36fbdbfa9c8`.
  - Existing `run_metadata.json` instead records a canonical list hash of
    `c1f5af7e25ed553616c87591fe8d8be5d0d9454d9e4b02c65025fcd6809ccaa4`.
- Impact: independent validators can disagree about which hash is expected and
  accept a changed list under a stable metric-set label.
- Required fix: record both the metric-file SHA256 and the exact canonical
  metric-list SHA256 in the frozen matrix manifest/config. Specify ordering,
  encoding, separators, and hashing input.
- Rerun needed: no experiment has started.

## CR-M1-004 - P1 - Interference gate can miss bandwidth-pressure tenants

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence: `docs/phase1/P1-M1-validation.md:79-95` primarily rejects an
  external PID at `sm >= 5%` or a coarse 1 GiB memory-allocation change. It does
  not continuously sample external memory throughput. The design itself notes
  in `P1-M1-design.md:548-550` that the SM rule is unresolved.
- Impact: a memory-bound co-tenant can create less than 5% SM activity while
  materially perturbing Memory, MLP-decode, and Attention-decode cache/memory
  behavior and clocks. Such a run could be accepted as uncontaminated.
- Required fix: before the formal matrix, add a device memory-throughput or
  memory-pressure signal to the monitor, or conservatively reject any sustained
  external compute PID activity. Preserve the rule and thresholds in the
  pre-run checkpoint.
- Rerun needed: no current P1-M1 run.

## CR-M1-005 - P1 - Missing core PM values lack an explicit validity gate

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence:
  - `docs/phase1/P1-M1-validation.md:120-146` has no per-metric NaN/missing gate.
  - `docs/phase1/P1-M1-metrics.md:209-215` says a missing feature is not zero,
    but does not define rejection or minimum coverage.
  - Existing `src/phase1/runner/benchmark_runner.cu:793` serializes a missing
    value as `NaN`, while runner success depends on drops/overflow/PM status,
    not metric-value completeness at lines `:1096-1113`.
- Impact: a run with missing core metric values can be labeled valid and then
  silently omitted from selected statistics.
- Required fix: define per-core-metric coverage, NaN, and infinity gates; report
  counts per metric; reject a run if any required core metric fails the gate.
  Never coerce missing values to zero.
- Rerun needed: before the formal matrix.

## CR-M1-006 - P2 - `total_wall` is not process wall time

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence: `docs/phase1/P1-M1-metrics.md:120` labels `total_wall_ns` as process
  wall, but `src/phase1/runner/benchmark_runner.cu:1094` stops the timer before
  `write_phases_csv()`, `write_metadata()`, and `write_summary()` at
  `:1114-1116`.
- Impact: wall overhead ratios omit final serialization and cannot be described
  as end-to-end process cost.
- Required fix: either move the final timestamp to the end of output
  serialization or rename the field and add a truly end-to-end metric.
- Rerun needed: no current P1-M1 run; fix before overhead analysis.

## CR-M1-007 - P2 - Activity parse failures are not a run-level gate

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence:
  - `src/phase1/infrastructure/instrumentation/activity_recorder.cu:238-241`
    prints a parse error and stops decoding the buffer.
  - `ActivityRecorderStats` has no decode-error count, and runner failure
    selection at `benchmark_runner.cu:1096-1113` checks only dropped records.
- Impact: a truncated Activity trace may still report `status=OK`; composition
  checks may not catch every missing generic GEMM kernel.
- Required fix: count callback/decode errors in recorder stats, expose them in
  metadata/summary, and reject the run on any nonzero decode error.
- Rerun needed: before formal Activity evidence is accepted.

## CR-M1-008 - P2 - M1 control records are not yet updated

- Timestamp: 2026-12-07T17:15:50+0800
- Evidence: at snapshot time all four P1-M1 design documents were untracked, but
  `reports/phase1/agent_status.md`,
  `reports/phase1/review_checkpoint.md`, `review_manifest.json`,
  `command_history.log`, and `findings.md` still described P1-M0 and predated
  the M1 documents by about one hour.
- Impact: a heartbeat cannot distinguish an intentional design draft from
  abandoned or incomplete work using the execution-side controls alone.
- Required fix: update the status/checkpoint/manifest/history/findings records
  when the design milestone is actually complete, and state whether the four
  documents are final for review.
- Rerun needed: no.

## Resolution Audit - 2026-12-07T17:17:41+0800

- `CR-M1-001` through `CR-M1-007`: **provisionally addressed** in uncommitted
  working-tree text. Status remains open until a stable revision and consistent
  cross-document review confirm the fixes.
- `CR-M1-008`: **resolved** by commit
  `00036d102d9b835b7648be80f48702eb7fc9f03e`, which contains the four design
  documents and refreshed status/checkpoint/manifest/history/findings records.

## CR-M1-009 - P1 - Attention normalization is not specified

- Timestamp: 2026-12-07T17:17:41+0800
- Evidence:
  - `docs/phase1/P1-M1-design.md:213-220` defines QK, softmax, and PV but never
    scales the score matrix.
  - `docs/phase1/P1-M1-workload-matrix.md:98-108` likewise specifies no
    `1/sqrt(head_dim)` scale or equivalent normalization.
  - A search of both documents for `sqrt`, scale/scaling, alpha, or temperature
    found only the GEMM alpha fields, not attention normalization.
- Impact: standard scaled dot-product attention uses
  `softmax(QK^T / sqrt(head_dim))`. Omitting it changes softmax saturation,
  numerical behavior, score traffic patterns, and the stage resource mixture.
  The workload could therefore be an attention-shaped computation but not the
  declared real-attention baseline.
- Required fix: specify exact scaling (for example, QK `alpha =
  1/sqrt(head_dim)` with FP32 scale), make it part of operator identity and
  metadata, and include it in the naive reference/correctness test.
- Rerun needed: before any attention pilot or formal run.

## CR-M1-010 - P1 - Correctness acceptance has no numerical tolerance

- Timestamp: 2026-12-07T17:17:41+0800
- Evidence:
  - `docs/phase1/P1-M1-validation.md:39` requires small-case checks against a
    naive reference.
  - `docs/phase1/P1-M1-workload-matrix.md:91`, `:108`, and `:129` require
    correctness checks but specify no dtype-aware absolute/relative tolerance,
    reference precision, seed, test shapes, or finite-output requirement.
- Impact: "checked" has no objective pass/fail rule. A BF16/FP32 implementation
  could fail numerically or produce NaN/Inf while a reviewer lacks a defined
  threshold to reject it.
- Required fix: define test cases, deterministic inputs, FP32 reference
  procedure, `atol`/`rtol` per operator/dtype, finite-output checks, and
  reduction-order sensitivity. Record the exact command and expected exit code.
- Rerun needed: before implementation acceptance and before the pilot.

## CR-M1-011 - P2 - Interference open question is stale

- Timestamp: 2026-12-07T17:20:05+0800
- Evidence:
  - `docs/phase1/P1-M1-design.md:558-560` asks whether the rule should remain
    `external PID >=5% SM`.
  - `docs/phase1/P1-M1-validation.md:87-108` now accepts and defines both
    per-process `sm >=5% or mem >=5%` and a device memory-utilization rise of
    more than 10 percentage points.
- Impact: the design's open-question list no longer matches the normative
  validation protocol, leaving two different interference rules for readers
  and implementers.
- Required fix: update open question 8 or mark it resolved, referencing the
  accepted memory-pressure rule. Keep any remaining reviewer decision distinct
  from the already selected baseline rule.
- Rerun needed: no.

## Resolution Audit - 2026-12-07T17:20:05+0800

- `CR-M1-001` through `CR-M1-008`: **resolved** at commits `01f422f` and
  `c08e03e`. The corrections are committed and the remote branch matches HEAD.
- `CR-M1-009`: remains **open**.
- `CR-M1-010`: remains **open**.

## Resolution Audit - 2026-12-07T17:25:05+0800

- `CR-M1-009`: **resolved** at `15ce776`. Attention now has an exact scaled
  identity, FP32 QK alpha, required scale metadata, matching reference, and V23.
- `CR-M1-010`: **resolved** at `15ce776`. Correctness now has deterministic
  inputs, fixed test cases, stage-accurate FP32 reference, finite checks,
  per-element BF16 tolerances, row-sum bounds, reduction-order checks,
  bit-identical repeats, exact commands, and exits.
- `CR-M1-011`: **resolved** at `15ce776`. The stale SM-only question is
  replaced by the normative memory-aware contamination rule.
- No new finding was identified in Heartbeat #4.
- All design-stage findings `CR-M1-001` through `CR-M1-011` are now closed.
