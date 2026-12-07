# P1-M1 - Operator Resource Characterization: Experiment Design

Status: design proposal, not executed. Date: 2026-12-07.
Branch: `phase1/operator-microbench`. Base commit: `36ad8b4`.
Scope: design and non-GPU preparation only. No formal operator matrix has been
run, and Phase 2 has not been entered.

This document defines how P1-M1 will characterize real GEMM, Attention, and MLP
workloads, plus the existing Memory and Tiny baselines, on the GB10. Companion
documents:

- `docs/phase1/P1-M1-workload-matrix.md` - concrete workloads and run matrix.
- `docs/phase1/P1-M1-metrics.md` - metrics, derivations, and interpretation
  limits.
- `docs/phase1/P1-M1-validation.md` - validity gates, interference control,
  statistics, and acceptance criteria.

## 1. Goal

Produce a reproducible, device-level resource profile for each operator class
that Phase 2 can consume as a baseline. The profile must be honest about what PM
Sampling can and cannot resolve:

- kernel timing, launch composition, stream placement, gaps, and overlap come
  from CUPTI Activity;
- hardware resource signals come from PM Sampling at roughly 100 us granularity;
- PM samples are device-level and are never attributed to one kernel;
- a module such as Attention or MLP is measured as a repeated sequence of its
  real kernels, not as a single synthetic FMA loop;
- no DRAM bandwidth claim is made, because GB10 exposes no `dram__*` PM metrics.

The result is a characterization of operator classes under a documented
implementation and shape, not a hardware specification and not a claim that one
operator is intrinsically faster than another.

## 2. Existing System Audit

The design starts from the actual code and documentation, not only the M0 final
report.

### 2.1 What exists and is reusable

| Surface | Current state | M1 use |
|---|---|---|
| `src/phase1/workload/workload.h` | `Workload` interface: `allocate`, `initialize`, `warmup`, `enqueue`, `cleanup`, `info` | Reuse unchanged for new operator workloads |
| `src/phase1/workload/synthetic_workloads.cu` | Compute, Memory, Tiny; factory rejects non-`fp32` and unknown types | Add operator workloads; keep v1 behavior |
| `src/phase1/runner/benchmark_runner.cu` | Strict v1 config parser, phase markers, PM/Activity lifecycle, metadata/summary writers | Extend schema to v2; keep v1 accepted |
| Phase 0 collectors | Verified Activity and PM call sequences | Reuse through Phase 1 wrappers; do not modify |
| `data/phase0/processed/pm_sampling_metric_set_v1.txt` | Ten metrics, one pass on GB10 | Frozen for M1 |
| `docs/phase1/execution_protocol.md` | Privilege route, 10-20 ms phase, four modes, timing definitions | Reuse and tighten for operators |
| `docs/phase1/metric_policy.md` | Core/excluded metrics, no DRAM semantics | Reuse; add derived features |
| `reports/phase1/final_p1_m0_report.md` | M0 PASS, overhead and alignment evidence | Baseline for overhead and validation gates |

### 2.2 Gaps that M1 must close

Verified from the code:

1. The config parser accepts only schema `bubblescope.benchmark_config.v1`.
   `workload.type` is limited to `compute`, `memory`, and `tiny`; the factory
   rejects every other type.
2. The factory requires `data_type == "fp32"`; no BF16/FP16 path exists.
3. `run_metadata.json` records only blocks/threads/iters/mem_mb/seed, grid,
   block, and generic limitations. It has no operator identity, library
   version, API, algorithm, dtype, layout, shape, or kernel-composition field.
4. The runner has no cuBLAS/cuBLASLt dependency or link.
5. Automatic calibration clamps to at least 10 repetitions. A long operator
   kernel that already exceeds the measurement target cannot be calibrated to
   1-3 repetitions. M1 should use explicit fixed repetitions per config.
6. There is no per-run co-tenant monitor. M0.5 showed that an external vLLM can
   double early phase times, so M1 needs a recorded interference check.
7. There is no analysis stage that validates kernel composition or builds an
   operator profile from raw run data.
8. `ActivityRecorderStats` has no callback/decode-error count. A truncated
   Activity trace can still report `status=OK`.
9. `total_wall_ns` stops before the final phases/metadata/summary serialization,
   so it is not end-to-end process wall.
10. The single-stream gate must use one stable CUPTI stream ID, not literal `0`;
    M0 traces use stream ID `13`. The application handle-to-CUPTI-ID mapping
    must be recorded.

These gaps are design inputs. No implementation is performed in this milestone.

### 2.3 Environment constraints (verified)

