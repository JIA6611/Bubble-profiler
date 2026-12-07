# Phase 1 Benchmark and Data Schema

Status: M0.1 design baseline, 2026-12-07.
Schema version: `bubblescope.benchmark_config.v1` (input) and
`bubblescope.run_metadata.v1` / `bubblescope.run_summary.v1` (output).

The runner is configuration-driven. Inputs are JSON; outputs are CSV plus JSON.
All timestamps are integer nanoseconds. The host timestamp domain is
`CLOCK_REALTIME`; CUPTI Activity and PM sample timestamps are recorded raw and
are related by the Phase 0 calibration.

## 1. Configuration File

```json
{
  "schema": "bubblescope.benchmark_config.v1",
  "benchmark": "compute",
  "run_id": "compute_serial_001",
  "workload": {
    "type": "compute",
    "data_type": "fp32",
    "blocks": 256,
    "threads": 256,
    "iters": 4096,
    "mem_mb": 128,
    "seed": 1234
  },
  "execution": {
    "streams": 1,
    "mode": "serial"
  },
  "warmup_iterations": 10,
  "repetitions": 10,
  "phase_target_ms": 15.0,
  "instrumentation": {
    "activity": true,
    "pm_sampling": true
  },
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

### 1.1 Top-level fields

| Field | Type | Required | Meaning |
|---|---|---|---|
| `schema` | string | yes | Must equal `bubblescope.benchmark_config.v1`. |
| `benchmark` | string | yes | Benchmark family name, e.g. `compute`, `memory`, `tiny`. |
| `run_id` | string | yes | Unique run identifier; used in every CSV row. |
| `workload` | object | yes | Workload type and parameters. |
| `execution` | object | yes | Stream count and mode. |
| `warmup_iterations` | int | yes | Warm-up launches before instrumentation starts; accepted range 0..100000. Large values are used to stabilize clocks in the M0.5 matrix. |
| `repetitions` | int | yes | Measurement launches. `0` enables automatic calibration. |
| `phase_target_ms` | number | no | Target measurement duration when `repetitions == 0` (default 15.0). |
| `instrumentation` | object | yes | `activity` and `pm_sampling` booleans. |
| `sampling` | object | when PM on | PM sampling parameters and metric-set version. |

### 1.2 Workload object

Common fields:

| Field | Type | Meaning |
|---|---|---|
| `type` | string | `compute`, `memory`, or `tiny`. |
| `data_type` | string | `fp32` for P1-M0. |
| `blocks` | int | CUDA grid x dimension. |
| `threads` | int | CUDA block x dimension. |
| `iters` | int | Per-thread loop count (compute/tiny). |
| `mem_mb` | int | Buffer size in MiB (memory workload; compute uses it as output size). |
| `seed` | int | Reserved for deterministic initialization. |

Parameter bounds are validated by the runner; invalid types, missing fields,
unknown workload types, negative values, and zero threads are rejected before
any GPU work starts.

### 1.3 Execution object

| Field | Type | Meaning |
|---|---|---|
| `streams` | int | 1..8. Serial mode must use 1. |
| `mode` | string | `serial` or `concurrent`. |

In `serial` mode all repetitions go to stream 0 in order. In `concurrent`
mode repetitions are assigned round-robin to `streams` streams and all streams
are synchronized once after the enqueue loop.

### 1.4 Sampling object

| Field | Type | Meaning |
|---|---|---|
| `interval_ns` | uint64 | PM interval; default 100000. |
| `max_samples` | uint32 | Counter data capacity; default 10000. |
| `hardware_buffer_mb` | uint32 | PM hardware buffer; default 16. |
| `metric_set` | string | Version label, e.g. `gb10_phase0_single_pass_v1`. |
| `metrics_file` | string | Whitespace/comment-tolerant metric list path (required for PM). |
| `trigger` | string | `auto` (default), `time`, or `sysclk`. `auto` tries GPU time interval and falls back to sysclk. |

The runner records the metric list, its SHA256, and the pass count in
`run_metadata.json`. The SHA256 input is the metric names joined by `\n` with a
trailing `\n`; this canonical form is stable across file whitespace/comments. A
metric set whose config image needs more than one pass is rejected (PM Sampling
accepts one pass only). An unreadable or empty metrics file is a configuration
error (exit 5) before GPU work.

## 2. Command Line

```bash
benchmark_runner --config CONFIG.json --out RUN_DIR [--log-dir DIR]
```

- `--config`: required JSON path.
- `--out`: required run directory; created if absent.
- `--log-dir`: defaults to `RUN_DIR/logs`.
- Exit codes: `0` OK, `1` runtime/CUPTI failure, `2` dropped Activity records,
  `3` counter privileges insufficient (status BLOCKED), `4` PM overflow,
  `5` invalid configuration.

The runner never overwrites a non-empty run directory unless `--force` is
passed; scripts choose fresh directories.

## 3. Output Directory

```text
RUN_DIR/
├── run_metadata.json
├── workload_phases.csv
├── activity_trace.csv        # activity / both only
├── pm_sampling_trace.csv     # pm / both only
├── run_summary.json
└── logs/
    └── runner.log
