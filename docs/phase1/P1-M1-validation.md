# P1-M1 - Validation, Interference Control, and Acceptance Protocol

Status: design proposal, not executed. Date: 2026-12-07.
Companion: `docs/phase1/P1-M1-design.md`, `P1-M1-workload-matrix.md`,
`P1-M1-metrics.md`.

This protocol applies to the future P1-M1 implementation and formal matrix. It
does not declare any experiment result. A milestone is complete only after the
independent Codex Heartbeat Reviewer has seen the evidence and the user has
accepted it.

## 1. Principles

1. Every run is identified by a unique `run_id` and a unique evidence path.
2. Raw output is written first; summaries and profiles are derived afterward.
3. No run is deleted, overwritten, or replaced by a "better" run. Rejected runs
   remain with a validation record and reason.
4. No cherry-picking: no fastest run, no best window, no dropped outlier
   without a pre-declared gate.
5. A PM sample is device-level; no validation step may relabel it as a kernel
   counter.
6. Driver, clock, power, and profiling-permission settings are not changed.
   Counters use the authorized privileged Docker route.
7. A P0 Codex issue pauses dependent experiments until resolved and recorded.
8. Claude's own PASS is provisional. Final acceptance requires independent
   review.

## 2. Pre-Experiment Prerequisites

Before the pilot or formal matrix starts, all of the following must exist and
be committed or explicitly staged for review:

| Prerequisite | Evidence |
|---|---|
| Design reviewed | Codex review record with no open P0 |
| Configs frozen | One config per cell/mode with SHA256 in the matrix manifest |
| Expected outputs declared | `review_checkpoint.md` lists expected files, counts, and hypotheses |
| Unique-ID scheme | Driver creates `<config>_<mode>_<iter>_<UTC>` and refuses duplicates |
| Correctness tests | `phase1_operator_correctness` exits 0 for all GEMM/attention/MLP cases using the deterministic inputs, FP32 reference, BF16 `atol`/`rtol`, finite checks, and bit-identical repeats in design section 5.5 |
| Config tests | Invalid type/dtype/shape/implementation/scale exits 5 |
| Environment snapshot | `nvidia-smi` query, driver/CUDA/CUPTI versions, MPS state, tenant list |
| Interference monitor | Script ready to record pre/during/post state |
| Privilege route | Docker smoke test for `pm` and `both`; no host changes |
| Analysis scripts | Validator and profile builder with schema checks |

The complete matrix, expected run counts, expected file names, and acceptance
criteria are written to `review_checkpoint.md` before any formal run.

## 3. Environment and Interference Control

### 3.1 Pre-run and post-run snapshot

Record, without modifying anything:

```bash
nvidia-smi --query-gpu=name,driver_version,compute_cap,clocks.sm,clocks.mem,\
temperature.gpu,power.draw,utilization.gpu,utilization.memory,memory.used \
--format=csv,noheader
nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv
nvidia-smi pmon -c 1
pgrep -a nvidia-cuda-mps || true
docker ps --format '{{.Names}} {{.Image}} {{.Status}}'
```

The snapshot includes GPU clocks, temperature, power, utilization, compute
processes, MPS state, and running containers. It is recorded per run or per
batch with timestamps.

### 3.2 During-run monitor

A monitor process records, at 100-500 ms intervals:

- GPU SM utilization, memory utilization, SM/memory clocks, temperature, power;
- per-process SM and memory utilization (`nvidia-smi pmon`), PID, and process
  name;
- time-aligned host timestamps.

`utilization.memory` is the device memory-throughput utilization percentage.
It is not a DRAM byte counter and is used only as a pressure/interference
signal.

The runner's own process is identified by name (`benchmark_runner`) and by the
run's start time. Any other PID with GPU compute activity is external.

### 3.3 Contamination rule

A run is `contaminated` and invalid when:

- an external compute PID shows `sm >= 5%` or `mem >= 5%` in at least two
  consecutive monitor samples, or
- device `utilization.memory` rises by more than 10 percentage points above the
  pre-run baseline for two consecutive samples, or
- external memory use changes by more than 1 GiB during the measurement phase,
  or
- an external process starts or stops during the measurement phase, or
- the pre/post compute-process list differs in a way that indicates a new
  tenant, or
- our own process is not the only compute process and the monitor cannot
  exclude it.

