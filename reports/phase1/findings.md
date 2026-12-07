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
- `l1tex__t_sector_hit_rate.pct` and `gpc__cgas_active_realtime.avg` are
  excluded from semantics; M0.5 later found the l1tex metric nonzero for the
  memory workload (see F1-0017).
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

## F1-0008 | 2026-12-07 | VERIFIED

CUPTI Activity buffers are decoded and written when delivered, not when the
kernel executes. A `phase_id` captured at buffer-completion time therefore
labels every record with the phase current at the final flush. The first
harness implementation assigned all 201 records (including the post-enable
warm-up) to the measurement phase.

Fix and verification: force `cuptiActivityFlushAll(FORCED)` at the
warm-up/measurement boundary while the warm-up phase id is current, then switch
the recorder phase. All harness runs now show warm-up rows at phase 3 and
measurement rows only at phase 4.

Evidence: `reports/phase1/harness_validation.md` section 1.1;
`data/phase1/harness_runs/20261207T080434Z/*/activity_trace.csv`.

## F1-0009 | 2026-12-07 | VERIFIED

Automatic repetition calibration must run with the recorder in its final
state. A single pre-enable probe measured 2.33 ms per launch and produced 6
repetitions for a 15 ms target (actual 4.62 ms). Ten probes measured 48 µs per
launch but still omitted Activity cost, producing 312 repetitions and 24.4 ms.
Calibration with Activity enabled, ten probes, and in-band per-launch
accounting produced 518 repetitions and 17.7 ms for the 15 ms target.

Evidence: runner logs and `run_summary.json` under
`data/phase1/harness_runs/20261207T080434Z/compute_auto_calibration/`.

## F1-0010 | 2026-12-07 | VERIFIED

CUPTI rejects a second `cuptiPmSamplingStart` on a sampler object that has
already been started and stopped (`CUPTI_ERROR_UNKNOWN`, 999), even after
`cuptiPmSamplingCounterDataImageInitialize` was called again. A sampler must be
disabled, host-deinitialized, and profiler-deinitialized, then recreated.

Implementation: PM setup is split into a calibration sampler, a fresh
verification sampler, and a fresh measurement sampler. Each is initialized in
the warm-up phase; the calibration and verification collections are discarded.
The measurement sampler starts immediately before the measurement marker.

Evidence: first attempt log `pm: start failed: cuptiPmSamplingStart:
CUPTI_ERROR_UNKNOWN (999)`; successful three-sampler runs under
`data/phase1/pm_validation/20261207T081632Z/root/`.

## F1-0011 | 2026-12-07 | VERIFIED

PM Sampling materially changes kernel execution time on GB10 and GPU timing is
transient-dominated after short probes. A 15 ms target calibrated without PM
produced a 32.1 ms measurement; short pilot batches also produced 2.5-7.2 ms
phases because the pilot sampled a different clock/wake-up state than the
measurement. Sustained calibration batches at the target duration, run with PM
active, plus a verification batch under a fresh sampler produced measurements
of 10.6-12.4 ms in the final run set.

PM start costs 1.3-1.4 ms, stop 2.4-2.5 ms, decode 2.7-2.9 ms, and CSV write
0.9-1.0 ms. Start is placed immediately before the measurement marker and stop
after its end, so these costs are reported separately and do not inflate the
measurement phase.

Evidence: `run_summary.json` timings under
`data/phase1/pm_validation/20261207T081632Z/root/`; calibration and
verification lines in each run's `logs/runner.log`.

## F1-0012 | 2026-12-07 | VERIFIED

Phase 1 reproduces the Phase 0 PM startup anomaly more strongly: sample 0
carried an evaluation window of 291,098,302,683,545 ns (about 291,098 seconds)
ending just before the measurement start, while samples 1..N had ~100,000 ns
windows. Its evaluated metric values are therefore meaningless. The runner
retains sample 0 raw, labels it `startup_anomaly`, and excludes it from valid
statistics. In the final run set each privileged run had exactly one startup
sample, two boundary samples, and five outside samples.

Evidence: `pm_sampling_trace.csv` sample 0 in
`data/phase1/pm_validation/20261207T081632Z/root/`.

## F1-0013 | 2026-12-07 | VERIFIED

Without counter privileges, `cuptiPmSamplingGetCounterAvailability` fails with
`CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` (35). The runner records the call and
code, writes a header-only `pm_sampling_trace.csv`, retains Activity output in
`both` mode, reports `status=BLOCKED`, and exits 3. No sample is fabricated.
The same binaries return `status=OK`, 123-131 populated samples, one pass, zero
overflow, and trigger `time` under the authorized privileged Docker route.

