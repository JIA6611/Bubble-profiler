# Phase 1 Metric Policy

Status: M0.1, 2026-12-07.
Applies to every PM Sampling run in Phase 1.

## 1. Provenance

The controlled metric set is the Phase 0 single-pass set:

- Version: `gb10_phase0_single_pass_v1`
- File: `data/phase0/processed/pm_sampling_metric_set_v1.txt`
- Validated in Phase 0: config image builds, `numOfPasses == 1`, PM Sampling
  accepts the config, 100 µs cadence, zero overflow under privilege.
- The runner records the metric list, its SHA256, and the pass count in
  `run_metadata.json`. The hash is computed over the names joined by `\n` with
  a trailing `\n`, so comments and whitespace in the file do not change the
  identity.

The set is immutable. Any new metric set must use a new version label, be
re-validated for pass count and runtime sampling, and have its raw file and
hash archived.

## 2. Metric Classes

### 2.1 Core metrics (use for resource semantics)

```text
sm__cycles_active.avg
sm__cycles_elapsed.avg
gpu__time_duration.sum
lts__t_sectors.sum
lts__average_t_sector_hit_rate_realtime.pct
```

These are the primary Phase 1 signals. `sm__cycles_active/elapsed` describe SM
activity, `gpu__time_duration.sum` is the sampling window duration, and the LTS
pair describes cache traffic and hit behavior.

### 2.2 Excluded metrics

```text
l1tex__t_sector_hit_rate.pct
gpc__cgas_active_realtime.avg
```

Phase 0 measured these as zero in every sample. The M0.5 matrix confirms
`gpc__cgas_active_realtime.avg` stays zero, but
`l1tex__t_sector_hit_rate.pct` read a nonzero median (~49%) for the memory
workload while staying zero for compute and tiny. The metric remains excluded:
the observation is recorded raw, but no resource interpretation, plot, ratio,
or claim may use it until its semantics on GB10 are validated separately.
All excluded metrics may be retained in the raw CSV for traceability.

`l1tex__t_sectors.sum` and `l1tex__t_sectors_lookup_miss.sum` are valid
counters and may be reported as L1TEX traffic and lookup-miss counts. They are
not DRAM metrics.

### 2.3 Exploratory metric

```text
sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed
```

Phase 0 observed a phase response, but this has not been validated as a
general Tensor Core utilization measure on GB10. Keep it in raw data and, if
reported, label it `exploratory` and do not mix it into core aggregate tables
without a separate validation note.

## 3. Forbidden Interpretations

- Do not claim DRAM bandwidth: GB10 exposes no `dram__*` PM Sampling metrics.
- Do not rename LTS/L1TEX sectors as memory bandwidth. Report sector counts and
  application-level kernel traffic separately.
- Do not attribute a device-level PM sample to a single kernel. Under
  concurrency the only permitted scopes are `device_level` and the benchmark
  measurement phase.
- Do not treat a zero value as "no activity" without checking whether the
  sample window overlaps a measurement boundary or an idle interval.
  `sm__cycles_active.avg` and `l1tex__t_sectors.sum` legitimately read zero on
  some idle/partial windows; the metric is still valid.
- Do not derive Tensor Core utilization from the exploratory metric without
  controlled validation.

## 4. Valid Sample Rules

A PM sample is usable for phase statistics only when:

1. `valid_status == valid` (the full evaluation window is inside the
   measurement phase), and
2. its metric is not one of the excluded metrics in section 2.2, and
3. the run is `status == OK` with `pm.status == ok` and `pm.overflow == false`.

The first sample of a run may start far before the epoch-consistent timeline
(Phase 0 startup anomaly). It is labeled `startup_anomaly`, retained raw, and
excluded from statistics. Samples that overlap the measurement start/end are
labeled `boundary` and excluded. `outside` samples are never attributed.

`sm__cycles_active.avg` may be zero in valid samples during host gaps; those
zeros are data, not missing samples. Percentile/median statistics must state
how zeros were handled.

## 5. Units

- Counts and cycles: raw evaluated value, unit `value`.
- Percent metrics: unit `pct`, value in percent as reported by CUPTI.
- Durations: nanoseconds where CUPTI reports time; `gpu__time_duration.sum` is
  reported in the unit CUPTI evaluates for the metric and is labeled `value`
  unless a CVS-level unit is established.
- Never mix units in one ratio without an explicit conversion.

## 6. Version Changes

A metric-set change is a new experiment, not an edit:

1. Create a new metric list file with a new version name.
2. Run the Phase 0 pass checker (`enumerate_metrics` on the list).
3. Run a privileged PM probe and record samples, overflow, cadence.
4. Record file SHA256 and probe log in the report.
5. Keep the Phase 0 set untouched for historical comparability.

## 7. Zero-Metric Audit

Every analysis script must emit a zero-count table by metric. The expected
pattern on GB10 is:

- always zero: `l1tex__t_sector_hit_rate.pct`,
  `gpc__cgas_active_realtime.avg`;
- interval-dependent zeros: `sm__cycles_active.avg`, `l1tex__t_sectors.sum`,
  and occasionally hit-rate metrics during idle windows.

An unexpected zero in `sm__cycles_elapsed.avg`, `gpu__time_duration.sum`,
`lts__t_sectors.sum`, or `lts__average_t_sector_hit_rate_realtime.pct` across
all samples invalidates the run and must be investigated before analysis.