The `mem` and device memory-utilization conditions are required because a
memory-bound tenant can perturb Memory, MLP-decode, and Attention-decode with
low SM activity. Because per-process DRAM bytes are not available, the rule is
deliberately conservative: sustained external `mem` activity rejects the run
even when SM activity is low. A single isolated sample at or above a threshold
is flagged `interference_suspect`; the run is retained and rerun. Thresholds are
design choices, not hardware facts; they are frozen before the formal matrix
and reported with the evidence.

### 3.4 Rerun policy

1. Rejected runs stay in the evidence root under `rejected/` with
   `validation.json` and the monitor log.
2. A cell may be rerun up to 3 times per rejected run.
3. If more than 20% of a cell's runs are contaminated, the cell is paused and
   the environment is investigated. If it cannot be stabilized, the cell is
   reported `BLOCKED`; it is not filled with the least-contaminated runs.
4. No run is selected because its value is closer to the expected hypothesis.
5. Exclusion counts and reasons are reported per cell.

### 3.5 Clock-state control

- Warm-up is sustained and identical across modes (0.3-0.5 s target).
- SM clock is sampled before, during, and after measurement.
- Effective clock is derived per PM window from `sm_cycles_elapsed / interval`.
- Within-run clock IQR/median >10% sets `clock_instability`; >25% invalidates
  the run.
- Pre/post median clock difference >10% sets a flag; >20% invalidates the run.
- Cross-class comparison uses per-cycle features; absolute times are reported
  with clock context.
- Clocks are never locked or changed.

## 4. Per-Run Validity Gates

A run is valid only if every gate passes. Gates are evaluated before any
aggregation.

| # | Gate | Pass condition | Failure action |
|---|---|---|---|
| V1 | Process | exit code 0, `status=OK` | reject |
| V2 | Output completeness | all required files exist, non-empty, parseable | reject |
| V3 | Metadata identity | schema v2, config hash, unique run_id, operator fields, library/API/algorithm, dtype/layout/shape; attention records `score_scale` and `scale_stage` | reject |
| V4 | Phase duration | measurement 10.0-21.0 ms for PM cells; target 10-20 ms | reject or documented exception |
| V5 | Repetitions | explicit fixed reps >0; reps identical across modes for the cell | reject |
| V6 | Activity integrity | 0 dropped records and 0 callback/decode errors | reject |
| V7 | Streams | exactly one stable CUPTI stream ID in the measurement from an explicitly created non-default stream; application handle-to-CUPTI-ID mapping recorded; the ID need not be `0` | reject |
| V8 | Composition | expected stages present; count per repetition stable; no unexpected memcpy/memset in measurement | reject or flag |
| V9 | Activation (MLP) | custom SiLU kernel present in every block | reject |
| V10 | Softmax (Attention) | custom softmax kernel present in every block | reject |
| V11 | PM pass | `config_passes == 1`, `overflow == false`, `pm.status == ok` | reject |
| V12 | Metric identity | metric-file SHA256 and canonical metric-list SHA256 match the frozen values | reject |
| V13 | Valid windows | >=100 valid samples and valid/populated >=0.80 | reject |
| V14 | Boundary/anomaly | exactly one startup anomaly if observed; boundary/outside labeled; none used | reject if mislabeled |
| V15 | Zero audit | no unexpected all-zero core metric; excluded metrics reported raw only | investigate/reject |
| V16 | Alignment | `aligned_trace.csv` rows == valid samples for `both`; `attribution_scope=device_level` | reject |
| V17 | Clock | within-run IQR/median <=10%; pre/post difference <=10% | flag; >25% / >20% reject |
| V18 | Interference | no external compute activity per section 3.3 | reject |
| V19 | Algorithm | GEMM selected `algo_id` equals pinned ID | reject |
| V20 | Safety | no driver/clock/power/permission change recorded | stop and report |
| V21 | Metric completeness | 100% finite coverage of required metrics among valid samples; no NaN/Inf; zero-elapsed <=5%; per-metric counts reported | reject |
| V22 | Wall-time identity | `total_wall_ns` labeled runner-measured (not end-to-end); driver process wall recorded separately | reject profile field if mislabeled |
| V23 | Attention identity | `scale_stage == qk_gemm_alpha`; `score_scale` equals FP32 `1.0f/sqrtf(head_dim)` within one FP32 ULP (relative 2^-23); formula string and reference test agree | reject |

