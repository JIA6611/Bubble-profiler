# P1-M1 Experiment Cross-Validation

This file records checks of already available evidence. P1-M1 has not yet run
an operator experiment, so no operator statistic is claimed here.

## Snapshot 2026-12-07T17:15:50+0800

### Evidence identity

- Branch: `phase1/operator-microbench`
- HEAD: `36ad8b4c05a99d54be5cab2d37726158aa2f79d9`
- Worktree: tracked diff empty; P1-M1 design documents and Phase 0 handoff
  artifacts are untracked.
- P1-M1 design document SHA256 at snapshot:
  - `P1-M1-design.md`: `faf561c12b10e91f4b6ece50162eeee2f8948bf344a0fa457ab4360ae86f57d2`
  - `P1-M1-workload-matrix.md`: `fc607c4eaae7d2ec68a3fc79deaf0086287fee70254816bdf4444e3273f7577a`
  - `P1-M1-metrics.md`: `14bd661b8fb5f34298d056677582270bc973fbc3da8af2f410cc9501fd713de9`
  - `P1-M1-validation.md`: `598432a04e4e79e49890523ee0b9a1fed8588bf5792f3625d15166718adb75e0`

### Workload arithmetic

Independent calculations agree with the matrix:

- GEMM `2048^3`: `2*M*N*K = 17.1799 GFLOP`; BF16 A+B+C allocation is
  `24 MiB`.
- GEMM `4096^3`: `137.439 GFLOP`; allocation is `96 MiB`.
- GEMM `8192^3`: `1099.51 GFLOP`; allocation is `384 MiB`.
- Prefill attention `B=1,H=32,S=2048,D=128`, QK plus PV:
  `4*B*H*S^2*D = 68.72 GFLOP`.
- Decode attention `B=32,H=32,Sq=1,Sk=1024,D=128`, QK plus PV:
  `0.537 GFLOP`; BF16 K+V storage is `512 MiB`.
- MLP prefill `M=4096,H=4096,I=11008`: two projections total
  `738.73 GFLOP`; two BF16 weight matrices total `172 MiB`.

Conclusion: no arithmetic inconsistency was found in the proposed matrix.
These are planning calculations, not measured performance.

### Stream identity cross-check

The design requires a one-stream baseline. The existing validated trace at
`data/phase1/matrix/20261207T082349Z/compute/activity/run_00/activity_trace.csv`
contains one distinct CUPTI stream ID, `13`. The validated multi-stream evidence
uses CUPTI IDs `13` and `14` at
`data/phase1/multistream/20261207T075858Z/validation_summary.json:11-14` and
`:86-89`.

Conclusion: "one stream" must mean one stable non-default CUPTI stream and an
explicit mapping from the application-created stream handle, not literal CUPTI
ID `0`.

### Metric identity cross-check

- Frozen metric file SHA256:
  `3a6e2c9c4138a9fbfe504cee34c51b71760b0eb5bb2f33ce762ef36fbdbfa9c8`.
- Example canonical metric-list hash in
  `data/phase1/matrix/20261207T082349Z/compute/pm/run_00/run_metadata.json`:
  `c1f5af7e25ed553616c87591fe8d8be5d0d9454d9e4b02c65025fcd6809ccaa4`.

Conclusion: there are two legitimate but different hashes. P1-M1 must name the
canonicalization algorithm and the exact expected hash to compare; a generic
"matches frozen set" gate is not independently reproducible.

### Operator experiments

None discovered in this snapshot. There is therefore no median, p95, valid
sample count, overhead ratio, or activity composition result to recompute for
P1-M1.

## Revision Refresh 2026-12-07T17:17:41+0800

- New commit: `00036d102d9b835b7648be80f48702eb7fc9f03e`.
- Remote branch: equal to the new commit.
- Reflog: the design commit is the only new commit after `36ad8b4`.
- The design fix-up is not included in that commit and was still being written
  during this check; all modified design/control files are Preliminary Review.
