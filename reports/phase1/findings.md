# Phase 1 Findings Log

Format: `F1-NNNN | date | status | statement | evidence`.

Status values: VERIFIED, ASSUMPTION, RECOMMENDATION, LIMITATION, FAILED.

## F1-0001 | 2026-12-07 | VERIFIED

Phase 0 final state is `bfd3499` on `phase0/gb10-feasibility`, equal to
`origin/phase0/gb10-feasibility`. The only working-tree changes were untracked
handoff artifacts (`phase0_handoff_summary.md`, manifest, two handoff logs).
No Phase 0 result was modified or reset.

Evidence: `git status --short --untracked-files=all`, `git log --oneline -12`,
`git ls-remote origin refs/heads/phase0/gb10-feasibility`.

## F1-0002 | 2026-12-07 | VERIFIED

The DGX environment matches the Phase 0 baseline: GB10 CC 12.1, driver
580.178.04, CUDA 13.0 V13.0.88, Nsight Systems 2025.3.2.474, Nsight Compute
2025.3.1.0. `RmProfilingAdminOnly: 1` is unchanged.

Evidence: environment commands in `reports/phase1/command_history.log`.

## F1-0003 | 2026-12-07 | LIMITATION

Host `sudo -n true` fails because a password is required; no password is stored
or requested. Hardware-counter runs therefore use the Phase 0 authorized
privileged Docker route (`--privileged --gpus all`, host root read-only, repo at
`/work`). Docker 29.2.1 is available and the image
`nvcr.io/nvidia/k8s/dcgm-exporter:latest` is cached.

Evidence: `sudo -n true` exit 1; `docker info`; `docker images`.

## F1-0004 | 2026-12-07 | RECOMMENDATION

Reuse the verified Phase 0 CUPTI API order through Phase 1 wrapper classes
rather than modifying Phase 0 collectors. Phase 0 executables stay as the
regression reference; the wrappers add lifecycle, multi-stream execution, and
the unified output schema.

Evidence: `docs/phase1/infrastructure_architecture.md` section 3.

## F1-0005 | 2026-12-07 | LIMITATION

Carried Phase 0 constraints remain in force for Phase 1:

- PM Sampling is device-level; no per-kernel attribution under concurrency.
- GB10 has no `dram__*` PM metrics; L1TEX/LTS are cache-traffic signals only.
- `l1tex__t_sector_hit_rate.pct` and `gpc__cgas_active_realtime.avg` are always
  zero and are excluded from semantics.
- PM sample 0 may show a startup anomaly; boundary samples are not attributed.
- Nsight Compute counter collection is unusable in this environment.

Evidence: `reports/phase0/final_feasibility_report.md`,
`docs/phase1/metric_policy.md`.

## F1-0006 | 2026-12-07 | VERIFIED

M0.2 multi-stream Activity validation passes in all four scenarios in
`data/phase1/multistream/20261207T075858Z/`: two independent streams (A),
real overlap of 13.634 ms or 85.7% of the shorter kernel (B), event-ordered
non-overlap with a 2.88 µs gap (C), and stage 1→2→3 ordering per stream (D).
Kernel names, timestamps, durations, stream IDs, correlation IDs, grid/block,
phase attribution, and zero dropped records all validate.

Evidence: `data/phase1/multistream/20261207T075858Z/validation_summary.json`,
`reports/phase1/multistream_activity_validation.md`.

## F1-0007 | 2026-12-07 | VERIFIED

The first kernel launch after enabling Activity costs 1.51–1.79 ms of host
time, while subsequent launches cost 2.7–14.9 µs. Forced Activity flush costs
0.61–0.94 ms and CSV close about 0.05 ms. GPU idle in the same runs is 0 ns
(A, B), 2.88 µs (C), and 14.66 µs (D), so the reduced overlap in A is a host
launch-path effect, not GPU serialization.

Implication: the harness must enable instrumentation before a labelled
post-enable warm-up phase (excluded by `phase_id`), keep the measured enqueue
loop free of first-activation cost, and report teardown separately from
kernel phase duration and workload wall time.

Evidence: per-launch host timestamps in each scenario's `summary.json`;
`reports/phase1/multistream_activity_validation.md` section 4.3.