The composition gates use the recorded kernel multiset, not hardcoded names.
"Stable" means the same stage names and per-block counts in at least 95% of
measurement blocks; a one-off extra kernel is investigated, not ignored.

## 5. Overhead Validation

Every primary cell runs all four modes. Overhead is computed per cell:

- `activity_phase_ratio = phase(activity)/phase(none)`;
- `pm_phase_ratio = phase(pm)/phase(none)`;
- `both_phase_ratio = phase(both)/phase(none)`;
- `pm_wall_ratio = wall(pm)/wall(none)`;
- `activity_wall_ratio = wall(activity)/wall(none)`;
- `collection_ratio = collection(mode)/collection(none)`.

Rules:

| Observation | Action |
|---|---|
| Activity phase ratio <=1.20 | Activity timing usable |
| Activity phase ratio 1.20-1.50 | Flag `activity_overhead`; use `none` for timing, Activity only for composition |
| Activity phase ratio >1.50 | Flag `activity_timing_unusable`; composition only |
| PM phase ratio within 0.90-1.10 | Phase timing not materially perturbed; still report |
| PM phase ratio outside 0.90-1.10 | Flag; investigate before comparing |
| PM wall ratio >3.0 | Flag `collector_dominates_wall`; report, do not reject on this alone |

M0 baselines for context: PM wall 1.84-2.10x, Activity wall 1.06-1.07x except
tiny; tiny Activity phase 1.46x. These are not pass thresholds for new
operators, but a large deviation requires explanation.

Timeline derivation is unit-tested with synthetic intervals before it is used:
disjoint kernels, touching kernels, fully overlapping kernels, partially
overlapping kernels, and a phase with host gaps. For interval union `U`, total
kernel duration `S`, and phase span `P`, the tests must satisfy
`overlap_ns = max(0, S - U)` and `gap_ns = max(0, P - U)`, with no negative
values. The serial baseline is expected to have near-zero overlap, but the
formula is tested for both serial and concurrent inputs.

## 6. Statistical Analysis

### 6.1 Levels

1. Per window: derived features; retain all valid windows.
2. Per run: median, IQR, p95, mean, standard deviation, CV, valid-window count,
   effective-clock median and IQR.
3. Per cell: distribution of the >=10 run-level values.

Never pool windows from different runs as independent observations. Pooled
window plots are descriptive only and must be labeled.

### 6.2 Reported statistics

For each cell and feature:

- median, Q1, Q3, IQR, p95, mean, standard deviation;
- coefficient of variation (`sd/mean`);
- bootstrap 95% confidence interval of the median (10,000 resamples);
- number of valid runs and excluded runs with reasons;
- clock-state summary and contamination summary.

For class comparisons:

- difference and ratio of run-level medians;
- bootstrap 95% CI of the difference/ratio;
- Mann-Whitney U two-sided p-value and Cliff's delta as a secondary effect
  size;
- Holm correction when multiple pre-registered pairs are tested;
- conclusion phrased as an estimate with uncertainty, not a binary winner.

### 6.3 Missing and zero data

- Missing samples are not imputed.
- Valid zero values are retained; percentages of zeros are reported.
- A feature that cannot be computed for a run is missing, not zero.
- Runs excluded by a gate are counted and listed; they are not silently
  dropped.

### 6.4 Sensitivity

Recompute class summaries excluding runs with `clock_instability` or
`interference_suspect`. If the conclusion changes, report both and lower the
confidence. Do not choose the more favorable set.

## 7. Expected Outputs and Acceptance Criteria

### 7.1 Expected outputs before the formal matrix

The checkpoint must declare, before execution:

- 10 primary configs x 4 modes x 12 planned runs = 480 runs;
- at least 10 valid runs per cell;
- one evidence root per matrix, unique run directories;
- per-run files: metadata, phases, Activity, PM, summary, monitor, logs;
- derived per-run `validation.json`, `aligned_trace.csv` (both only);
- per-operator `profile.json` for GEMM, Attention (prefill/decode), MLP
  (prefill/decode), Memory, Tiny;
- summary tables: overhead, composition, PM medians/p95, clock, exclusions;
- a final P1-M1 report with measured facts, statistics, interpretations,
  hypotheses, and limitations.

### 7.2 Mandatory acceptance criteria