- Provisional document corrections observed in the working tree:
  - single-stream validation now allows one stable non-zero CUPTI ID and
    requires handle mapping;
  - overlap uses `max(0, S - U)`;
  - both metric hashes and canonicalization are explicit;
  - sustained external memory pressure is included in contamination detection;
  - missing/NaN/Inf metrics and Activity decode errors are explicit gates;
  - runner wall time is distinguished from end-to-end process wall.
- Attention normalization remains unspecified in the current live text.
- Numerical correctness remains qualitative: no tolerance, test seed, or
  finite-output contract was found.
- Experiments: none.

## Stable Design Snapshot 2026-12-07T17:20:05+0800

- HEAD and remote: `c08e03e03397623aa376e4f9197e938ac4551fcb`.
- Commits inspected:
  - `00036d1` - initial P1-M1 design;
  - `01f422f` - accepted CR-M1-001 through CR-M1-008 corrections and reviewer
    records;
  - `c08e03e` - design-checkpoint status closure.
- Worktree: only the four known untracked Phase 0 handoff artifacts.
- P1-M1 documents and reviewer records are tracked and committed.
- Manifest state: `files_in_progress=[]`, `incomplete_logs=[]`; design
  documents complete.
- No P1-M1 source implementation, configuration, run directory, Activity/PM
  CSV, interference log, pilot, or matrix was found.
- No median, p95, valid-window count, overhead ratio, or Activity composition
  exists to recompute for P1-M1.
- Current design hashes:
  - `P1-M1-design.md`: `631d6f96361d979bc0b95a7756bbc7109270452cf6b9e478dfd2f2ffd2b36363`
  - `P1-M1-workload-matrix.md`: `a093581225ecfaad3b2a03a527ca9555c78c7459af8c1ab25f1d75004dfd6d58`
  - `P1-M1-metrics.md`: `f8f9e444b88c4ffa622c16c819f989fe7ca469b80f8ec515898fbd3e02d93491`
  - `P1-M1-validation.md`: `66de1f6ce90fce01d03d60fe0d63db09f6ac3e603a5ac93857fd343641d723bc`

## Design Gate Cross-Validation 2026-12-07T17:25:05+0800

- HEAD and remote: `bf99f4d3bf2651f2aeb852b3433fd329ef7512e9`.
- Corrective commits:
  - `15ce776` - resolves CR-M1-009 through CR-M1-011;
  - `bf99f4d` - final design status/control record.
- Attention independent check:
  - formula: `softmax(Q K^T / sqrt(head_dim)) V`;
  - scale stage: QK GEMM FP32 alpha;
  - `D=128`; expected `1.0f/sqrtf(128.0f)`;
  - FP32 decimal `0.0883883461356163`, hex `0x3db504f3`;
  - reference rounds scaled QK to BF16, computes max/sum in FP32, rounds
    probabilities to BF16, and accumulates PV in FP32.
- Correctness independent check:
  - deterministic LCG streams and operand order;
  - GEMM aligned and tail cases;
  - Attention prefill, decode tail, and optional causal case;
  - MLP prefill and decode/tail cases;
  - finite checks, stage checks, per-element BF16 tolerance, and softmax
    row-sum bound;
  - forward/reverse reference sensitivity plus three bit-identical GPU runs;
  - non-zero exit conditions and `correctness.json` evidence.
- Protocol consistency: the final contamination rule in the design, findings,
  metrics, and validation uses both `sm` and `mem` activity plus device
  memory-pressure evidence.
- Experiments: none. No operator metric can yet be recomputed.
- Design-gate conclusion: **APPROVE**. This validates the experiment plan only;
  it is not a performance-result verdict.

## Implementation Prerequisite Check 2026-12-07T17:30:05+0800

- The design remains at `bf99f4d`; implementation files are uncommitted and
  Preliminary Review.
- `reports/phase1/correctness.json` reports:
  - overall `PASS`;
  - exit code `0`;
  - seven expected cases;
  - deterministic repeats for every case;
  - zero non-finite values and zero tolerance violations.
- The Attention cases report zero stage/output difference against the declared
  staged reference; the largest softmax row-sum error is `0.00195312`, below
  the `0.02` bound.
- No operator experiment directory or Activity/PM output was found.
- Conclusion: the correctness prerequisite passed and no pilot was started in
  this snapshot.
