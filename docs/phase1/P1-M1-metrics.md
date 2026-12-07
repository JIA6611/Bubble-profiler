# P1-M1 - Metrics, Derivation, and Interpretation Limits

Status: design proposal, not executed. Date: 2026-12-07.
Applies to operator runs in P1-M1. It extends, and does not replace,
`docs/phase1/metric_policy.md`.

## 1. Measurement Layers

M1 keeps three evidence layers separate:

| Layer | Source | Resolution | Scope |
|---|---|---|---|
| Kernel timeline | CUPTI Activity | exact per-record start/end | one kernel/memcpy/memset on one stream |
| Hardware resource signal | PM Sampling, frozen 10-metric set | ~100 us window | device-level, measurement phase |
| Harness overhead | runner host timestamps and counters | one row per phase | process/run |

A fourth, external layer records co-tenant and clock state:

| Layer | Source | Resolution | Scope |
|---|---|---|---|
| Environment/interference | `nvidia-smi`, `nvidia-smi pmon` monitor | 100-500 ms | device and external PIDs |

No layer may be silently substituted for another. In particular, a PM sample is
not a kernel measurement, and an Activity duration is not a counter value.

## 2. PM Metric Table

The metric set is frozen: `gb10_phase0_single_pass_v1`, ten names, one pass.
Values are retained raw; status below controls interpretation.

| # | Metric | Unit | Source/granularity | What it measures | Status | Permitted use | Forbidden use |
|---|---|---|---|---|---|---|---|
| 1 | `sm__cycles_active.avg` | cycles | PM, 100 us, device | Average active SM cycles per SM instance in the window | Core | Numerator of active fraction; per-window activity | Occupancy, warps resident, utilization of a kernel |
| 2 | `sm__cycles_elapsed.avg` | cycles | PM, 100 us, device | Average elapsed SM cycles per SM instance | Core | Denominator of active fraction; effective clock | Kernel duration; clock specification |
| 3 | `gpu__time_duration.sum` | CUPTI-evaluated duration | PM, 100 us, device | Sampling window duration | Core | Window sanity check (~100 us) | Kernel execution time |
| 4 | `lts__t_sectors.sum` | sectors | PM, 100 us, device L2 | L2 sector accesses aggregated over slices | Core | L2/cache traffic signal; per-cycle rate | DRAM traffic or bandwidth; bytes moved to DRAM |
| 5 | `lts__average_t_sector_hit_rate_realtime.pct` | pct | PM, 100 us, device L2 | L2 sector hit rate | Core | Cache hit behavior; class context | DRAM hit rate; guaranteed reuse; bandwidth |
| 6 | `l1tex__t_sectors.sum` | sectors | PM, 100 us, device L1TEX | L1TEX sector accesses | Valid | L1TEX traffic signal; per-cycle rate | DRAM traffic; occupancy; shared-memory bank conflicts |
| 7 | `l1tex__t_sectors_lookup_miss.sum` | sectors | PM, 100 us, device L1TEX | L1TEX lookup misses | Valid | L1TEX miss traffic; per-cycle rate | L2 or DRAM miss count without further evidence |
| 8 | `l1tex__t_sector_hit_rate.pct` | pct | PM, 100 us, device L1TEX | L1TEX sector hit rate | **Excluded** | Raw retention only | Any plot, ratio, or resource claim; M0.5 showed workload-dependent values |
| 9 | `sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed` | pct | PM, 100 us, device | Tensor-pipe active cycles relative to sustained peak | **Exploratory** | Clearly labeled exploratory context | Tensor Core utilization, Model FLOPs utilization, efficiency claim |
| 10 | `gpc__cgas_active_realtime.avg` | value | PM, 100 us, device | Observed zero in M0 | **Excluded** | Raw retention only | Any interpretation |

The exact canonical list and SHA256 are recorded in `run_metadata.json`. Two
hashes must be checked and reported separately:

- metric-file SHA256:
  `3a6e2c9c4138a9fbfe504cee34c51b71760b0eb5bb2f33ce762ef36fbdbfa9c8`
  (`data/phase0/processed/pm_sampling_metric_set_v1.txt`);