Evidence: `data/phase1/pm_validation/20261207T081632Z/blocked/` and `root/`;
`reports/phase1/logs/pm_validation.log`.

## F1-0014 | 2026-12-07 | VERIFIED

Fixed-repetition overhead comparisons need a sustained, identical warm-up
across modes. With only 10 warm-up launches, the first matrix attempt
(`data/phase1/matrix/20261207T082140Z`, retained outside the repository)
produced 2x slower first iterations and unstable phase durations; a second
matrix run with 5000/1000/50000 warm-up launches (compute/memory/tiny) was
stable across all 14 iterations. Warm-up counts are now part of the matrix
configs and are identical for the four instrumentation modes.

Evidence: `reports/phase1/matrix_results.md`,
`data/phase1/matrix/20261207T082349Z/matrix_summary.json`.

## F1-0015 | 2026-12-07 | VERIFIED

At fixed workload volume, PM Sampling does not materially inflate the measured
enqueue phase (medians 0.95-0.97x `none`), but it does not remove cost: PM
initialization, start, stop, decode, evaluation, CSV write, and teardown add
about 19-24 ms of collection time and roughly double total process wall
(1.84-2.10x). Activity alone adds 1.06-1.07x wall, except the launch-bound tiny
workload where the measured phase itself grows 1.46x. The cost is therefore
concentrated in collector lifecycle and, for tiny kernels, Activity record
pressure, not in a uniform slowdown of the measured loop.

Evidence: `reports/phase1/matrix_results.md` sections 2-4.

## F1-0016 | 2026-12-07 | VERIFIED

`aligned_trace.csv` is derivable only when Activity and PM run together. For
`both` runs the row count equals valid PM samples in every case (compute 1618,
memory 1748, tiny 2062). Most 100 us samples are `boundary` alignments because
the sample window spans multiple kernels; `inside_kernel` occurs only when one
kernel fully contains the window (compute 28, memory 67, tiny 0). No sample is
attributed to a single kernel; every row carries `attribution_scope=device_level`.
`pm`-only runs have no Activity records and no aligned trace is fabricated.

Evidence: `data/phase1/matrix/20261207T082349Z/*/both/run_*/aligned_trace.csv`.

## F1-0017 | 2026-12-07 | VERIFIED

The M0.1 exclusion of `l1tex__t_sector_hit_rate.pct` as "always zero" is
workload-dependent. In the M0.5 matrix it remained zero for compute and tiny
but read a median around 49% for the memory workload;
`gpc__cgas_active_realtime.avg` stayed zero everywhere. The metric remains
excluded from interpretation under the metric policy until its GB10 semantics
are separately validated.

Evidence: `reports/phase1/matrix_results.md` PM metric table.

## F1-0018 | 2026-12-07 | LIMITATION

The installed environment has cuBLAS and cuBLASLt 13.1.1.3
(`libcublas.so.13.1.1.3`, `libcublasLt.so.13.1.1.3`; headers 13.1.1) but no
cuDNN, PyTorch, transformers, flash-attn, vLLM, or CUTLASS in the system Python
or CUDA installation. A "real Attention" workload therefore cannot use a fused
production attention library without a separate, user-approved installation.
M1 defines Attention as an explicitly unfused implementation: cuBLAS strided
batched GEMM for QK^T and PV, plus a custom row-wise softmax kernel. It must not
be labeled FlashAttention, cuDNN attention, or a fused kernel.

Evidence: `/usr/local/cuda/lib64/libcublas*`,
`/usr/local/cuda/include/cublasLt.h`; environment inspection recorded in
`reports/phase1/command_history.log`.

## F1-0019 | 2026-12-07 | LIMITATION

The current runner cannot express operator workloads. The parser accepts only
`bubblescope.benchmark_config.v1`; `workload.type` is limited to `compute`,
`memory`, and `tiny`; the factory rejects any `data_type` other than `fp32`.
`run_metadata.json` has no operator identity, library/API/algorithm, dtype,
layout, shape, or expected-composition fields. Automatic calibration clamps to
at least 10 repetitions, which is unsuitable for a single long GEMM kernel.
M1 needs a v2 schema (with v1 backward compatibility), BF16 operator
workloads, cuBLAS/cuBLASLt linkage, metadata extension, and explicit fixed
repetitions.

Evidence: `src/phase1/runner/benchmark_runner.cu` parser and calibration;
`src/phase1/workload/synthetic_workloads.cu` factory;
`docs/phase1/benchmark_schema.md`.

## F1-0020 | 2026-12-07 | RECOMMENDATION

