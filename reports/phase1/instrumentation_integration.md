# Phase 1 M0.4 - Activity and PM Sampling Integration

Status: **PASS**
Date: 2026-12-07
Branch: `phase1/operator-microbench`
Evidence root: `data/phase1/pm_validation/20261207T081632Z/`

## 1. Scope

M0.4 integrates CUPTI PM Sampling into the benchmark runner and validates
coexistence with Activity, while preserving the Phase 0 collectors unchanged.
It delivers:

- `PmSampler` wrapper over the verified Phase 0 PM sequence.
- `pm` and `both` instrumentation modes.
- Long-format `pm_sampling_trace.csv` with measurement-window validity.
- Metric-list identity (SHA256 of canonical names), pass count, trigger, and
  interval in `run_metadata.json`.
- PM timing accounting (`init`, `start`, `stop`, `decode`, `csv_write`,
  `teardown`) in `run_summary.json`.
- BLOCKED handling for insufficient counter privileges with no fabricated
  samples.
- Independent validators and a reproducible privileged-run script.

No Phase 0 source file was modified. No host driver, profiling-admin, clock, or
power setting was changed.

## 2. Implementation

| File | Change |
|---|---|
| `src/phase1/infrastructure/instrumentation/pm_sampler.{h,cu}` | New PM wrapper: profiler init, chip name, availability fill, host config, pass check, enable/set-config, counter data image, start/stop/decode/sample info/evaluate, cleanup. |
| `src/phase1/infrastructure/instrumentation/CMakeLists.txt` | Builds `pm_sampler.cu` into the shared instrumentation library. |
| `src/phase1/infrastructure/hash/sha256.h` | Self-contained FIPS 180-4 SHA-256 for the metric-list digest. |
| `src/phase1/runner/benchmark_runner.cu` | PM config parsing, warm-up integration, calibration/verification samplers, measurement sampler, classification, CSV, metadata/summary, exit codes, PM-aware calibration. |
| `src/phase1/runner/CMakeLists.txt` | Adds the hash include path. |
| `configs/phase1/compute_serial_pm.json` | PM-only reference configuration. |
| `configs/phase1/compute_serial_both.json` | Activity+PM serial reference. |
| `configs/phase1/tiny_serial_both.json` | Activity+PM low-grid/short-kernel reference. |
| `tests/phase1/validate_pm_sampling.py` | PM output validator. |
| `tests/phase1/test_config_validation.py` | Adds PM config rejection cases. |
| `scripts/phase1/run_pm_tests.sh` | Non-root BLOCKED + privileged OK evidence run. |

The PM wrapper follows the Phase 0 call order exactly, including the size/fill
sequence for counter availability, the single-pass requirement, the GPU time
interval with sysclk fallback, and host evaluation per populated sample. It
adds only lifecycle and error typing.

## 3. Execution Lifecycle

```text
setup -> allocation -> initialization -> workload warm-up
  -> Activity enable + labelled post-enable warm-up
  -> PM calibration sampler init
  -> calibration batches (PM active, warm-up phase)
  -> calibration teardown
  -> PM verification sampler init + one timed batch + teardown
  -> PM measurement sampler init
  -> forced Activity warm-up flush
  -> PM start
  -> measurement marker
  -> enqueue loop + one device synchronize
  -> measurement end marker
  -> PM stop, decode, classify, CSV
  -> Activity flush/disable/CSV
  -> summary/metadata write -> cleanup
```

Rationale for each placement is in `docs/phase1/infrastructure_architecture.md`
section 4. In particular:

- Allocation, initialization, workload warm-up, and all PM initializations are
  outside the measurement phase.
- Calibration runs with PM active so the repetition count includes PM overhead.
- CUPTI forbids restarting a used sampler (`CUPTI_ERROR_UNKNOWN`), so the
  calibration, verification, and measurement collections use separate sampler
  initializations.
- PM start is immediately before the measurement marker and PM stop after it;
  their millisecond costs are reported separately.

## 4. PM Data Contract

`pm_sampling_trace.csv` is long format, one row per (sample, metric), with the
header required by `docs/phase1/benchmark_schema.md`:

```text
run_id,sample_id,raw_timestamp,evaluation_window_start,evaluation_window_end,actual_interval,metric_name,metric_value,metric_unit,metric_set_version,privilege_mode,valid_status
```

- `raw_timestamp` and `evaluation_window_start` are the CUPTI sample
  `startTimestamp`; the end is `endTimestamp`.
- `metric_unit` is `pct` only for names ending in `.pct`, otherwise `value`.
- `valid_status` is computed against the measurement phase only:
  - `valid`: whole window inside the phase;
  - `boundary`: window intersects a phase boundary;
  - `outside`: window wholly before/after the phase, or an invalid duration;
  - `startup_anomaly`: sample 0 with an anomalous duration/invalid window.
- No kernel, stream, or correlation identifier is emitted. PM data is
  device-level.

`run_metadata.json` records the 10-metric Phase 0 list, its canonical SHA256,
the actual pass count, the configured/actual sampling interval, trigger, and
`pm_status`.