- GB10, compute capability 12.1, 48 SMs, unified memory.
- Driver 580.178.04; CUDA runtime 13.0 V13.0.88; CUPTI 2025.3.1.
- cuBLAS and cuBLASLt 13.1.1.3 are installed
  (`/usr/local/cuda/lib64/libcublas.so.13.1.1.3`,
  `libcublasLt.so.13.1.1.3`; headers report 13.1.1).
- No cuDNN, PyTorch, transformers, flash-attn, vLLM, or CUTLASS is available in
  the system Python or CUDA installation.
- `RmProfilingAdminOnly: 1` is unchanged; counters require the authorized
  privileged Docker route. Host `sudo -n` is unavailable.
- Nsight Compute remains unusable in this environment.

Consequence: "real Attention" in M1 means an explicitly unfused attention
implementation built from cuBLAS batched GEMMs plus a custom softmax kernel.
It must not be called FlashAttention, cuDNN attention, or a fused production
kernel. If a fused implementation is later required, installing a library is a
separate, user-approved change.

## 3. Research Questions

The design must answer, or explicitly bound, the eight questions below.

| # | Question | Design response | Evidence type |
|---|---|---|---|
| Q1 | Which metrics describe GEMM, Attention, and MLP resource behavior? | Kernel composition and duration from Activity; active fraction, LTS/L1TEX sector rates, cache hit rates, and effective clock from PM | Measured |
| Q2 | Which metrics are reliably available on GB10? | Only the Phase 0 ten-metric single-pass set. Core five plus two sector counters are analyzed; l1tex hit rate and gpc metric are excluded; tensor metric is exploratory | Verified by M0.4 |
| Q3 | How should SM/L1TEX/LTS values be interpreted? | SM active/elapsed as a device-average active fraction; L1TEX/LTS as cache-sector traffic and hit behavior; neither is occupancy, DRAM traffic, or bandwidth | Interpretation |
| Q4 | How do we avoid a false DRAM bandwidth claim? | Never convert cache sectors to bytes and call it DRAM bandwidth; never use `dram__*`; report application bytes separately only as a workload property | Policy |
| Q5 | Does PM granularity support class-level profiles? | Yes for a sustained repeated operator phase of 10-20 ms (about 100-200 windows), provided composition is stable; no for per-kernel counter attribution or kernels much shorter than 100 us | Design + measured pilot |
| Q6 | How do we avoid duration/size/window comparison bias? | Fixed phase target, explicit repetitions, identical warm-up volume and dtype/layout, per-cycle normalization, run-level statistics, interleaved order | Protocol |
| Q7 | What profile structure should Phase 2 consume? | Versioned per-operator JSON with identity, shape, implementation, composition, metric distributions, quality flags, and evidence pointers; no hard threshold | Design |
| Q8 | How do we distinguish real differences from clock state, co-tenancy, or overhead? | Clock/tenant monitoring, contamination rejection, overhead modes, cycle normalization, confidence intervals and effect sizes, no best-run selection | Protocol + statistics |

Measured facts, statistical results, interpretations, and hypotheses are kept in
separate fields in the profile. Section 9 lists the planning hypotheses.

## 4. Method Overview

### 4.1 Isolation first

The primary M1 baseline is one operator module on one stream in one process.
This is the only condition in which device-level PM values have a stable,
documented interpretation. Multi-stream and co-tenant behavior is out of scope
for the baseline and remains a later Phase 1 topic.

For each run:

1. allocate all buffers;
2. initialize inputs deterministically before measurement;
3. create the cuBLAS/cuBLASLt handle and resolve the algorithm;
4. run a sustained warm-up of identical operator blocks;
5. start Activity and run a labelled post-enable warm-up (existing runner
   behavior);
6. calibrate only for pilot shape selection, not for the formal matrix;
7. run the measurement phase with fixed repetitions;
8. stop and flush instrumentation outside the measurement markers;
9. retain all raw records, including rejected runs.

Allocation, initialization, handle creation, algorithm heuristics, workspace
allocation, and warm-up are outside the measurement phase.

### 4.2 Sustained repeated operator phases

PM Sampling needs a phase long enough to produce many windows and a kernel
mixture stable enough that a window is representative. M1 therefore repeats a
complete operator block until the phase reaches 10-20 ms. Examples of a block:

- GEMM: one cuBLASLt matmul;
- Attention: QK^T batched GEMM, softmax kernel, PV batched GEMM;
- MLP: up-projection GEMM, SiLU kernel, down-projection GEMM;
- Memory/Tiny: the existing M0 block.