```

`aligned_trace.csv` is derived later by `scripts/phase1/analyze_alignment.py`
and is not written by the runner.

## 4. run_metadata.json

Required fields:

- `schema`: `bubblescope.run_metadata.v1`
- `run_id`, `benchmark`, `workload`, `parameters`
- `timestamp_utc`
- `host`, `hostname`
- `gpu_name`, `gpu_architecture`, `compute_capability`
- `driver_version`, `cuda_runtime_version`, `cupti_api_version`
- `branch`, `commit_hash`, `git_dirty`
- `data_type`, `grid`, `block`, `stream_count`, `execution_mode`
- `warmup_count`, `repetitions`, `phase_target_ms`
- `profiling_mode`, `activity_enabled`, `pm_sampling_enabled`
- `root_execution` (`true` when euid == 0), `privilege_mode`
- `metric_set_version`, `metric_list`, `metric_list_sha256`,
  `config_passes`, `sampling_interval_ns`
- `known_limitations` (array of strings)
- `command_line` (argv, without secrets; no secrets are accepted)

Git fields are filled from environment variables `BUBBLESCOPE_GIT_COMMIT`,
`BUBBLESCOPE_GIT_BRANCH`, `BUBBLESCOPE_GIT_DIRTY` set by the driver script; the
runner does not invoke git in the measurement path.

## 5. workload_phases.csv

Header:

```text
run_id,phase_id,workload_name,start_timestamp_ns,end_timestamp_ns,execution_mode,stream_id,phase_type
```

- One row per host phase: `setup`, `allocation`, `initialization`, `warmup`,
  `measurement`, `collection`, `cleanup`.
- `phase_id` is `0..N-1` in chronological order.
- `stream_id` is `-1` for host-only phases and `0..N-1` for stream-scoped rows
  when applicable.
- `start_timestamp_ns` / `end_timestamp_ns` use `CLOCK_REALTIME`.
- Only `phase_type=measurement` defines the PM validity window.

## 6. activity_trace.csv

Header:

```text
run_id,phase_id,record_type,name,start_ns,end_ns,duration_ns,device_id,context_id,stream_id,correlation_id,grid_x,grid_y,grid_z,block_x,block_y,block_z,registers_per_thread,static_shared_mem_bytes,dynamic_shared_mem_bytes,bytes,copy_kind,memory_kind
```

- `record_type`: `kernel`, `memcpy`, or `memset`.
- Kernel rows carry grid/block/register/shared-memory fields; memcpy/memset
  rows carry `bytes` and kind fields.
- `phase_id` refers to the `workload_phases.csv` row active when the record is
  written. CUPTI decodes buffers on delivery, so the runner forces a flush at
  the warm-up/measurement boundary: post-enable warm-up and calibration
  records carry the warm-up phase id; measurement records carry the
  measurement phase id.
- Timestamps are raw CUPTI nanoseconds.

## 7. pm_sampling_trace.csv

Long format, one row per (sample, metric):

```text
run_id,sample_id,raw_timestamp,evaluation_window_start,evaluation_window_end,actual_interval,metric_name,metric_value,metric_unit,metric_set_version,privilege_mode,valid_status
```

- `sample_id`: 0-based index from `cuptiPmSamplingCounterDataGetSampleInfo`.
- `raw_timestamp`: sample `startTimestamp` in CUPTI ns.
- `evaluation_window_start/end`: the sample's start/end timestamps.
- `actual_interval`: `end - start`.
- `metric_name`: exact CUPTI metric name.
- `metric_value`: evaluated value; raw zero is preserved.
- `metric_unit`: `pct` for names ending in `.pct` or containing
  `.pct_of_peak_sustained_elapsed`, otherwise `value`.
- `metric_set_version`: config label.
- `privilege_mode`: `root_docker`, `root_host`, or `nonroot`.
- `valid_status`: `valid`, `boundary`, `outside`, or `startup_anomaly`.
  Classification uses the measurement phase interval only; no sample is
  attributed to a single kernel.
- One row per (sample, metric), so status counts in `run_summary.json` are
  per sample, not per row.
- Sample 0 is a known CUPTI startup anomaly: its start timestamp and evaluation
  window can be far before the run and its raw values are meaningless. It is
  retained with the raw values and labeled `startup_anomaly`; analysis must
  exclude it.
- When PM setup is `BLOCKED` (insufficient privileges), the file exists with
  the header only. No sample rows are synthesized.
- PM start/stop calls are timed separately. PM start happens immediately
  before the measurement marker and PM stop after its end, so their
  millisecond-scale costs are outside the measurement interval. Samples
  produced outside the marker are labeled `outside`.

## 8. run_summary.json

Required fields:

- `schema`: `bubblescope.run_summary.v1`
- `status`: `OK`, `BLOCKED`, or `FAILED`
- `run_id`, `profiling_mode`
- `timings_ns`: `setup`, `allocation`, `initialization`, `warmup`,
  `measurement`, `pm_init`, `pm_start`, `pm_stop`, `pm_decode`, `pm_csv_write`,
  `pm_teardown`, `activity_flush`, `activity_csv_write`, `total_wall`.
  `pm_init` is the final measurement-sampler initialization; calibration and
  verification sampler setup costs are included in `warmup`.
- `measurement_phase`: `start_ns`, `end_ns`, `duration_ns`
- `activity` object: `enabled`, `buffers_completed`, `records`,
  `csv_rows`, `dropped_records`, `distinct_streams`, `span`
- `pm` object: `enabled`, `status` (`disabled`, `ok`, `blocked`, `failed`),
  `samples`, `populated_samples`, `total_samples`, `overflow`,
  `config_passes`, `trigger`, `interval_ns`, `valid_samples`,
  `boundary_samples`, `outside_samples`, `startup_anomaly_samples`.
  `samples` equals `populated_samples`; `total_samples` is the counter data
  image capacity.
- `status` is `OK`, `BLOCKED`, or `FAILED`. Exit codes are unchanged: 2 dropped
  Activity records, 3 insufficient counter privileges, 4 PM overflow, 1 other
  runtime/CUPTI failure.
- `workload`: type, info fields, per-kernel estimates when available
- `error`: `{call, code, string}` or null

## 9. Derived aligned_trace.csv

Produced by analysis, not the runner:

```text
run_id,phase_id,sample_id,window_start,window_end,active_kernel_names,active_stream_ids,metric_vector,attribution_scope,alignment_status,boundary_status
```

- A sample is aligned to a kernel only if its evaluation window intersects that
  kernel's Activity interval.
- `metric_vector` is a compact JSON object of metric → value.
- `attribution_scope` is always `device_level` for PM data.
- `alignment_status`: `inside_kernel`, `between_kernels`, `boundary`, or
  `outside`.
- `boundary_status`: `valid`, `boundary`, `outside`, `startup_anomaly`.

## 10. Naming and Retention

- Run directory: `data/phase1/runs/<UTC yyyymmddTHHMMSSZ>_<run_id>/`.
- Summary tables: `data/phase1/summaries/`.
- CSV schemas are stable within a schema version; changes require a new
  version and a documented migration.
- Raw CSVs are retained; analysis never mutates them.
