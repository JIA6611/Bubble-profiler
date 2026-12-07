# Phase 1 Execution Protocol

Status: M0.1, 2026-12-07.
This protocol governs P1-M0 experiments and is the default for later Phase 1
operator profiling.

## 1. Preconditions

1. Confirm the environment is unchanged from the Phase 0 baseline:
   `nvidia-smi`, `nvcc --version`, `nsys --version`, `ncu --version`.
2. Confirm the branch is `phase1/operator-microbench` and the Phase 0 working
   tree was clean before branching.
3. Build with:
   `cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121 && cmake --build build -j$(nproc)`.
4. Validate that `RmProfilingAdminOnly` is still `1`; do not change it.
5. Do not upgrade driver, CUDA, CUPTI, or Nsight tools.

## 2. Privilege Path

Development, compilation, Git, analysis, and documentation run as user `zyx`.
Only CPU/GPU collectors that need hardware counters execute as root.

Host `sudo -n` is not available on this machine (password required). The
authorized route is the Phase 0 privileged Docker container:

```bash
IMAGE=nvcr.io/nvidia/k8s/dcgm-exporter:latest
LOADER=/host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1
LIBPATH=/host/lib/aarch64-linux-gnu:/host/usr/lib/aarch64-linux-gnu:/host/usr/local/cuda-13.0/targets/sbsa-linux/lib

docker run --rm --privileged --gpus all \
  -v /:/host:ro -v "$PWD:/work" -w /work \
  --entrypoint "$LOADER" "$IMAGE" --library-path "$LIBPATH" \
  /work/build/src/phase1/infrastructure/benchmark_runner/benchmark_runner \
  --config /work/configs/phase1/...json \
  --out /work/data/phase1/runs/...
```

- Do not modify host driver settings, `RmProfilingAdminOnly`, clocks, or power.
- Files created by root are chowned back to `zyx` with a targeted `chown` of
  the run directory only.
- Git operations are always performed by `zyx`.
- If the Docker route fails, record the error and stop; do not fall back to
  untracked system changes.

For comparison, a run executed on the host as `zyx` records
`privilege_mode=nonroot`; a container run records `root_docker`.

## 3. Run Preparation Rules

Before PM Sampling starts, the runner must have completed:

1. CUDA context initialization.
2. Device allocation for every workload buffer.
3. Input initialization (including any first-touch work).
4. Warm-up launches and a synchronization.
5. Stream creation.
6. Repetition calibration (when enabled).

The measurement enqueue loop must contain no allocation, no device
synchronization, no printing, and no file I/O. One synchronization after the
loop is allowed. A host-side gap is recorded as host time and must not be
called GPU idle.

## 4. Measurement Duration

- Target measurement phase: 10–20 ms (default 15 ms), giving roughly 100–200
  PM windows at 100 µs.
- If a single kernel is too short, enqueue repeated kernels back-to-back.
- Repetitions may be fixed in the config. When `repetitions == 0`, the runner
  calibrates with a short timed probe after warm-up and computes repetitions to
  hit `phase_target_ms`.
- The achieved phase duration is measured and written to the summary; a run
  shorter than 5 ms is marked `short_phase` in metadata and is not used for
  PM phase statistics without a note.

## 5. Instrumentation Modes

Four configurations are measured for each workload:

| Mode | Activity | PM Sampling |
|---|---|---|
| `none` | off | off |
| `activity` | on | off |
| `pm` | off | on |
| `both` | on | on |

All four use the same workload parameters, warm-up count, repetitions, and
stream topology. Runs are interleaved in the order none → activity → pm → both
within each iteration, and the starting configuration is rotated across
iterations to avoid a fixed thermal/order bias. A minimum of 10 valid runs per
configuration is required.

## 6. Timing Definitions

Report separately, never as a single wall number:

| Quantity | Definition |
|---|---|
| kernel duration | CUPTI Activity `end - start` per kernel, or their sum for a phase |
| benchmark phase | host `measurement_end - measurement_start` around the enqueue loop and final sync |
| total wall | process start to process exit, excluding nothing |
| PM start cost | steady_clock around `cuptiPmSamplingStart` |
| PM stop cost | steady_clock around `cuptiPmSamplingStop` |
| PM decode cost | stop through `DecodeData` + `GetCounterDataInfo` |
| PM CSV cost | evaluation and long-CSV serialization |
| Activity flush cost | steady_clock around `cuptiActivityFlushAll(FORCED)` |
| Activity CSV cost | file close/flush and summary write |
| teardown | cleanup, disable, deinitialize, free |

The matrix report includes kernel/phase duration, all stop/flush/serialization
costs, total wall, median, p95, standard deviation, and overhead ratios against
`none`.

## 7. Sample Validity and Boundary Handling

- Measurement phase start/end are captured on the host before/after the enqueue
  loop and final synchronization.
- A PM sample is `valid` only if `sample.start >= phase_start` and
  `sample.end <= phase_end`.
- Overlapping samples are `boundary`; earlier samples are `outside`; the
  known startup outlier is `startup_anomaly`.
- Boundary/outside/anomaly samples are retained raw and excluded from
  statistics.
- No PM sample is attributed to a single kernel. `aligned_trace.csv` lists all
  kernels whose Activity interval intersects a sample window and keeps
  `attribution_scope=device_level`.

## 8. Validation Gates

A run is valid only if all hold:

- Runner exit code 0.
- `run_summary.json` status `OK`.
- Activity: `dropped_records == 0`; expected kernel count per stream matches the
  enqueued repetitions (allow the documented memset/init records, excluded by
  record type).
- PM: `hardware_buffer_overflow == 0`, populated samples > 0, pass count == 1,
  metric set hash recorded.
- `aligned_trace.csv` row count equals the number of valid PM samples.
- Raw files exist, are non-empty, and are checksummed in the summary manifest.

A failed gate is reported as a failed experiment, not as PASS.

## 9. Reproducibility

Every reported experiment records:

- config file path and SHA256,
- commit hash and dirty flag,
- exact runner command and privilege mode,
- build log,
- raw run directory,
- analysis command and output summary,
- environment versions.

Scripts live in `scripts/phase1/` and must be re-runnable from the repository.

## 10. Safety

- No driver/CUDA/Nsight upgrade.
- No `sudo` system configuration change.
- No clock/power-limit change.
- No long stress test; a P1-M0 matrix is 3 workloads × 4 modes × 10 runs of
  roughly 15 ms measurement plus setup.
- Never `git add .`, force push, reset --hard, or clean -fd.
- Never commit secrets, build artifacts, or large raw traces.

## 11. Reporting

The final P1-M0 report states PASS / PARTIAL PASS / BLOCKED with evidence.
Known limitations (device-level PM, no DRAM metrics, Nsight Compute unusable,
non-root counter block, startup anomaly) must be repeated in the report rather
than silently dropped.