If one block is already longer than 20 ms, the shape is reduced in the pilot.
If one block is shorter than 100 us, the class is flagged
`low_kernel_resolution`; only phase-level, composition-weighted metrics are
reported, and the limitation is recorded. Tiny remains the deliberate
short-kernel baseline.

### 4.3 Four instrumentation modes

Every primary config is run in all four M0 modes:

- `none`: timing reference with no Activity and no PM;
- `activity`: kernel composition, per-kernel duration, stream/gaps/overlap;
- `pm`: resource metrics with no Activity perturbation;
- `both`: Activity and PM together, used for aligned context and to estimate
  combined overhead.

`pm` and `both` require the privileged Docker route. `none` and `activity` run
as user `zyx`. Mode order is rotated and runs are interleaved; no mode is always
first or last.

### 4.4 Analysis levels

1. **Window level** - one PM sample: device-level metrics for that ~100 us.
2. **Run level** - distribution of windows within one run, plus Activity
   composition and overhead timings.
3. **Cell level** - repeated runs of the same operator/config/mode. Statistics
   are computed over run-level summaries, never by pooling all windows as if
   they were independent runs.

## 5. Operator Designs

The concrete shapes, sizes, and repetition starting points are in
`P1-M1-workload-matrix.md`. This section defines what each implementation is.

### 5.1 GEMM

Implementation: cuBLASLt, row-major descriptors, BF16 inputs, FP32 compute and
accumulation, BF16 output. BF16 with FP32 compute is the primary dtype because
it is a realistic tensor-core path and is supported by the installed library.

Configuration to record:

- library and version (`cublasGetVersion`, header/runtime version);
- API (`cublasLtMatmul`), descriptor order (`CUBLASLT_ORDER_ROW`);
- M, N, K; leading dimensions; transposes (none in the row-major view);
- compute type `CUBLAS_COMPUTE_32F`, scale type `CUDA_R_32F`;
- heuristic result count, selected algorithm ID, workspace bytes, and any
  queryable algorithm attributes (stages, split-k, reduction scheme);
- whether the selected ID matches the pinned ID for that shape.

The algorithm is resolved during initialization. The selected `algo_id` is
recorded in metadata. If the heuristic returns a different ID than the pinned
pilot ID, the run fails validation rather than silently changing algorithm.
If the heuristic is not stable across runs, the fallback is a pinned
`cublasLtMatmulAlgo_t` reconstructed from recorded attributes, or
`cublasGemmEx` with the API and math mode recorded and the algorithm explicitly
documented as opaque. This decision is made in the pilot, not assumed now.

Analytical work is `2*M*N*K` FLOPs. Three sizes span a short, medium, and large
kernel. Expected durations in the workload matrix are planning hypotheses, not
measurements.

### 5.2 Attention

Implementation label: **unfused cuBLAS attention**. It is a real attention
computation, but not a fused production kernel:

1. `QK^T`: `cublasGemmStridedBatchedEx` over `B*H` heads, BF16 inputs, FP32
   compute, FP32 alpha applied in the epilogue, BF16 scores. The exact
   normalization is `alpha = 1/sqrt(D)`, where `D = head_dim`; no temperature
   or other scale is used. The scalar is computed in FP32 and passed as a
   `CUDA_R_32F` alpha, so the stored BF16 scores are already scaled.
2. softmax: custom row-wise CUDA kernel over the scaled BF16 scores, FP32
   max/sum, BF16 probabilities; one block per query row, optional causal mask
   applied after scaling and before the max;
3. `PV`: `cublasGemmStridedBatchedEx`, BF16 probabilities and V, FP32 compute,
   FP32 alpha = 1, BF16 output.

The operator identity is therefore
`softmax(Q K^T / sqrt(head_dim)) V` with BF16 input/output and FP32
compute. `head_dim` is the per-head `D`, not the concatenated hidden size.
`score_scale = 1/sqrt(D)` and `scale_stage = qk_gemm_alpha` are required
metadata fields and are checked against this formula; a config that omits,
changes, or applies the scale in a different stage is a different operator and
fails validation. The naive reference in section 5.5 applies the same scale
before its max/sum.

The batched GEMM mapping uses the row-major-as-column-major identity:
for row-major `Q[Sq,D]`, `K[Sk,D]`, the score matrix `S[Sq,Sk] = Q*K^T` is
computed as column-major `S^T[Sk,Sq] = K[Sk,D] * Q^T[D,Sq]`, with `K` and `Q`
supplied as transposed/leading-dimension views. The implementation must
unit-test both the QK^T and PV mappings against a small naive reference before
any measurement. The exact operand/leading-dimension mapping is an
implementation detail to be verified, not a claim in this design.

