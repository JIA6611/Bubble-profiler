# Research Scope

Status: living document. Last revised 2026-12-06 (Phase 0 / M0).

| Marker | Meaning |
|---|---|
| VERIFIED | Reproduced on the DGX Spark with logs/artifacts. |
| ASSUMPTION | Believed true, not yet proven on GB10. |
| RECOMMENDATION | Proposed design or next step. |
| LIMITATION | Known constraint of hardware, driver, API, or method. |

## 1. Problem Statement

Modern deep-learning workloads execute as long, continuously issued streams of GPU kernels.
GPUs are often reported as "busy" while significant time is lost to:

- gaps between kernels (temporal bubbles),
- kernels whose resource usage is far below what their semantics allow
  (resource underutilization), and
- performance changes caused by preceding or concurrent kernels
  (context interference).

Existing profilers expose raw timelines and counters, but they do not answer *whether* an
observed pattern is a removable bubble and *why* it occurred in a given execution context.
BubbleScope targets the detection and attribution problem, with execution context as a
first-class signal.

## 2. Core Concepts

### 2.1 Temporal Bubble

A real execution gap on the GPU timeline, for example:

- CPU launch delay (submission starvation),
- stream dependency waits,
- explicit/implicit synchronization,
- insufficient work supply to keep the device busy.

**VERIFIED:** CUPTI Activity provides kernel start/end timestamps and stream IDs, which is the
required substrate for measuring inter-kernel gaps. (Header check only in M0; end-to-end
validation is Phase 0, M3.)

### 2.2 Resource Underutilization

A running kernel whose actual resource activity deviates from a context-appropriate reference,
e.g. low SM activity, tensor-core activity, memory-pipeline activity, or scheduler activity.

Important: **low utilization is not automatically a bubble.** A memory-bound kernel is not
supposed to sustain high tensor-core activity. Utilization must be judged against the
operator's resource profile and its execution context.

**ASSUMPTION:** PM Sampling on GB10 will expose enough device-level metric coverage
(SM/Tensor/DRAM/L2/warp-state) to support this analysis. Not yet tested.

### 2.3 Context Interference

Effects of the execution environment on a kernel:

- preceding-kernel effects and cache-state changes,
- L2 residency/cache-state shifts,
- homogeneous concurrent kernels,
- heterogeneous concurrent kernels,
- shared-resource contention,
- GB10 unified-memory CPU–GPU bandwidth contention.

**LIMITATION (VERIFIED platform property):** GB10 is a unified-memory SoC. CPU and GPU share
memory bandwidth, so "GPU memory throughput" is not independent of host activity. Any memory
analysis must account for this, and `nvidia-smi` does not expose GPU memory clocks.

## 3. Research Questions

RQ1. Can temporal bubbles be detected reliably from CUPTI Activity timelines without
instrumentation artifacts?

RQ2. Can device-level PM Sampling metrics be aligned to execution intervals with a measured,
documented error bound?

RQ3. Can resource underutilization be distinguished from semantically expected low utilization
using operator resource profiles?

RQ4. Do context features (preceding kernel, concurrency, cache state) measurably improve
detection and attribution over context-free baselines?

RQ5. What is the minimum profiling overhead configuration that still supports defensible
bubble attribution?

## 4. Scope Boundaries

In scope:

- GB10 single-device execution (DGX Spark).
- CUPTI-based collection (Activity, PM Sampling, and capability assessment of PC Sampling /
  Range Profiling).
- Algorithms over measured traces, validated with controlled microbenchmarks and later with
  real workloads.

Out of scope for now:

- Multi-GPU / multi-node collection.
- Changing driver or GPU clocks; power/clock manipulation.
- Nsight Compute replay timings as ground-truth execution time.
- Deep-learning framework instrumentation as the primary signal (PyTorch is not required
  for Phase 0).
- Productization, UI, or online serving integration.

## 5. Innovation Claims (to be tested, not assumed)

IC1. A context-aware operator resource profile improves the specificity of resource-bubble
detection versus static thresholds.

IC2. Fusing timeline-derived context (preceding/concurrent kernels) with PM Sampling and
warp-scheduling evidence yields attribution that neither source can produce alone.

IC3. Explicit, measured timestamp-domain alignment between Activity and PM Sampling makes
device-level counters usable for interval-level analysis with a quantified error bound.

These are hypotheses. Phase 0 tests the measurement substrate, not the claims.

## 6. Threats to Validity

- **Unified memory:** host traffic can perturb GPU memory metrics (VERIFIED platform property).
- **Device-level counters under concurrency:** PM Sampling cannot be attributed to one kernel
  when kernels overlap (API semantics).
- **Profiler overhead:** collection perturbs the timeline; overhead must be measured.
- **Replay:** Range Profiling/Nsight Compute may serialize and replay, changing concurrency.
- **Metric availability:** GB10 may not support every metric family; capability must be proven.
- **Clock/power variability:** GB10 exposes no user power limit and no memory clock in
  `nvidia-smi`; thermal/clock drift must be monitored and reported.

## 7. Success Definition

Phase 0 succeeds if the team can state, with evidence, what can and cannot be measured on GB10,
how well the two data sources align in time, and what overhead is paid. Algorithmic claims
(IC1–IC3) are evaluated in later phases.
