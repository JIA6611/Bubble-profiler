# Task 6 — Deep Profiling Capability Survey (GB10)

Date: 2026-12-07
Milestone: M7 (completes Task 6 under authorized privileged execution)
Verdict: **PASS** — PC Sampling and Range Profiling are both exercised at runtime
on GB10 under the privileged route; the non-root permission boundary is recorded.

## 1. Scope

Task 6 asks which deep-profiling mechanisms exist on GB10, how they differ from
PM Sampling and Activity, and which can actually run in this environment. The
survey covers CUPTI PC Sampling, CUPTI Range Profiling, SASS metrics, and the
Nsight Compute replay model. It does not mandate a full deep-profiling pipeline.

Execution context: `RmProfilingAdminOnly: 1` still denies non-root counter access.
The privileged runs use `docker run --rm --privileged --gpus all` with the host root
mounted read-only, explicitly authorized by the project owner on 2026-12-07. No
host driver or system configuration was changed.

## 2. Mechanisms and distinctions

| Mechanism | API | What it measures | Attribution unit | Replay? |
|---|---|---|---|---|
| CUPTI Activity | `cupti_activity.h` | kernel/memcpy/memset start, end, stream, correlation | per record | No |
| CUPTI PM Sampling | `cupti_pmsampling.h` | periodic device counter snapshots | **device-level** time window | No |
| CUPTI PC Sampling | `cupti_pcsampling.h` | PC/warp stall-reason samples | per PC / SASS instruction | No |
| CUPTI Range Profiling | `cupti_range_profiler.h` | counter deltas over a user range | per range | May require passes |
| SASS Metrics | profiler target API | per-instruction metrics | per SASS instruction | Yes (range infrastructure) |
| Nsight Compute | `ncu` | section-based counter collection | kernel/launch/section | **Yes, replay** |

**VERIFIED distinction:** PM Sampling is a time-sampled, device-scoped signal.
PC Sampling attributes stall samples to code locations. Range Profiling collects
counter deltas over a delimited range and may serialize/replay work. Nsight
Compute's replay changes execution timing and must not be treated as the original
concurrent execution time.

## 3. Runtime results on GB10

### 3.1 PC Sampling

Artifacts:

- `data/phase0/processed/privileged_m7/deep_profiling/pc_sampling_probe.json` —
  in-repo `deep_profiling_probe` (`--skip-range`).
- `data/phase0/processed/privileged_m7/pc_collector/run_1..3.json` — dedicated
  `pc_sampling_collector`.
- `reports/phase0/logs/m7_pc_probe_fixed.log`,
  `reports/phase0/logs/m7_pc_collector.log`,
  `reports/phase0/logs/m7_pc_sample_upstream.log` — run logs.
- `data/phase0/processed/privileged_m7/pc_sample_bin/` — build location used during
  debugging; binaries are not committed.

| Stage | Non-root (M6) | Privileged (M7) |
|---|---|---|
| `cuptiPCSamplingEnable` | SUCCESS | SUCCESS |
| Stall reasons | 36 enumerated | 36 enumerated |
| `cuptiPCSamplingSetConfigurationAttribute` | SUCCESS | SUCCESS |
| `cuptiPCSamplingStart` | **error 35** | **SUCCESS** |
| `cuptiPCSamplingStop` / `GetData` | not reached | SUCCESS |
| Samples | 0 | **23,777** (probe, 8 PCs, 0 dropped) |

The dedicated collector run three times under the same conditions:

| Run | Total samples | Total PCs | Dropped | Stall reasons |
|---|---|---|---|---|
| 1 | 219 | 27 | 0 | 36 |
| 2 | 220 | 26 | 0 | 36 |
| 3 | 1,324 | 26 | 0 | 36 |

**VERIFIED:** GB10 PC Sampling works at runtime under privilege, produces per-PC
stall-reason samples, and its permission gate for a non-root user is at `Start`
(not at enable/configure).

**Implementation finding (important):** the configured sampling buffer must be a
**distinct `CUpti_PCSamplingData` object** from the one passed to
`cuptiPCSamplingGetData`. Passing the same object to both calls configures and
starts successfully but returns zero samples on GB10. The upstream CUDA 13.0
`pc_sampling_start_stop` sample uses distinct objects; `pc_sampling_collector.cu`
and `deep_profiling_probe.cu` were corrected to match. This is the resolution of
the zero-sample probe result recorded earlier.

**LIMITATION:** continuous and kernel-serialized modes both start, but the
collected workload here is a short controlled kernel; no claim is made about
attribution quality under heavy concurrency. PC samples are per-PC, not per-kernel
timeline events.

### 3.2 Range Profiling

Artifacts:

- `data/phase0/processed/privileged_m7/deep_profiling/range_profiling_probe.json` —
  in-repo availability probe under privilege.
- `reports/phase0/logs/m7_range_probe_root.log` — availability fill success.
- `reports/phase0/logs/m7_range_sample.log` — upstream CUDA 13.0
  `range_profiling` sample under privilege.