Variants:

- prefill: `Sq = Sk > 1`, non-causal primary, optional causal diagnostic;
- decode: `Sq = 1`, larger batch, KV-cache-like read pattern.

The module workload executes all three stages per repetition. Because Activity
records the three stages but PM cannot split a window among them, module-level
PM values are composition-weighted. To characterize stages, separate diagnostic
workloads (`qk`, `softmax`, `pv`) may be run in a later stage. These diagnostics
are labeled as components and are never presented as the Attention baseline.

If a fused implementation becomes available later, it must be a separate
implementation identity and must not be mixed with this baseline.

### 5.3 MLP

Implementation: a complete two-GEMM MLP block, not a single GEMM:

1. up-projection GEMM `[M,H] x [H,I] -> [M,I]` via cuBLASLt;
2. SiLU activation kernel, elementwise, FP32 math, BF16 output;
3. down-projection GEMM `[M,I] x [I,H] -> [M,H]` via cuBLASLt.

No bias is used in the primary variant; adding bias would add another kernel
and change composition. Activation is SiLU; GELU is an optional variant only if
declared in the config. `M` is the token count. Prefill uses a large `M`; decode
uses `M = 1` and is weight-read dominated.

The module profile records all three kernel stages. Component diagnostics
(`up_gemm`, `silu`, `down_gemm`) are optional and clearly labeled. The design
explicitly rejects the claim "MLP = GEMM": a single GEMM workload is not a
substitute for the module.

### 5.4 Memory and Tiny baselines

Reuse the validated M0 matrix configurations: memory 16 MiB, 512x256, fixed
repetitions; tiny 8x32x64, low grid, fixed repetitions. They provide the
cache/streaming and launch-bound ends of the spectrum and retain continuity with
M0. Their known limitations (tiny is shorter than the PM window; memory has no
DRAM metric) carry forward.

### 5.5 Correctness and Numerical Acceptance

Correctness is a separate, deterministic check that runs before the pilot. It
is not a performance experiment and its timings are not reported as operator
results. No pilot or formal run may start unless the correctness executable
exits `0`.

#### 5.5.1 Deterministic inputs

All test inputs are generated on the host with a fixed 32-bit LCG:

```text
state_0 = seed
state_{n+1} = (1664525 * state_n + 1013904223) mod 2^32
u_n = state_{n+1} / 2^32              # [0, 1)
```

Each operand uses an independent stream with `seed = 1234 + 7919 * index`.
The operand index order is fixed:

- GEMM: A=0, B=1, C=2;
- Attention: Q=0, K=1, V=2;
- MLP: input=0, up weight=1, down weight=2.

Ranges are fixed:

| Operand | Value |
|---|---|
| GEMM A, B | `u - 0.5` (approximately [-0.5, 0.5]) |
| Attention Q, K | `2u - 1` (approximately [-1, 1]) |
| Attention V | `u - 0.5` |
| MLP input | `u - 0.5` |
| MLP weights | `u - 0.5` (approximately [-0.5, 0.5]) |

Every value is rounded once to BF16 with round-to-nearest-even and is then the
exact input seen by both the implementation and the reference. The reference
converts the BF16 bit pattern back to FP32 before arithmetic; it never uses the
pre-rounding host value. Seeds, operand order, ranges, and BF16 rounding are
recorded in `correctness.json`.

#### 5.5.2 Test cases

| ID | Operator | Shape | Purpose |
|---|---|---|---|
| `gemm_aligned` | GEMM | M=N=K=128 | aligned tensor-core path |
| `gemm_tail` | GEMM | M=257, N=129, K=65 | non-multiple/tail handling |
| `attn_prefill` | Attention | B=1, H=2, Sq=Sk=32, D=16, non-causal | scaled QK, softmax, PV |
| `attn_decode` | Attention | B=3, H=2, Sq=1, Sk=37, D=16, non-causal | decode and tail KV |
| `attn_causal` | Attention | B=1, H=2, Sq=Sk=32, D=16, causal | only if causal mode is implemented |
| `mlp_prefill` | MLP | tokens=8, hidden=32, intermediate=64 | up GEMM, SiLU, down GEMM |
| `mlp_decode` | MLP | tokens=1, hidden=17, intermediate=33 | M=1 and non-aligned dimensions |

The attention reference is exactly
`softmax(QK^T / sqrt(D)) V`: it computes scores in FP32, multiplies by
`score_scale = 1/sqrt(D)`, rounds the scaled scores to BF16, applies the mask
(if any) before max/sum, computes max/sum and probabilities in FP32, rounds the
probabilities to BF16, and accumulates PV in FP32. This matches the declared
stage quantization; it is not a different mathematical operator.

