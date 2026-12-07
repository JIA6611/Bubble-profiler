# P1-M1 - Operator Workload Matrix

Status: design proposal, not executed. Date: 2026-12-07.
Companion: `docs/phase1/P1-M1-design.md`, `P1-M1-metrics.md`,
`P1-M1-validation.md`.

All durations below marked **H** are planning hypotheses, not measurements.
They are used only to choose pilot repetitions. The pilot measures actual
per-block duration and fixes the formal repetitions; every adjustment is
recorded before the formal matrix.

## 1. Common Execution Contract

| Item | Value |
|---|---|
| Streams | 1 explicitly created non-default application stream; record its stable CUPTI stream ID (not assumed `0`) |
| Execution mode | serial |
| Primary dtype | BF16 input/output, FP32 compute/accumulation |
| Phase target | 10-20 ms |
| Repetitions | explicit, fixed per config; never auto-calibrated in the formal matrix |
| Warm-up | identical across the four modes; target 0.3-0.5 s of identical blocks |
| Modes | `none`, `activity`, `pm`, `both` |
| Valid runs per cell | >=10, target 12 (20% spare for contamination) |
| Order | interleaved by config and mode; rotated starting cell |
| Run ID | unique per run: `<config_id>_<mode>_<iteration>_<UTCstamp>` |

`run_id` must be unique per run. Because the v1 runner takes `run_id` from the
config, the M1 driver writes a per-run config or passes a `--run-id` override
(implementation choice). Reusing a `run_id` across runs is a validation
failure.

The warm-up and measurement enqueue only the operator block. No allocation,
initialization, handle creation, heuristic query, workspace allocation,
synchronization, printing, or file I/O occurs inside the measurement loop.
One device synchronization is allowed after the enqueue loop.

## 2. Primary Matrix

| ID | Class | Variant | Implementation | Shape | Analytical work | Allocation footprint | Block composition (expected) | Pilot reps **H** | Warm-up blocks **H** |
|---|---|---|---|---|---|---|---:|---:|
| `gemm_2048_bf16` | GEMM | short | cuBLASLt, row-major, BF16/FP32/BF16 | M=N=K=2048 | 17.18 GFLOP | A/B/C 24 MiB total | 1 cuBLASLt kernel (1-4 allowed, stable) | 120 | 3000 |
| `gemm_4096_bf16` | GEMM | medium | same | 4096 | 137.44 GFLOP | 96 MiB | 1 cuBLASLt kernel (1-4 stable) | 20 | 500 |
| `gemm_8192_bf16` | GEMM | large | same | 8192 | 1099.51 GFLOP | 384 MiB | 1 cuBLASLt kernel (1-4 stable) | 3 | 80 |
| `attn_prefill_s1024_bf16` | Attention | prefill | cuBLAS batched unfused + custom softmax | B=1, H=32, Sq=Sk=1024, D=128, non-causal | 17.18 GFLOP | QKV 25.2 + scores 64 + out 8.4 MiB | QK GEMM stage, softmax kernel, PV GEMM stage | 14 | 400 |
| `attn_prefill_s2048_bf16` | Attention | prefill | same | B=1, H=32, Sq=Sk=2048, D=128, non-causal | 68.72 GFLOP | QKV 50.3 + scores 256 + out 16.8 MiB | QK, softmax, PV | 4 | 120 |
| `attn_decode_b32_sk1024_bf16` | Attention | decode | same | B=32, H=32, Sq=1, Sk=1024, D=128 | 0.54 GFLOP | Q 0.25 + KV 512 + scores 2 + out 0.25 MiB | QK, softmax, PV | 5 | 150 |
| `mlp_prefill_m4096_bf16` | MLP | prefill | cuBLASLt + SiLU elementwise | M=4096, H=4096, I=11008 | 738.73 GFLOP | weights 172 + activation 86 MiB | up GEMM, SiLU kernel, down GEMM | 3 | 100 |
| `mlp_decode_m1_bf16` | MLP | decode | same | M=1, H=4096, I=11008 | 0.18 GFLOP | weights 172 MiB | up GEMM, SiLU, down GEMM | 12 | 400 |
| `memory_16m_fp32` | Memory | streaming | M0 grid-stride RMW | 512x256, 16 MiB | n/a | 16 MiB | 1 memory kernel | 120 | 1000 |
| `tiny_lowgrid_fp32` | Tiny | launch-bound | M0 low-grid | 8x32, 64 iters | n/a | 1 MiB | 1 tiny kernel | 5000 | 50000 |

Notes:

- GEMM allocations are `M*K + K*N + M*N` BF16 elements; 2048 = 24 MiB,
  4096 = 96 MiB, 8192 = 384 MiB.