PM Sampling at ~100 us can support operator-class profiles only as
composition-weighted, device-level signals over a sustained repeated operator
phase. A 10-20 ms phase yields roughly 100-200 valid windows. It cannot resolve
individual kernels or split one window among the stages of Attention or MLP.
M1 therefore uses Activity for kernel timing and composition, PM for
class-level resource signals, and never attributes a PM sample to a kernel.
Each profile reports valid-window counts, valid ratio, inside-kernel fraction,
and a `low_kernel_resolution` flag when kernels are too short.

Evidence: F1-0015, F1-0016, `docs/phase1/P1-M1-metrics.md`.

## F1-0021 | 2026-12-07 | RECOMMENDATION

Operator identity must be explicit and must not be reduced to one GEMM. M1
measures GEMM (cuBLASLt), Attention (QK + softmax + PV as an unfused module),
and MLP (up GEMM + SiLU + down GEMM as a module). Component diagnostics may be
run only when module composition is ambiguous, are labeled `component_only`,
and are never substituted for the module baseline. The MLP profile is invalid
if the activation kernel is absent; the Attention profile is invalid if the
softmax kernel is absent.

Evidence: `docs/phase1/P1-M1-design.md` sections 5 and 6;
`docs/phase1/P1-M1-workload-matrix.md`.

## F1-0022 | 2026-12-07 | RECOMMENDATION

The M0.5 co-tenant incident requires per-run interference evidence. M1 records
pre/during/post GPU state and per-process utilization, rejects a run when an
external PID shows `sm >= 5%` **or** `mem >= 5%` in two consecutive monitor
samples, or when device `utilization.memory` rises more than 10 percentage
points above baseline for two consecutive samples, or when external memory use
changes by more than 1 GiB (or an external process starts/stops) during
measurement. A single isolated threshold sample is flagged and rerun. Rejected
runs are retained. A cell with more than 20% contaminated runs is paused and
may be reported BLOCKED. No clock locking is used. The thresholds are design
choices, not hardware facts, and must be frozen before the formal matrix.

Evidence: F1-0014, `reports/phase1/final_p1_m0_report.md` limitations;
`docs/phase1/P1-M1-validation.md` section 3.

## F1-0023 | 2026-12-07 | RECOMMENDATION

Cross-operator comparison must be clock-normalized and run-level. M1 reports
`active_fraction`, `effective_clock_ghz`, `lts_sectors_per_kcycle`,
`l1tex_sectors_per_kcycle`, and `l1tex_miss_per_kcycle`; tests and confidence
intervals use per-run medians, not pooled windows. Absolute phase times are
reported with clock context. No DRAM, occupancy, or tensor-efficiency claim is
derived from these features.

Evidence: `docs/phase1/P1-M1-metrics.md` sections 3 and 8;
`docs/phase1/P1-M1-validation.md` section 6.

## F1-0024 | 2026-12-07 | VERIFIED

The P1-M1 design deliverables exist in the working tree:
`docs/phase1/P1-M1-design.md`, `P1-M1-workload-matrix.md`, `P1-M1-metrics.md`,
and `P1-M1-validation.md`. No operator workload has been implemented or run,
no formal GPU matrix has been launched, and Phase 2 has not been entered.
Milestone status is pending independent Codex review and user acceptance.

Evidence: this commit; `reports/phase1/agent_status.md`,
`reports/phase1/review_checkpoint.md`.

## F1-0025 | 2026-12-07 | VERIFIED

The M1 attention identity is now exact and testable:
`softmax(Q K^T / sqrt(head_dim)) V`, with `alpha = 1/sqrt(D)` applied in the QK
GEMM FP32 epilogue. `score_scale` and `scale_stage=qk_gemm_alpha` are required
config/metadata fields checked against `head_dim`; the naive reference applies
the same scale. Correctness acceptance is objective: fixed LCG inputs and
operand order, two GEMM cases, prefill/decode attention (plus causal if
enabled), two MLP cases, an FP32 stage-accurate reference, finite-output checks,
per-case BF16 `atol`/`rtol`, a softmax row-sum bound, and bit-identical repeats.
The test command exits 0 only on full pass; no pilot may start before that.
This resolves CR-M1-009/010 and makes the stale `sm`-only contamination wording
in F1-0022 consistent with the accepted `sm`/`mem` rule (CR-M1-011).

Evidence: `docs/phase1/P1-M1-design.md` sections 5.2, 5.5, 6, 8.3;
`docs/phase1/P1-M1-workload-matrix.md` sections 3 and 8;
`docs/phase1/P1-M1-validation.md` V3/V23/A3.

## P1-M1 Planning Hypotheses (unverified)