- canonical metric-list SHA256:
  `c1f5af7e25ed553616c87591fe8d8be5d0d9454d9e4b02c65025fcd6809ccaa4`.

Canonicalization: remove comments and blank lines, strip surrounding
whitespace from each metric name, preserve file order, join names with a single
`\n`, append one trailing `\n`, encode as UTF-8, then SHA256. A run whose metric
list differs in either hash is invalid for M1. Adding a metric is a new
metric-set version and a new validation, not an edit to this set.

## 3. Derived Features

Derived features are computed per window, then summarized per run. They are
never computed by pooling all windows of different runs.

| Feature | Formula | Unit | Interpretation | Caveat |
|---|---|---|---|---|
| `active_fraction` | `sm_cycles_active / sm_cycles_elapsed` | ratio (0-1) | Device-average fraction of SM cycles active | Not occupancy; a 1-SM kernel on 48 SMs reads about 0.02 |
| `effective_clock_ghz` | `sm_cycles_elapsed / window_ns` | cycles/ns = GHz | Effective SM clock during the window | Derived from counters, not a clock query; not a spec |
| `lts_sectors_per_kcycle` | `lts_sectors / (sm_cycles_elapsed/1000)` | sectors per 1k SM cycles | Clock-normalized L2 traffic intensity | Cache-interface traffic, not DRAM |
| `l1tex_sectors_per_kcycle` | `l1tex_sectors / (sm_cycles_elapsed/1000)` | sectors per 1k SM cycles | Clock-normalized L1TEX traffic | Includes whatever L1TEX counts on GB10; not re-verified per cache operator |
| `l1tex_miss_per_kcycle` | `l1tex_lookup_miss / (sm_cycles_elapsed/1000)` | sectors per 1k SM cycles | Clock-normalized L1TEX miss traffic | Miss at L1TEX is not automatically an L2 miss |
| `lts_hit_rate` | reported metric / 100 | ratio | L2 sector hit behavior | Do not convert to DRAM bytes |
| `tensor_pct_exploratory` | reported metric / 100 | ratio | Exploratory tensor-pipe signal | Not validated as utilization |
| `kernel_duration_us` | Activity end - start | us | Exact kernel duration | Per kernel; not from PM |
| `composition_fraction` | kernel duration / sum of kernel durations | ratio | Share of kernel time by stage | Serial single stream; gaps excluded |
| `phase_gap_fraction` | `max(0, phase_ns - U)/phase_ns` | ratio | Host/launch gap share | Single stream expected near zero; report if not |
| `inside_kernel_fraction` | inside-kernel valid windows / valid windows | ratio | PM windows fully containing one kernel | Not a per-kernel attribution; indicates resolution |

Guard rails:

- `active_fraction` is reported raw and also clipped for display only when
  outside `[0, 1]`; out-of-range values invalidate the window and are counted.
- `effective_clock_ghz` uses the sample's actual interval, not the nominal
  100 us.
- No derived feature converts sectors to bandwidth. If a sector-to-byte note is
  shown, it is labeled "cache-interface sector equivalent, not DRAM traffic"
  and no per-second value is derived from it.
- Zero-cycle windows are excluded from ratios; zero sector counts in valid
  windows are kept as data, not imputed.

## 4. Activity Metrics

Activity supplies facts PM cannot:

| Metric | Definition | Use |
|---|---|---|
| `kernel_count` | Number of kernel records in the measurement phase | Composition and repetition check |
| `kernel_names` | Distinct recorded names with counts | Implementation identity |
| `kernel_duration_us` | Per-record duration; median/p95 per name | Stage timing |
| `composition_counts` | Count per stage/name | Expected QK/softmax/PV or up/SiLU/down |
| `composition_fraction` | Duration share per stage | Module composition, not PM attribution |
| `stream_ids` | Distinct CUPTI stream IDs used | Exactly one stable ID from an explicitly created non-default stream; record the application handle-to-CUPTI-ID mapping. The ID need not be `0`; the M0 trace uses `13` |
| `gap_ns` | `max(0, phase_span - U)`, where `U` is the union of kernel intervals | Launch/CPU gaps |
| `overlap_ns` | `max(0, S - U)`, where `S` is the sum of kernel durations and `U` the union | Must be ~0 for single stream; no negative values |
| `grid/block/registers/shared` | Per-kernel launch metadata | Implementation record |
| `dropped_records` | CUPTI drop count | Must be zero |
| `activity_flush_ns`, `activity_csv_write_ns` | Outside measurement | Overhead |