- Attention allocation includes Q, K, V, scores, and output. The score buffer
  dominates at large sequence length: 1024 -> 64 MiB, 2048 -> 256 MiB,
  4096 -> 1024 MiB.
- Decode attention is intentionally memory/KV-read dominated: 512 MiB of K and V
  are read per block while analytical FLOPs are only 0.54 GFLOP. This is a
  workload property, not a hardware claim.
- MLP weights are `2*H*I` BF16 bytes = 172 MiB; the decode variant re-reads
  them each block.
- Memory and Tiny reuse the validated M0 matrix parameters. Their phase
  durations in M0 were 11.8-12.6 ms and 10.6-16.0 ms respectively.
- `gemm_8192` is the first shape to drop if the pilot finds a block >8 ms. The
  fallback is `M=N=K=6144` (463.86 GFLOP, 216 MiB), with the change recorded
  before the formal matrix.
- If the pilot finds a block >20 ms, the shape is reduced. If no smaller shape
  preserves the operator class, the cell may use one 10-25 ms block with a
  documented exception; this is not the default.

## 3. Type-Specific Records

### 3.1 GEMM

| Field | Value |
|---|---|
| API | `cublasLtMatmul` |
| Library | cuBLASLt 13.1.1.3 |
| Layout | `CUBLASLT_ORDER_ROW` |
| A | `[M,K]`, ld=K |
| B | `[K,N]`, ld=N |
| C | `[M,N]`, ld=N |
| Transposes | none in the row-major view |
| Compute | `CUBLAS_COMPUTE_32F` |
| Scale | `CUDA_R_32F`, alpha=1, beta=0 |
| Workspace | allocated once, size recorded |
| Algorithm | heuristic first, selected `algo_id` pinned and verified |
| Initialization | deterministic BF16 values in a documented range, seed recorded |
| Correctness | `phase1_operator_correctness` cases `gemm_aligned` and `gemm_tail` against the FP32 reference and BF16 tolerances in design section 5.5 |

If the heuristic returns multiple candidates, the first valid candidate is used
and its ID is recorded. All candidate IDs and workspace sizes are retained in
the pilot log. A formal run whose selected ID differs from the pinned ID is
invalid.

### 3.2 Attention

| Field | Value |
|---|---|
| Implementation label | `cublas_batched_unfused` |
| QK / PV | `cublasGemmStridedBatchedEx`, BF16/FP32/BF16 |
| Normalization | `softmax(QK^T / sqrt(D))`; QK GEMM `alpha = 1/sqrt(D)`, FP32 scale applied in the QK epilogue; PV alpha=1 |
| Scale metadata | `score_scale = 1/sqrt(head_dim)` and `scale_stage = qk_gemm_alpha` required and checked |
| Softmax | custom CUDA row-wise kernel over scaled BF16 scores, FP32 max/sum, BF16 output |
| Batch/head mapping | `B*H` independent matrices; strides recorded |
| Prefill | `Sq=Sk`, non-causal primary; causal diagnostic optional |
| Decode | `Sq=1`, `B=32`, `Sk=1024` |
| Correctness | `attn_prefill`/`attn_decode` (and `attn_causal` if enabled) against the scaled FP32 reference and BF16 tolerances in design section 5.5 |
| Claim boundary | not FlashAttention, not cuDNN, not a fused production kernel |

The module block is QK -> softmax -> PV. Activity should show all three stages.
The exact kernel names are recorded, not hardcoded, because cuBLAS may split a
batched GEMM into multiple launches. Composition stability is required; exact
count is not.

If the module composition is ambiguous (for example, QK and PV kernels have
indistinguishable names and variable counts), the conditional diagnostic
workloads in section 4 resolve stage duration. PM values remain module-level.

### 3.3 MLP

| Field | Value |
|---|---|
| Implementation label | `cublasLt+elementwise` |
| Up GEMM | `[M,H] x [H,I]`, BF16/FP32/BF16, cuBLASLt |
| Activation | SiLU, FP32 math, BF16 output, custom kernel |
| Down GEMM | `[M,I] x [I,H]`, BF16/FP32/BF16, cuBLASLt |
| Bias | none in the primary variant |
| Correctness | `mlp_prefill`/`mlp_decode` against the FP32 three-stage reference and BF16 tolerances in design section 5.5 |
| Claim boundary | the MLP is the three-stage module, never one GEMM |

The MLP config must contain an explicit activation kernel. A run whose Activity
trace contains only GEMM kernels is invalid: it means the activation was fused
or skipped, which changes the implementation identity.

## 4. Conditional Diagnostics

These are run only if the pilot cannot establish module composition, or if
Codex requests stage-level characterization. They are never substituted for the
module baseline.

