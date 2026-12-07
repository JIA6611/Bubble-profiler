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
