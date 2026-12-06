# Experiment Plan

Status: living document. Last revised 2026-12-06 (Phase 0 / M0).

Markers: VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. General Methodology

- Every configuration is warmed up before measurement.
- At least 10 valid repetitions per configuration unless a blocker is documented.
- Identical workload, identical binary flags, and stable environmental conditions across
  configurations.
- Report median and P95, not only the mean.
- Record clock/temperature drift; GB10 exposes no user power limit and no memory clock.
- Raw data and commands are preserved (`data/phase0/raw/`, `reports/phase0/command_history.log`).
- Failed runs are recorded, not deleted.

**LIMITATION:** DGX Spark GB10 is a unified-memory SoC. Host-side activity can perturb
device-side memory metrics, so background load must be controlled and reported.

## 2. Phase 0 — GB10 Hardware Feasibility Spike

### 2.1 Environment Inspection (M1)

Commands: `nvidia-smi`, `nvidia-smi -q`, `nvcc --version`, `nsys --version`, `ncu --version`,
`uname -a`, OS release, compiler versions, CUPTI header/library discovery.

Checks:

- GPU model, compute capability, driver, CUDA, CUPTI version.
- Presence of `cupti.h`, `cupti_activity.h`, `cupti_pmsampling.h`, `cupti_pcsampling.h`,
  `cupti_profiler_target.h`.
- Distinguish Activity / PM Sampling / PC Sampling / Range Profiling / Nsight Compute.

Output: `reports/phase0/environment_report.md`.

### 2.2 Metric Capability Inventory (M2)

Sources, in order of authority:

1. Installed CUPTI headers (`cupti_pmsampling.h`, metric enums).
2. Official CUDA 13.0 / CUPTI 2025.3 documentation and samples in
   `/usr/local/cuda-13.0/extras/CUPTI/samples`.
3. Runtime enumeration through the PM Sampling API.
4. `ncu --query-metrics` (Nsight Compute capability, **not** a PM Sampling support list).

Deliverables: `gb10_metric_capability.md`, `gb10_metric_inventory.csv`,
`gb10_metric_inventory.json`.

Required distinctions per metric: PM Sampling / Range Profiling / PC Sampling / Nsight only /
unsupported / unconfirmed. Also record single-pass metric-set membership.

### 2.3 CUPTI Activity Collector (M3)

Minimal C++/CUDA program:

- CUDA context + CUPTI Activity init.
- Buffer callback registration, correct buffer completion handling.
- Kernel records: name, GPU start/end ns, stream, correlation ID, grid/block.
- Runtime/driver API records where available.
- Dropped-record accounting; clean shutdown.

Output: `data/phase0/processed/activity_trace.csv`, validation report. No artificial
synchronization inside timed regions.

### 2.4 CUPTI PM Sampling Collector (M4)

- Verify API against installed header and samples first.
- Initialize, choose a supported single-pass metric set (SM + Tensor/DRAM if available),
  configure a reasonable interval, start, run workload, stop, decode buffers.
- Check buffer overflow / dropped samples.
- Minimum viable metric set takes priority over breadth.

Output: `data/phase0/processed/pm_sampling_trace.csv`, validation report.

### 2.5 Dual Collection and Alignment (M5)

Controlled workload:

- Phase A: compute-heavy kernel.
- Phase B: memory-heavy kernel.
- Phase C: explicit GPU work gap, with reliable host-side boundary markers.

Critical: distinguish host-injected delay from genuine GPU-internal bubbles.

Four configurations: no profiling; Activity only; PM Sampling only; Activity + PM Sampling.
>= 10 valid repetitions each after warmup.

Questions to answer with evidence:

- Can both APIs coexist in one process?
- Are there initialization conflicts?
- What are the timestamp domains of Activity and PM Sampling?
- Is calibration/offset needed, and what is the residual error?
- Sample latency, buffer overflow, lost samples?
- Do samples map to kernel execution intervals?
- Are metric changes across phases interpretable?

Overlap rule: when kernels overlap, PM samples are device/execution-group level; never
force single-kernel attribution.

Output: `aligned_trace.csv`, `timestamp_alignment.md`.

### 2.6 Deep Profiling Capability Survey (Task 6)

Determine, without mandating implementation:

- PC Sampling support and API version; PC/scheduler-state and warp-stall availability.
- Continuous vs kernel-serialized modes; concurrency preservation and per-kernel attribution
  trade-offs (they are not both fully available at once).
- Range Profiling: single-kernel or user-defined range collection; replay effects on
  continuous execution state.

Output: `deep_profiling_capability.md`.

### 2.7 Overhead Evaluation (Task 7)

Configurations: none, Activity, PM Sampling, both. >= 10 valid runs each.
Statistics: median, P95, execution-time overhead, sample counts, dropped records, variance,
anomalies. Control warmup, clocks, temperature, background load.

Output: `overhead_evaluation.md`.

### 2.8 Final Verdict (Task 8)

`final_feasibility_report.md` must answer the 14 questions in the project brief and end with
PASS / PARTIAL PASS / BLOCKED, each backed by code, logs, and data.

## 3. Later Phases (planned, not executed now)

### Phase 1 — Operator Microbenchmark and Resource Characterization

- Microbenchmarks for representative operator classes (compute-bound, memory-bound,
  tensor-core, reduction, elementwise, attention-like).
- Per-operator resource profiles from PM Sampling; identify stable signatures.
- Control: shapes, occupancy, stream count.
- Exit: reproducible operator profile table with variance bounds.

### Phase 2 — Transition and Concurrent Benchmarking

- Predecessor effects, cache-state transitions, homogeneous/heterogeneous concurrency.
- Control: pair ordering, overlap fraction, repetition.
- Exit: measured context-effect deltas with confidence intervals.

### Phase 3 — Profiling Collection and Semantic Mapping

- Fuse timeline + PM Sampling (+ PC Sampling where available), align clock domains,
  map raw kernels to semantic operators.
- Exit: aligned, validated fused trace pipeline.

### Phase 4 — Bubble Detection and Root Cause Attribution

- Detection algorithms; context-aware baselines; attribution with falsifiable evidence.
- Exit: detection/attribution accuracy on controlled cases.

### Phase 5 — Real Workload Evaluation

- End-to-end evaluation on real DL workloads; overhead and usefulness assessment.
- Exit: thesis evaluation results.

## 4. Controls and Confounders

| Confounder | Control |
|---|---|
| Clock/thermal drift | warmup, fixed order, monitor clocks/temp |
| Background GPU work | verify no other processes (`nvidia-smi`) |
| Host memory traffic (UMA) | pin workload, monitor host load, document |
| Profiler perturbation | four-configuration comparison |
| Replay-induced serialization | never treat replay timings as concurrency |
| Order effects | interleave or randomize configuration order where feasible |

## 5. Statistics and Reporting

- Report n, median, P95, min/max, and dispersion.
- Report failed/dropped runs and why.
- Report the commit hash and exact commands for every experiment table.