The GEMM and MLP references use FP32 accumulation with a fixed row-major
`i, k, j` loop order (accumulate over `k` in increasing order). Attention uses
increasing KV index order. The reference itself is checked once against a
double-precision scalar implementation on a tiny case, requiring
`|ref_fp32 - ref_fp64| <= 1e-4 * max(1, |ref_fp64|)`; this validates the
reference without changing the declared FP32 reference result.

#### 5.5.3 Tolerances and comparison

Both implementation and reference outputs are BF16; for comparison they are
converted to FP32. A case passes only if every element is finite and satisfies:

```text
|actual - reference| <= atol + rtol * |reference|
```

| Case | atol | rtol |
|---|---:|---:|
| GEMM output | 1.0e-2 | 2.0e-2 |
| Attention QK scores (stage check) | 1.0e-2 | 2.0e-2 |
| Attention softmax probabilities (stage check) | 1.0e-3 | 1.0e-2 |
| Attention final output | 5.0e-3 | 2.0e-2 |
| MLP output | 2.0e-2 | 2.0e-2 |

Attention additionally requires every softmax row sum, computed from the BF16
probabilities in FP32, to satisfy `|sum - 1| <= 2.0e-2`. Any `NaN` or `Inf` in
an implementation output, reference output, or intermediate stage check is an
immediate failure. These tolerances are for BF16 output with FP32 accumulation;
FP16 or a different accumulation type requires new tolerances and review.

The test records, per case: worst absolute error, worst relative error, worst
normalized error `|a-r|/(atol + rtol*|r|)`, number of violations, row-sum
error, and finite counts. The first ten violations are printed with index and
values; all violations are counted.

#### 5.5.4 Reduction-order sensitivity and determinism

For each case the reference is computed twice, accumulating `k` in forward and
reverse order. If the two references differ by more than the case tolerance,
the input scale or tolerance is inadequate and the test fails. The GPU
implementation is executed three times with identical inputs and configuration;
the three BF16 outputs must be bit-identical. A bitwise difference is reported
as `nondeterministic_reduction` and blocks the pilot until a deterministic
algorithm is pinned and documented. This does not require matching the CPU
reference bitwise; the tolerance covers library reduction order.

#### 5.5.5 Command, output, and exit codes

The implementation milestone must provide the `phase1_operator_correctness`
target and run:

```bash
cmake --build build -j"$(nproc)" --target phase1_operator_correctness
./build/tests/phase1/phase1_operator_correctness \
  --json reports/phase1/correctness.json
```

| Exit | Meaning |
|---:|---|
| 0 | all cases pass, all outputs finite, all repeats bit-identical |
| 1 | numerical mismatch, non-finite value, row-sum failure, or nondeterministic reduction |
| 2 | build, device, library, or output-file environment failure |
| 3 | an implemented case is unsupported or absent |

`correctness.json` records the git commit, GPU/driver/CUDA/cuBLAS versions,
each case's shape, seeds, operand ranges, tolerances, max errors, violation
counts, bit-identical repeat result, and the exit code. The file is committed
as small evidence; raw logs go under `reports/phase1/logs/`. The exact command
and exit code are echoed into `review_checkpoint.md` before the pilot.

## 6. Schema Extension (Design Only)

The existing v1 schema remains valid and must keep working. M1 proposes a v2
config schema, `bubblescope.benchmark_config.v2`, with a type-specific
`workload` object:

```json
{
  "schema": "bubblescope.benchmark_config.v2",
  "benchmark": "gemm_4096_bf16",
  "run_id": "gemm_4096_bf16_both_00",
  "workload": {
    "type": "gemm",
    "implementation": "cublasLt",
    "data_type": "bf16",
    "layout": "row_major",
    "m": 4096, "n": 4096, "k": 4096,
    "compute_type": "fp32",
    "algorithm": {"selection": "heuristic", "expected_algo_id": null}
  },
  "execution": {"streams": 1, "mode": "serial"},
  "warmup_iterations": 50,
  "repetitions": 20,
  "phase_target_ms": 15.0,
  "instrumentation": {"activity": true, "pm_sampling": true},
  "sampling": {
    "interval_ns": 100000,
    "max_samples": 10000,
    "hardware_buffer_mb": 16,
    "metric_set": "gb10_phase0_single_pass_v1",
    "metrics_file": "data/phase0/processed/pm_sampling_metric_set_v1.txt",
    "trigger": "auto"
  }
}
```

Type-specific fields:

| Type | Required fields |
|---|---|
| `gemm` | `m`, `n`, `k`, `data_type`, `layout`, `implementation`, `compute_type` |
| `attention` | `variant` (`prefill`/`decode`), `batch`, `heads`, `q_seq`, `kv_seq`, `head_dim`, `data_type`, `implementation`, `softmax`, `causal`, `score_scale`, `scale_stage` |
| `mlp` | `variant`, `tokens`, `hidden`, `intermediate`, `data_type`, `activation`, `implementation` |
| `memory`, `tiny` | Existing v1 fields, unchanged |

Validation rules:

- unknown type, dtype, implementation, or missing shape field is exit 5;
- `data_type` is `bf16` for new operators; `fp16` is a later variant;
- `implementation` is a closed enum for M1: `cublasLt`,
  `cublas_batched_unfused`, `cublasLt+elementwise`;
- `causal` defaults to false but is recorded explicitly;
- for `attention`, `scale_stage` must be `qk_gemm_alpha` and `score_scale` must
  equal the FP32 value `1.0f/sqrtf((float)head_dim)` within one FP32 ULP
  (relative `2^-23`); the value is computed in FP32 and written to metadata, and
  a missing or different scale is exit 5;
- v1 configs are parsed by the v1 path and produce the same behavior as M0;
- M1 uses explicit `repetitions`; `0` remains auto-calibration for v1 but is
  not used for formal operator cells.

The output metadata gains an `operator` object:

```json
"operator": {
  "class": "gemm",
  "variant": "gemm_4096_bf16",
  "implementation": "cublasLt",
  "library_version": "13.1.1.3",
  "api": "cublasLtMatmul",
  "data_type": "bf16",
  "compute_type": "fp32",
  "layout": "row_major",
  "shape": {"m": 4096, "n": 4096, "k": 4096},
  "algorithm": {"algo_id": "0x...", "workspace_bytes": 0, "attributes": {}},
  "analytical_flops": 137438953472,
  "allocation_bytes": 100663296,
  "expected_kernel_stages": ["gemm"]
}
```

For attention, the `operator` object must also contain the exact identity:

```json
"attention": {
  "formula": "softmax(Q*K^T/sqrt(D))*V",
  "score_scale": 0.0883883461356163,
  "score_scale_hex": "0x3db504f3",
  "scale_stage": "qk_gemm_alpha",
  "scale_dtype": "fp32",
  "head_dim": 128,
  "softmax": "custom_cuda_rowwise_fp32",
  "causal": false
}
```

For the matrix's `D=128`, the FP32 value of `1.0f/sqrtf(128.0f)` is
`0.0883883461356163` (`0x3db504f3`). The value is written from the same FP32
computation used for the GEMM alpha, not copied by hand from a table. Metadata
and the naive reference must agree on this value. Note that the double-precision
value `0.08838834764831845` is not the FP32 alpha and must not be used.

CMake changes required for implementation: link `cublas` and `cublasLt`,
include their headers, and add the new workload sources. No dependency is added
in this design milestone.

## 7. Experiment Flow

### 7.1 Stage 0 - offline preparation (this milestone)

- Write this design and the three companion documents.
- Do not modify runner, workloads, or collectors.
- Do not run GPU experiments.

### 7.2 Stage 1 - implementation and pilot (future, after approval)

- Implement schema v2, operator workloads, metadata extension, monitor, and
  analysis script.
- Build and run unit tests: GEMM/attention/MLP correctness against small CPU or
  naive CUDA references; config rejection tests; one run per mode.
- Pilot 2-3 runs per config/mode to measure actual per-block duration and
  select fixed repetitions. Pilot data is exploratory and is not used as the
  formal result.
- Resolve whether the cuBLASLt heuristic is stable; record the decision.

### 7.3 Stage 2 - formal matrix (future, after approval)

- Run every primary config in all four modes, interleaved, with rotated order.
- Target at least 10 valid runs per config/mode cell, plus up to 20% spare for
  contamination rejection.
- Run the per-run validator; reject contaminated or invalid runs under the
  documented rules; retain all raw data.
- Run the profile builder and produce per-operator JSON plus summary tables.

### 7.4 Stage 3 - review

- Codex reviews design before Stage 1 and evidence before acceptance.
- Any P0 review issue pauses dependent experiments.
- Phase 2 does not start in this milestone.

## 8. Analysis and Phase 2 Handoff

### 8.1 Statistics

- Per run: kernel composition, per-kernel duration median/p95, phase duration,
  PM valid-window count/ratio, metric medians/p95/IQR, effective clock.
- Per cell: median and IQR of run medians, bootstrap 95% confidence interval,
  95th percentile, and coefficient of variation.