Expected composition, to be validated as a set rather than hardcoded names:

- GEMM: one or more cuBLASLt kernels; count stable across repetitions.
- Attention: two batched-GEMM stages plus one custom softmax kernel per block;
  softmax kernel name must be present and stable.
- MLP: two GEMM stages plus one custom SiLU kernel per block; the activation
  kernel must be present, otherwise the implementation identity is wrong.
- Memory/Tiny: one kernel per repetition.

cuBLAS may split a batched GEMM or select a split-k kernel, so exact counts are
recorded, not assumed. Stability across runs and repetitions is required.

## 5. Harness and Overhead Metrics

From `workload_phases.csv` and `run_summary.json`:

| Metric | Meaning | Use |
|---|---|---|
| `setup_ns`, `allocation_ns`, `initialization_ns`, `warmup_ns` | Pre-measurement phases | Confirm outside measurement |
| `measurement_ns` | Measurement marker span | Phase duration gate |
| `collection_ns`, `cleanup_ns` | Post-measurement phases | Overhead |
| `pm_init_ns`, `pm_start_ns`, `pm_stop_ns`, `pm_decode_ns`, `pm_csv_write_ns`, `pm_teardown_ns` | PM lifecycle | Overhead attribution |
| `activity_flush_ns`, `activity_csv_write_ns` | Activity teardown | Overhead attribution |
| `total_wall_ns` | Runner-measured wall; stops before final phases/metadata/summary serialization | Reproducibility; not end-to-end process wall |
| `driver_process_wall_ns` | Driver-measured start-to-exit process wall | End-to-end overhead; M1 addition |
| `phase_ratio(mode)` | phase(mode)/phase(none) | Activity/PM perturbation |
| `wall_ratio(mode)` | wall(mode)/wall(none) | Process cost |
| `collection_ratio(mode)` | collection(mode)/collection(none) | Collector lifecycle cost |

Expected from M0: PM wall roughly 1.84-2.10x; Activity wall 1.06-1.07x except
tiny 1.46x phase; collection 18.9-24.2 ms. These are baselines, not guarantees
for new operators.

## 6. Sample Validity and Counts

A PM sample enters phase statistics only if:

1. `valid_status == valid` (full window inside the measurement marker);
2. the run is `status == OK`, `pm.status == ok`, `pm.overflow == false`;
3. the metric is not excluded;
4. the sample is not `startup_anomaly`, `boundary`, or `outside`.

Per run, report:

- populated samples, total capacity, valid/boundary/outside/startup-anomaly
  counts, overflow, config passes, trigger, interval;
- valid ratio = valid / populated;
- per-metric zero counts, including excluded metrics retained raw;
- valid windows used for each derived feature.

Gates (detailed in `P1-M1-validation.md`):

- one config pass, zero overflow, zero dropped Activity records;
- >=100 valid windows and >=80% valid ratio;
- phase 10-20 ms (or documented exception);
- both metric-file and canonical metric-list SHA256 equal the frozen values;
- every required metric has 100% finite coverage among valid samples;
- `sm_cycles_elapsed.avg > 0` for ratio features; zero-elapsed windows are
  counted and may not exceed 5% of valid samples.

Required metrics are the five core metrics plus `l1tex__t_sectors.sum` and
`l1tex__t_sectors_lookup_miss.sum`. `NaN`, `+Inf`, and `-Inf` in any required
metric invalidate the run; they are never coerced to zero or omitted from the
denominator. Excluded and exploratory metrics are retained raw, but their
missing counts are reported separately and do not satisfy a core gate.