| ID | Component | Shape | Modes | Runs/cell |
|---|---|---|---|---:|
| `diag_attn_qk_s2048` | QK only | B=1,H=32,Sq=Sk=2048,D=128 | activity, pm | 8 |
| `diag_attn_softmax_s2048` | softmax only | B=1,H=32,Sq=Sk=2048 | activity, pm | 8 |
| `diag_attn_pv_s2048` | PV only | B=1,H=32,Sq=Sk=2048,D=128 | activity, pm | 8 |
| `diag_mlp_up_m4096` | up GEMM only | M=4096,H=4096,I=11008 | activity, pm | 8 |
| `diag_mlp_silu_m4096` | SiLU only | M=4096,I=11008 | activity, pm | 8 |
| `diag_mlp_down_m4096` | down GEMM only | M=4096,I=11008,H=4096 | activity, pm | 8 |

Diagnostics use the same warm-up and phase-target rules. Their repetitions are
fixed in the pilot. A diagnostic result is labeled `component_only` and cannot
be reported as an Attention or MLP profile.

## 5. Matrix Size and Run Budget

| Stage | Configs | Modes | Runs/cell | Planned runs |
|---|---|---:|---:|---:|
| Pilot | 10 primary | 4 | 2 | 80 |
| Formal primary | 10 primary | 4 | 12 | 480 |
| Conditional diagnostics | 6 | 2 | 8 | 96 |
| Spare/rerun | - | - | up to 20% | <=96 |

The formal primary matrix is 10 cells x 4 modes x 12 = 480 runs. At an estimated
1-3 s per run (including Docker startup for PM modes), the expected wall time is
roughly 15-40 minutes, excluding interruptions. This is an estimate, not a
measured duration. The matrix is not launched in this milestone.

## 6. Outputs per Run

Each run directory must contain the M0 contract:

```text
RUN_DIR/
├── run_metadata.json
├── workload_phases.csv
├── activity_trace.csv        # activity / both
├── pm_sampling_trace.csv     # pm / both
├── run_summary.json
├── operator_metadata.json    # M1 addition (or merged into run_metadata)
├── interference_monitor.csv  # M1 addition
└── logs/runner.log
```

Derived files are written by analysis, never by the runner:

```text
aligned_trace.csv             # both only
validation.json
profile.json
```

Raw files are immutable. Rejected runs remain under the same evidence root with
their validation record; they are not deleted or overwritten.

## 7. Pilot Decision Rules

The pilot is exploratory and is retained, but it is not the formal result.

| Observation | Action |
|---|---|
| Block duration gives 10-20 ms with a sensible rep count (>=2 for modules) | Freeze reps |
| Block duration <1 ms and reps >2000 | Increase shape one step; if still too short, keep and flag `many_small_blocks` |
| Block duration >8 ms for GEMM 8192 | Drop to GEMM 6144 |
| Block duration >20 ms | Reduce shape; if unavoidable, one-block exception with review |
| Selected cuBLASLt algo ID changes between pilot runs | Try pinned algo; otherwise fall back to `cublasGemmEx` and document opaque algorithm |
| Composition varies between runs | Increase repetitions; if still unstable, run diagnostics and flag |
| `inside_kernel` fraction <5% | Flag `low_kernel_resolution`; report only class-level metrics |
| Contamination in >20% of pilot runs | Pause; reschedule; report environment blocker |

Every pilot decision is written to the checkpoint before the formal matrix.

## 8. Formal Command Plan (Not Executed)

The implementation milestone will provide scripts analogous to M0:

```bash
# build
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"

# unit/config tests
python3 tests/phase1/test_operator_configs.py \
  build/src/phase1/runner/benchmark_runner
cmake --build build -j"$(nproc)" --target phase1_operator_correctness
./build/tests/phase1/phase1_operator_correctness \
  --json reports/phase1/correctness.json
# expected exit code: 0; 1 = numeric/determinism failure; 2 = environment; 3 = unsupported

# pilot (exploratory, retained)
scripts/phase1/run_operator_matrix.sh --stage pilot --iterations 2

# formal primary matrix, interleaved and rotated
scripts/phase1/run_operator_matrix.sh --stage formal --iterations 12

# validation and profile build
python3 scripts/phase1/validate_operator_matrix.py \
  --root data/phase1/operator/<UTC>
python3 scripts/phase1/build_operator_profiles.py \
  --root data/phase1/operator/<UTC>
```

`pm` and `both` cells use the authorized privileged Docker route already
documented in `docs/phase1/execution_protocol.md`. No driver, clock, power,
profiling-permission, or system configuration is changed.

These commands are the intended interface, not an executed result. Script names
may change during implementation; the matrix and acceptance rules may not
change silently.