These are `ASSUMPTION` items until the pilot measures them. They are not
acceptance criteria, and a negative result is a valid outcome.

| ID | Hypothesis | Consequence if false |
|---|---|---|
| H1 | GEMM block time scales with `2*M*N*K` within a clock state | Repetition pilot must be re-run per shape |
| H2 | Attention prefill has a significant softmax/memory component | Profile is GEMM-dominated; report as such |
| H3 | Decode attention and decode MLP are KV/weight-read dominated | Tensor/cache interpretation is revised |
| H4 | MLP composition is exactly two GEMM stages plus one SiLU stage | Implementation identity needs review |
| H5 | Per-cycle LTS/L1TEX rates separate classes better than raw counts | Absolute counts with clock context |
| H6 | Tensor metric responds to tensor-core paths | Metric remains exploratory only |

## F1-0026 - External tenant blocks the P1-M1 pilot

At 2026-12-07T09:35:50Z, `nvidia-smi pmon` reported `pid=3181766
name=VLLM::EngineCore sm=95`. Two preflight samples one second apart both showed
95% SM; `ps` identified the process as user `liz`, not this project. Under the
frozen contamination rule the driver exited 3 and launched no run. The process
was not killed, paused, or modified.

Evidence: `data/phase1/operator_matrix/pilot/20261207T093550Z/
preflight_interference.txt`; `reports/phase1/agent_status.md`.

## F1-0027 - pmon truncates process names; own-run exclusion must use a prefix

`nvidia-smi pmon` truncates process names to 15 characters, so the project's
runner appears as `benchmark_runne`. Literal `"benchmark_runner"` matching
therefore fails and the monitor would treat its own benchmark as an external
tenant. The monitor, the preflight check, and the validator now exclude names
starting with `benchmark_run`. External tenants keep different names and are
still detected. This is an implementation safeguard, not a relaxation of the
contamination rule.

Evidence: `scripts/phase1/monitor_interference.py`,
`scripts/phase1/run_operator_matrix.sh`,
`scripts/phase1/validate_operator_matrix.py`.

## F1-0028 - Batched attention GEMMs need an explicit handle stream

`cublasGemmStridedBatchedEx` has no per-call stream argument. Without
`cublasSetStream`, QK/PV ran on the cuBLAS handle's stream while the custom
softmax ran on the configured stream, producing two Activity stream IDs.
`AttentionWorkload::enqueue` now binds the handle to the configured stream when
it changes. The smoke trace then showed all attention kernels on the mapped
CUPTI stream (13). This is required for V7 and for honest per-run stream
accounting.

Evidence: `src/phase1/workload/operator_workloads.cu`; Activity smoke run
`/tmp/op_attn` (implementation-only, not matrix evidence).

## F1-0029 - External tenant resumed during the pilot; pilot aborted

The preflight at 2026-12-07T09:41:22Z passed because `VLLM::EngineCore`
(pid 3181766, user `liz`) sampled 0% SM for five consecutive checks. The pilot
then started. Within two minutes the tenant resumed at 70-95% SM. The driver
was stopped after 11 completed runs plus one interrupted run; no further runs
were launched. Validation with `--allow-partial` retained all raw runs and
rejected 10 of 11 for `V18.interference`:

`external pid=3181766 name=VLLM::EngineCor sm=25.0 ... for two consecutive samples`

Only the first run, completed while the tenant was idle, is valid. This partial
matrix is **not** a pilot and must not be used to freeze formal repetitions.
It is retained as contamination evidence.

Evidence: `data/phase1/operator_matrix/pilot/20261207T094122Z/`;
`matrix_validation_summary.json` reports 11 observed, 1 valid, 10 rejected.

## F1-0030 - Root-Docker runs appear as the loader process in pmon

Under the authorized privileged Docker route, `nvidia-smi pmon` reports the
project's own run as `ld-linux-aarch6` (the loader), not `benchmark_runne`.
The monitor and validator now exclude both own-run names; before this fix the
project's own pm/both run would have been classified as an external tenant.
The external VLLM tenant is still detected and rejected. The preflight remains
strict (it runs before our process exists).

Evidence: `scripts/phase1/monitor_interference.py`,
`scripts/phase1/validate_operator_matrix.py`; monitor row for pid 3331256 in
the aborted pilot.

## F1-0031 - Validator resolved repo-relative run paths twice

The driver stores `run_dir` as a repo-relative path. The validator joined it to
the evidence root again, producing `<root>/data/phase1/...`. It now resolves an
absolute path directly, else tries the evidence root, else the repository
root. The aborted-pilot validation exercised this on real driver output.

Evidence: `scripts/phase1/validate_operator_matrix.py`.