| ID | Criterion | How verified |
|---|---|---|
| A1 | Design and matrix approved by independent review | Codex record, no open P0 |
| A2 | Implementation matches the design identity | Code review; configs; metadata |
| A3 | Correctness tests pass for all operator implementations | `correctness.json` and log: exit 0, all cases finite, every element within BF16 `atol`/`rtol`, repeats bit-identical |
| A4 | Formal matrix complete: >=10 valid runs in every primary cell | Validator summary |
| A5 | PM validity: one pass, zero overflow, >=100 valid windows, >=80% ratio | Per-run validation |
| A6 | Activity validity: zero drops, zero decode errors, stable composition, one stable CUPTI stream, no measurement memcpy | Per-run validation |
| A7 | Raw data preserved; unique run IDs; rejected runs retained | Manifest and directory audit |
| A8 | Profiles schema-valid and Phase 2 consumable | Schema test |
| A9 | Overhead reported per class and per mode | Summary tables |
| A10 | No forbidden DRAM/occupancy/per-kernel claims | Document review |
| A11 | Reproducibility check passes or limitation is documented | Repeat 2 cells; compare run-level medians |
| A12 | Independent review accepts evidence and verdict | Codex + user acceptance |

### 7.3 Reproducibility check

Repeat at least two cells (one GEMM, one MLP or Attention) after the formal
matrix:

- kernel composition must be identical as a stage multiset;
- run-level median active fraction and LTS sectors per kcycle must be within
  +/-10% of the formal median, or the difference must be explained by a recorded
  clock/tenant change;
- phase duration must remain in the 10-21 ms gate;
- a failure is reported as `reproducibility_limited`, not hidden by selecting a
  matching repeat.

### 7.4 Verdict definitions

| Verdict | Definition |
|---|---|
| **PASS** | A1-A12 met; all primary cells have >=10 valid runs; profiles complete; no unresolved P0 |
| **PARTIAL PASS** | Data are valid and honestly reported, but one or more cells/features are limited or blocked; limitations documented; A1-A12 met to the extent possible and accepted by review |
| **BLOCKED** | A required capability (privilege, library, stable environment, P0 issue) prevents the evidence; no substitute data are fabricated |

Only the independent reviewer/user can finalize the verdict. Claude may write a
provisional verdict and must label it provisional.

## 8. Failure Handling

| Failure | Action |
|---|---|
| Exit 3 / CUPTI privilege error | Confirm Docker route; if unavailable, cell BLOCKED; do not fabricate |
| PM overflow or multi-pass | Reject run; investigate metric/config; do not drop samples to fit |
| Dropped Activity records | Reject run; reduce record pressure or repetitions; log |
| PM valid ratio <80% | Reject; check phase length, boundary, startup artifact |
| Composition unstable | Increase repetitions or isolate diagnostics; do not average mismatched blocks |
| Kernel >20 ms | Reduce shape or use documented one-block exception |
| All blocks <100 us | Flag low resolution; class-level metrics only; do not claim kernel resource profile |
| External tenant | Pause; reschedule; retain rejected runs; report |
| Clock instability | Reject/flag per section 3.5; normalize; no clock locking |
| cuBLAS algo drift | Pin/verify; fallback documented; no silent change |
| Correctness mismatch, non-finite output, or nondeterministic reduction | Stop; fix/pin implementation; no pilot or performance data accepted |
| Attention scale missing or wrong | Reject config (exit 5) or run; no attention pilot until identity check passes |
| P0 Codex issue | Pause dependent experiments; respond and resolve before continuing |

## 9. Independent Review Protocol

For each Codex issue, record in `review_checkpoint.md`:

- issue ID and severity (P0/P1/P2);
- Claude response: **ACCEPTED**, **REJECTED WITH REASON**, or **DEFERRED**;
- action taken and evidence;
- whether dependent experiments were paused.

P0 issues block the dependent experiment and the milestone verdict. P1/P2 issues
are resolved or explicitly deferred with a reason. No Codex review record is
deleted or overwritten.

## 10. Safety and Scope

- No driver, CUDA, Nsight, clock, power, or profiling-permission changes.
- No `sudo`; counters use the authorized privileged Docker route.
- No destructive Git operations, force push, history rewrite, or unapproved
  merge.
- No large raw trace is committed without inspection; repository size limits
  apply.
- No LMTracer integration, bubble detector, full kernel zoo, or Phase 2 work in
  this milestone.
- The formal matrix is not launched until this design is reviewed and approved.
