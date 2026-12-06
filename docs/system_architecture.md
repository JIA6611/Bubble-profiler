# System Architecture

Status: living design document. Last revised 2026-12-06 (Phase 0 / M0).

All statements are marked VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.

## 1. Long-Term Architecture

```text
┌─────────────────────────────────────────────────────────────────────┐
│                        Experiment Drivers                           │
│   operator microbenchmarks · context benchmarks · real workloads    │
└───────────────┬───────────────────────────────┬─────────────────────┘
                │                               │
        ┌───────▼────────┐              ┌───────▼────────────┐
        │ CUPTI Activity │              │  CUPTI PM Sampling │
        │  (timeline)    │              │ (device metrics)   │
        └───────┬────────┘              └───────┬────────────┘
                │  kernel start/end,            │  periodic hardware
                │  stream, correlation          │  samples + timestamps
                └───────────────┬───────────────┘
                                │
                    ┌───────────▼────────────┐
                    │  Semantic Mapping &    │
                    │  Time Alignment        │
                    │  (clock domain, offset,│
                    │   error bound)         │
                    └───────────┬────────────┘
                                │
                    ┌───────────▼────────────┐       ┌──────────────────┐
                    │  Multi-source Feature  │◄──────│ Operator resource │
                    │  Fusion                │       │ profiles (Phase1) │
                    └───────────┬────────────┘       └──────────────────┘
                                │
                    ┌───────────▼────────────┐
                    │  Bubble Detection      │
                    │  (temporal + resource) │
                    └───────────┬────────────┘
                                │
                    ┌───────────▼────────────┐
                    │  Root Cause Attribution│
                    └────────────────────────┘
```

## 2. Layers

### 2.1 Collection Layer

- **Activity collector (C++/CUPTI):** kernel and runtime/driver activity records; kernel name,
  GPU start/end, stream, correlation ID, grid/block.
- **PM Sampling collector (C++/CUPTI):** hardware-triggered periodic samples of a selected
  single-pass metric set; device-level scope.
- **Dual collector:** runs both in one process over a controlled workload.
- Optional later: PC Sampling (warp stall/scheduler state), Range Profiling (per-range metrics).

**VERIFIED:** all four headers exist in CUDA 13.0 (`cupti_activity.h`, `cupti_pmsampling.h`,
`cupti_pcsampling.h`, `cupti_range_profiler.h`).

### 2.2 Normalization Layer

Outputs a stable schema:

```text
kernel_id, name, stream_id, correlation_id, start_ns, end_ns, grid, block,
timestamp_domain, attribution_scope
```

- All timestamps in nanoseconds.
- Every row declares its clock domain; no implicit cross-source merging.
- Device-level samples carry `attribution_scope = device` (or execution-group).

### 2.3 Alignment Layer

Aligns PM samples to execution windows only after the timestamp relationship is measured.

**RECOMMENDATION:** use the CUPTI timestamp interface (if available in CUPTI 2025.3) or a
controlled calibration workload; do not assume two nanosecond counters share an epoch.

**LIMITATION:** with concurrent kernels, a device-level sample cannot be assigned to one kernel.
The aligned record must store the set of active kernels and streams, never a single kernel ID.

### 2.4 Feature / Profile Layer

- Operator resource profiles from Phase 1 (per-operator reference activity).
- Context features: predecessor identity, concurrency degree, cache-state proxy, stream overlap.
- Temporal features: gap duration, launch spacing, dependency chain position.

### 2.5 Detection Layer

- Temporal bubble detector over the fused timeline.
- Resource-underutilization detector comparing observed metrics to context-appropriate profiles.
- Explicit distinction between "expected low utilization" and "anomalous low utilization".

### 2.6 Attribution Layer

Ranks candidate causes (launch starvation, dependency, synchronization, cache interference,
resource contention) with evidence and confidence. Attribution must be falsifiable in later
experiments; Phase 0 does not implement it.

## 3. Phase 0 Slice

Phase 0 implements only:

```text
controlled CUDA workload  →  Activity collector
                          →  PM Sampling collector
                          →  timestamp alignment experiment
                          →  overhead measurement
                          →  capability inventory
```

No detection or attribution algorithm is implemented in Phase 0.

## 4. Data Contracts (draft)

### 4.1 Activity trace (`activity_trace.csv`)

Proposed fields (final schema fixed in M3): `record_type, start_ns, end_ns, duration_ns,
stream_id, correlation_id, kernel_name, grid_x/y/z, block_x/y/z, device_id, timestamp_domain`.

### 4.2 PM sampling trace (`pm_sampling_trace.csv`)

Proposed fields (final schema fixed in M4): `sample_index, timestamp_ns, timestamp_domain,
metric_set_id, metric_name, value, sample_scope, overflow_flag`.

### 4.3 Aligned trace (`aligned_trace.csv`)

Required minimum per the project brief: `window_start, window_end, pm_sample_timestamp,
active_kernel_names, active_stream_ids, sm_metric, tensor_metric, dram_metric,
alignment_status, attribution_scope`.

Missing metrics are emitted empty with a reason in the report, never fabricated.

## 5. Component Boundaries and Ownership

- Collectors are standalone executables; they do not depend on PyTorch.
- Analysis is Python reading committed/checksummed CSVs.
- Each milestone's code builds independently at its commit.
- Reviewer (Codex) reads pushed commits; the working tree is owned by the executing agent.

## 6. Open Questions for Phase 0

- OQ1: Does GB10 support CUPTI PM Sampling at all, and with which metric sets? (ASSUMPTION: yes)
- OQ2: Do Activity and PM Sampling share a timestamp domain, or is an offset required?
- OQ3: Does enabling both collectors in one process cause API conflicts or record loss?
- OQ4: What is the measurable overhead of each configuration?
- OQ5: Which metrics are genuinely single-pass versus requiring Range Profiling?
- OQ6: Are PC Sampling continuous and kernel-serialized modes both available on GB10?

Answers become inputs to the Phase 1 architecture.