| Stage | Result |
|---|---|
| `cuptiProfilerInitialize` | SUCCESS |
| `cuptiDeviceGetChipName` | SUCCESS, `GB20B` |
| Availability size | SUCCESS, 9,184 bytes |
| Availability fill | **SUCCESS** (non-root: error 35) |
| Upstream range sample | 3 ranges, 1 pass, auto range mode, user replay |
| Metric collected | `sm__ctas_launched.sum` = 196 per range |
| Result verification | **passed** |

**VERIFIED:** Range Profiling can collect real counter deltas on GB10 under the
privileged route. The in-repo probe covers availability; the installed official
sample covers one complete range-collection cycle. Task 6 requires a capability
survey, not a bespoke range pipeline, so no in-repo range collector is claimed.

**LIMITATION:** the collected set is a single pass. Multi-pass range metrics exist
but were not exercised. Range replay can serialize execution; its timings are not
used as concurrency evidence.

### 3.3 Nsight Compute

Artifacts: `reports/phase0/logs/m6_ncu_query_metrics.log`,
`m6_nsight_versions.log`, `m7_ncu_root.log`.

- Nsight Compute 2025.3.1 is installed.
- As the host non-root user, `ncu --query-metrics` fails with `ERR_NVGPUCTRPERM`.
- Inside the privileged container, `ncu` reports "Failed to initialize the
  performance metric collection layer"; the container route did not make Nsight
  Compute usable.
- `ncu --list-sets` works (static metadata). This is a database view, not runtime
  collection.

**VERIFIED:** CUPTI Range Profiling and PC Sampling work under privilege even
though Nsight Compute does not initialize in that container. Counter feasibility
does not depend on Nsight Compute.

**LIMITATION:** no Nsight Compute replay was collected; replay timings are not
used anywhere in this work.

### 3.4 Nsight Systems

Artifacts: `reports/phase0/logs/m6_nsys_probe.log`, `m6_nsight_versions.log`.

- Nsight Systems 2025.3.2 profiled `/bin/true` successfully (exit 0, report not
  committed).
- CPU IP/backtrace sampling and CPU context-switch tracing are unsupported in this
  environment and are disabled by nsys.
- **VERIFIED:** timeline tracing (the Activity-class path) works without counter
  privileges.

## 4. Answers

| Question | Answer | Status |
|---|---|---|
| Is PC Sampling supported on GB10? | Yes; enable/configure/start/stop/GetData succeed under privilege; Start is the non-root gate | PASS (privileged) |
| Are stall reasons enumerable? | Yes, 36 reasons | VERIFIED |
| Does PC Sampling produce samples? | Yes: 23,777 in the probe, 219–1,324 per dedicated run, 0 dropped | VERIFIED |
| Is Range Profiling supported? | Yes; availability fill succeeds and the official sample collects 1-pass counter deltas | PASS (privileged) |
| Are SASS metrics available? | Device support SUPPORTED; runtime gated by the same counter permission | PARTIAL |
| Does Nsight Compute work? | No in this environment: host `ERR_NVGPUCTRPERM`; container init failure | LIMITATION |
| Does Nsight Systems timeline work? | Yes, with CPU sampling limitations | VERIFIED |
| Can deep profilers attribute stalls per kernel today? | PC Sampling gives per-PC stalls; PM/Range remain device/range scoped | PARTIAL |
| Can Nsight Compute replay times be used as concurrency evidence? | No, by rule and by measurement | LIMITATION |

## 5. Implication for BubbleScope

**RECOMMENDATION:** Phase 1 can use Activity for bubble detection, PM Sampling for
device-level resource signatures, and PC Sampling for per-PC stall attribution
under the privileged route. Range Profiling is available for pass-based counter
deltas when a range-scoped question is asked.

**LIMITATION:** privileged execution is an operational requirement, not a
configuration change made by this project. The non-root path remains denied. All
counter-derived statements remain device/range/PC scoped until Phase 4's
controlled attribution experiments establish causality.

## 6. Reproduce

```bash
cmake --build build -j8

# Privileged wrapper used throughout (host root mounted read-only).
run_root() {
  docker run --rm --privileged --gpus all -v /:/host:ro -v "$PWD:/work" -w /work \
    --entrypoint /host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 \
    nvcr.io/nvidia/k8s/dcgm-exporter:latest \
    --library-path /host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib \
    "$@"
}

run_root /work/build/src/phase0/deep_profiling/deep_profiling_probe \
  --skip-range --json /work/data/phase0/processed/privileged_m7/deep_profiling/pc_sampling_probe.json
run_root /work/build/src/phase0/deep_profiling/deep_profiling_probe \
  --skip-pc --json /work/data/phase0/processed/privileged_m7/deep_profiling/range_profiling_probe.json
```

For the upstream range sample, compile
`/usr/local/cuda-13.0/extras/CUPTI/samples/range_profiling/range_profiling.cu`
with `-arch=sm_121 -lineinfo` and the CUPTI include/lib paths, then run it through
`run_root`. Expected: 3 ranges, 1 pass, `sm__ctas_launched.sum` = 196, result
verification passed.