## 5. Validation Evidence

### 5.1 Final matrix

All runs used the fixed 10-metric Phase 0 set, 100,000 ns interval, 16 MiB
hardware buffer, and `trigger=auto`.

| Config | Privilege | Exit | Status | Samples | Valid | Boundary | Outside | Startup | Measurement (ms) |
|---|---|---:|---|---:|---:|---:|---:|---:|---:|
| compute_serial_pm | nonroot | 3 | BLOCKED | 0 | 0 | 0 | 0 | 0 | 10.9 |
| compute_serial_both | nonroot | 3 | BLOCKED | 0 | 0 | 0 | 0 | 0 | 10.6 |
| compute_serial_pm | root Docker | 0 | OK | 123 | 115 | 2 | 5 | 1 | 11.6 |
| compute_serial_both | root Docker | 0 | OK | 130 | 122 | 2 | 5 | 1 | 12.3 |
| tiny_serial_both | root Docker | 0 | OK | 131 | 123 | 2 | 5 | 1 | 12.4 |

The two BLOCKED runs wrote header-only PM CSVs. The `both` BLOCKED run still
wrote 691 Activity records. All privileged runs reported one pass, trigger
`time`, overflow `false`, and `privilege_mode=root_docker`.

### 5.2 PM overhead observations

From `run_summary.json` (privileged final runs):

| Cost | Range (ms) |
|---|---:|
| PM start | 1.3-1.4 |
| PM stop | 2.4-2.5 |
| PM decode + evaluate | 2.7-2.9 |
| PM CSV write | 0.9-1.0 |

These are collected outside the measurement marker. Full four-configuration
overhead statistics are deferred to M0.5.

### 5.3 Validator

`tests/phase1/validate_pm_sampling.py` checks:

- exact CSV header and absence of per-kernel attribution columns;
- 10 metrics, core five present, no `dram__*`;
- SHA256 of the canonical metric list;
- contiguous sample IDs, complete metric rows per sample, consistent windows;
- interval near 100 µs for samples 1..N;
- status recomputed from phase boundaries matches the CSV;
- summary counts match the CSV;
- BLOCKED runs have zero rows and error code 35;
- OK runs have one pass, no overflow, root privilege, valid samples, and a
  10-20 ms measurement window.

Result: `overall: PASS` (5/5 runs), `data/phase1/pm_validation/20261207T081632Z/pm_validation.json`.

### 5.4 Regression

The M0.3 harness suite was re-run after the calibration changes:

```text
compute_auto_calibration_001: PASS (521 reps, 17.513 ms)
compute_concurrent_activity_001: PASS (400 reps, 14.120 ms)
compute_serial_activity_001: PASS (200 reps, 15.633 ms)
compute_serial_none_001: PASS (200 reps, 12.909 ms)
memory_concurrent_activity_001: PASS (100 reps, 144.497 ms)
tiny_serial_activity_001: PASS (2000 reps, 7.724 ms)
overall: PASS
```

Evidence: `data/phase1/harness_runs/20261207T081426Z/`,
`reports/phase1/logs/harness_validation.log`. The two sub-10 ms/above-20 ms
entries are explicit-repetition reference configs, not auto-calibrated PM
runs; they remain covered by M0.3 expectations.

All nine configuration negative tests plus the positive minimal and
non-empty-output tests pass (`reports/phase1/logs/pm_validation.log` includes
the config test output).

## 6. Findings

- **F1-0010**: CUPTI cannot restart a used PM sampler; three fresh
  initializations (calibration, verification, measurement) are required.
- **F1-0011**: PM Sampling changes kernel time on GB10; calibration must be
  sustained and PM-active, and PM start/stop must be outside the measurement
  marker.
- **F1-0012**: Sample 0 carries a multi-day evaluation window; it is retained
  raw and labeled `startup_anomaly`.
- **F1-0013**: Insufficient privileges produce `status=BLOCKED`, exit 3, and no
  fabricated samples.

Details: `reports/phase1/findings.md`.

## 7. Limitations

- PM sampling is device-level. A sample is never attributed to one kernel.
- `l1tex__t_sector_hit_rate.pct` and `gpc__cgas_active_realtime.avg` are
  excluded from interpretation. They read zero in this M0.4 compute/tiny
  evidence; M0.5 later observed a nonzero `l1tex` value for the memory
  workload, so "always zero" is workload-dependent and the exclusion remains.
- The exploratory tensor metric is retained raw only.
- The startup sample's raw values are meaningless and are excluded by status.
- No `dram__*` metric exists on GB10; L1TEX/LTS are cache traffic, not DRAM
  bandwidth.
- The privileged route is the authorized Phase 0 Docker path, not host root.

## 8. Verdict

**PASS** for M0.4 Instrumentation Integration.

Activity and PM Sampling coexist under privilege, PM-only and BLOCKED paths
produce the required artifacts, metric identity and pass count are recorded,
sample validity is phase-correct with no cross-phase attribution, and the
M0.3 harness suite still passes. No formal operator profiling or Phase 2 work
was started.