- Comparisons: per-run median distributions, bootstrap CI of the ratio or
  difference, Mann-Whitney U for unpaired cells, effect size (Cliff's delta or
  ratio). Window-level p-values are not used because windows within a run are
  not independent.
- Outliers are reported, not deleted, unless a pre-declared validity gate fails.
- No "fastest run" selection. Exclusions require a rule and are counted.

### 8.2 Normalization

Because clock state varies, the primary derived features are:

- `active_fraction = sm__cycles_active.avg / sm__cycles_elapsed.avg`;
- `effective_clock_ghz = sm__cycles_elapsed.avg / window_ns`;
- `lts_sectors_per_kcycle = lts__t_sectors.sum / (sm__cycles_elapsed.avg/1000)`;
- `l1tex_sectors_per_kcycle` and `l1tex_miss_per_kcycle` analogously;
- cache hit rates as reported (LTS only in interpretation).

Absolute per-window counts remain available, but cross-class comparisons use
per-cycle features and per-run distributions.

### 8.3 Operator profile record

Proposed `bubblescope.operator_profile.v1`:

```json
{
  "schema": "bubblescope.operator_profile.v1",
  "operator_class": "attention",
  "variant": "attn_prefill_s2048_bf16",
  "implementation": {
    "name": "cublas_batched_unfused",
    "library": "cuBLAS 13.1.1.3",
    "softmax": "custom_cuda_rowwise_fp32",
    "causal": false,
    "is_fused_attention": false
  },
  "shape": {"batch": 1, "heads": 32, "q_seq": 2048, "kv_seq": 2048,
            "head_dim": 128},
  "identity": {
    "formula": "softmax(Q*K^T/sqrt(D))*V",
    "score_scale": 0.0883883461356163,
    "score_scale_hex": "0x3db504f3",
    "scale_stage": "qk_gemm_alpha",
    "scale_dtype": "fp32",
    "causal": false
  },
  "dtype": {"input": "bf16", "accumulate": "fp32", "output": "bf16"},
  "execution": {"streams": 1, "mode": "serial", "repetitions": 4,
                "phase_ms": 0.0, "warmup_iterations": 20},
  "kernels": {
    "names": [], "counts": {}, "duration_us": {},
    "composition_fraction": {}, "composition_stable": true
  },
  "pm": {
    "valid_windows": 0, "valid_ratio": 0.0,
    "metrics": {}, "derived": {}
  },
  "clock": {"effective_clock_ghz": 0.0, "state": "unknown"},
  "overhead": {"activity_phase_ratio": null, "pm_wall_ratio": null},
  "quality": {"flags": [], "inside_kernel_fraction": 0.0,
              "tenant_contaminated": false, "pm_one_pass": true},
  "environment": {"gpu": "GB10", "driver": "580.178.04",
                  "cuda": "13.0", "cupti": "2025.3.1"},
  "evidence": {"root": "data/phase1/operator/...", "config_sha256": "",
               "run_ids": []}
}
```

Phase 2 consumes the record as a distribution, not a hard threshold. The
feature vector is:

`active_fraction`, `effective_clock_ghz`, `lts_sectors_per_kcycle`,
`lts_hit_rate`, `l1tex_sectors_per_kcycle`, `l1tex_miss_per_kcycle`,
`tensor_pct_exploratory`, `kernel_duration_us`, and `kernel_composition`.
No DRAM feature exists.

## 9. Findings, Hypotheses, and What Is Not Claimed

### 9.1 Measured facts carried from M0

- PM Sampling is device-level and ~100 us; sample 0 is a startup anomaly.
- PM lifecycle costs about 19-24 ms and roughly doubles the runner-measured
  wall (which excludes final serialization; M0 did not measure full process
  exit-to-exit wall).
- Activity adds 1.06-1.07x wall for compute/memory and 1.46x phase for tiny.
- Most 100 us windows span multiple kernels; `inside_kernel` is rare.
- l1tex hit rate is workload-dependent; gpc metric stays zero.
- No DRAM metrics exist.
- A co-tenant vLLM can distort phase timing by about 2x.

### 9.2 Planning hypotheses (unverified until pilot)

| ID | Hypothesis | Why it matters |
|---|---|---|
| H1 | GEMM kernel time scales with `2*M*N*K` within a clock state | Repetition selection |
| H2 | Attention prefill is softmax/memory-traffic significant, not only GEMM | Implementation-specific profile |
| H3 | Decode attention and decode MLP are weight/KV-read dominated | Class separation |
| H4 | MLP composition is three stages and stable across runs | Not a single GEMM |
| H5 | Per-cycle LTS sector rate separates streaming from compute-heavy classes better than raw counts | Clock bias control |
| H6 | Tensor metric is nonzero on tensor-core paths but remains exploratory | Metric confidence |