No sample is zero-filled, interpolated, or assigned to the nearest kernel.

## 7. Attribution Rules

| Question | Answer | Rule |
|---|---|---|
| Is a PM sample a kernel measurement? | No | `attribution_scope = device_level` |
| Can a window be split among kernels? | No | Report overlap only; no allocation |
| Can a window fully inside one kernel be used as that kernel's counter? | No | It is still device-level and may include other contexts; label `inside_kernel` as context, not attribution |
| Can module PM be decomposed by stage? | No | Use Activity duration fractions for composition; diagnostics for stage resources |
| Can a warm-up or boundary sample enter statistics? | No | Excluded by status |
| Can a `pm`-only run produce an aligned trace? | No | No Activity records; do not fabricate |

For a serial single-stream module, each valid window samples a
composition-weighted mixture of that block's kernels. The mixture is
characterized by Activity fractions; PM values describe the mixture, not each
stage. This is the central limitation of the M1 design and is stated in every
profile.

## 8. Confidence Tiers

| Tier | Metrics | Confidence | Reason |
|---|---|---|---|
| A | Activity kernel durations, counts, streams, gaps; phase/wall timings | High | Direct records with exact intervals; single stream |
| B | `sm_cycles_active/elapsed`, active fraction, effective clock, LTS sectors, L1TEX sectors/misses, LTS hit rate, per-cycle rates | Medium | Device-level window; stable composition and single tenant required; run-level statistics |
| C | Tensor metric | Low/exploratory | Not validated as utilization on GB10 |
| Excluded | l1tex hit rate, gpc metric | None | Zero or workload-dependent semantics unresolved |
| Forbidden | DRAM bandwidth/traffic, occupancy, stall reasons, instruction throughput, hardware peak | None | No metric support in this set |

Confidence is per profile and per feature. A profile with a clock-instability,
contamination, or low-resolution flag carries that flag into Phase 2; it is not
silently promoted to Tier B.

## 9. Class-Level Signal Hypotheses

These are hypotheses to test, not expected results and not acceptance criteria.
They are recorded so a negative result is visible.

| Class | Hypothesis | Signal that would support it | Signal that would refute it |
|---|---|---|---|
| GEMM | Tensor-heavy, high SM activity, high LTS sector rate | High active fraction, high LTS per kcycle, nonzero exploratory tensor metric | Low activity, no tensor response |
| Attention prefill | Softmax traffic and stage mixing are significant | Softmax kernel is a large duration fraction; L1TEX/LTS traffic high relative to GEMM | Softmax negligible; profile GEMM-like |
| Attention decode | KV-read dominated; low analytical FLOPs | High LTS per kcycle relative to small FLOPs; low tensor signal | Compute-bound behavior |
| MLP prefill | Three stable stages; GEMM-dominated | Two GEMM stages + SiLU present; GEMM duration fraction high | Missing activation; unstable composition |
| MLP decode | Weight-read dominated | High LTS per kcycle, low active fraction | Compute-bound |
| Memory | Cache/streaming traffic with little tensor signal | High L1TEX/LTS sectors; low tensor | No cache traffic response |
| Tiny | Launch-bound; low resource signal per window | Small active cycles, gaps between kernels, low sectors | Sustained high activity |

No class ranking is pre-registered. The analysis reports measured differences
with confidence intervals, not a winner.

## 10. Forbidden Claims (Restated)

- Do not call L1TEX or LTS sector counts "DRAM bandwidth", "memory bandwidth",
  or "bytes read from HBM".
- Do not call `sm__cycles_active/elapsed` "occupancy" or "SM utilization" of a
  kernel.
- Do not call `gpu__time_duration.sum` "kernel time".
- Do not use an aligned row to claim a PM value belongs to a named kernel.
- Do not use the tensor metric as MFU/TFLOPS efficiency.
- Do not use Nsight Compute replay times as concurrent execution time.
- Do not compare an unfused attention implementation to a fused library as if
  they were the same operator identity.
- Do not report a best run, a minimum, or a cherry-picked window as the class
  value.