These are labeled `ASSUMPTION` in the findings log until measured.

### 9.3 What is explicitly not claimed

- No per-kernel PM attribution.
- No DRAM read/write bandwidth, no memory-controller utilization.
- No occupancy, warp-stall, or instruction-level metric.
- No claim that the unfused attention is FlashAttention or production-equivalent.
- No claim that one class is universally faster; only documented conditions.
- No hardware peak or specification number from these measurements.
- No Phase 2 classifier or bubble detector.

## 10. Threats to Validity and Mitigations

| Threat | Effect | Mitigation |
|---|---|---|
| Clock state drift | Absolute times and per-cycle rates shift | Sustained warm-up; record effective clock; per-cycle normalization; clock-stability gate |
| Co-tenant GPU work | Inflates or perturbs phase times | Pre/post snapshots and per-run `pmon`; reject/rerun; retain raw; report exclusion rate |
| PM overhead | Alters measured phase | Compare all four modes; report overhead; use `none`/`activity` for timing |
| Activity overhead on many kernels | Inflates phase | Report per-class ratio; mark Activity timing unsuitable above threshold |
| PM window spans kernels | Mixed resource signal | Fixed composition; report composition fractions; no attribution |
| Short kernels | Few inside-kernel windows | Flag `low_kernel_resolution`; only class-level metrics |
| cuBLAS heuristic changes | Hidden algorithm change | Pin and verify `algo_id`; fail on mismatch |
| Cache warm state from repetition | Optimistic steady-state | Document; same repetition structure across modes; no cold-cache claim |
| Unified memory page migration | First-touch cost | Device allocations, initialization and warm-up before measurement |
| Small sample count | Wide CI | >=10 runs/cell, >=100 valid windows/run, bootstrap CI |
| Shape cherry-picking | Biased comparison | Pre-registered matrix; pilot adjustments documented; all runs retained |

## 11. Deliverables and Non-Goals

Deliverables of this design milestone:

1. this document;
2. the workload matrix;
3. the metric policy for M1;
4. the validation and acceptance protocol;
5. findings-log, status, checkpoint, manifest, and command-history updates;
6. commit and push on `phase1/operator-microbench`, then stop for review.

Non-goals: implementing the operator workloads, running the matrix, modifying
Phase 0 collectors, installing cuDNN/PyTorch/CUTLASS, integrating LMTracer,
implementing a bubble detector, building a full kernel zoo, or entering Phase 2.

## 12. Open Questions for Review

1. Is an unfused cuBLAS + custom-softmax attention acceptable as the M1 "real
   Attention" baseline given the installed libraries, or must a fused library
   be installed under a separate approval?
2. Should the primary prefill attention be non-causal, causal, or both? This
   changes both work and the softmax traffic. The proposal is non-causal
   primary, causal diagnostic.
3. Is a request batch of 32 appropriate for decode attention, or should decode
   use `B=1` with a large `S_k`? Batch changes the KV-read pattern and is a
   workload choice, not a hardware property.
4. Are separate component diagnostics (QK/softmax/PV, up/SiLU/down) required in
   the formal matrix, or only when the module composition is ambiguous? The
   proposal is conditional, after the pilot.
5. Is a 10-20 ms phase always achievable for the large shapes, or may a cell
   use one 10-25 ms block with a documented exception? The proposal allows a
   documented exception only if no smaller shape preserves the class.
6. Is two-level (run then window) statistics sufficient, or does Codex require
   a mixed-effects model? The proposal avoids pseudo-replication with run-level
   distributions and bootstrap CI.
7. Should the Phase 2 profile be JSON only, or JSON plus a Parquet table? The
   proposal is JSON per operator, with CSV raw evidence; Parquet is a Phase 2
   choice.

Resolved by review: the contamination rule is no longer an open question. The
normative rule is in `P1-M1-validation.md` section 3.3: an external compute PID
with `sm >= 5%` **or** `mem >= 5%` in two consecutive monitor samples, a device
`utilization.memory` rise of more than 10 percentage points above the pre-run
baseline for two consecutive samples, an external memory change above 1 GiB,
or an external process start/stop during measurement rejects the run. A single
isolated threshold sample is flagged and rerun. The earlier `sm`-only wording
is superseded and must not be implemented. No reviewer decision remains open on
this baseline rule.

Questions 1-7 do not block the design milestone; they must be resolved before
the formal matrix.
