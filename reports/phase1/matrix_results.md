# Phase 1 M0.5 - Instrumentation Overhead Matrix

- Evidence root: `data/phase1/matrix/20261207T082349Z`
- Commit: `41e97b62184f647bb7fe67560261ba831eba6a68` (dirty=True)
- GPU: NVIDIA GB10, 580.178.04, 61, 2405 MHz
- Valid runs required per cell: 10
- All cells meet the minimum: True

## Measurement duration

| Workload | Mode | Runs | Valid | Median (ms) | p95 (ms) | Stdev (ms) |
|---|---|---:|---:|---:|---:|---:|
| compute | none | 14 | 14 | 11.609 | 12.159 | 0.562 |
| compute | activity | 14 | 14 | 12.544 | 13.410 | 0.390 |
| compute | pm | 14 | 14 | 10.999 | 11.783 | 0.365 |
| compute | both | 14 | 13 | 12.580 | 13.260 | 0.464 |
| memory | none | 14 | 14 | 12.128 | 12.898 | 0.693 |
| memory | activity | 14 | 14 | 12.289 | 13.093 | 0.460 |
| memory | pm | 14 | 13 | 11.806 | 12.425 | 0.730 |
| memory | both | 14 | 14 | 12.579 | 13.701 | 0.773 |
| tiny | none | 14 | 14 | 10.964 | 10.976 | 0.248 |
| tiny | activity | 14 | 14 | 15.970 | 18.743 | 1.947 |
| tiny | pm | 14 | 14 | 10.559 | 11.651 | 0.482 |
| tiny | both | 14 | 14 | 14.864 | 16.553 | 1.245 |

## Wall, teardown, and serialization

`serialization_ratio` is total process wall divided by the benchmark phase; it includes all setup, sustained warm-up, teardown, and I/O outside the measured enqueue loop. It is not GPU idle time. The warm-up volume (5000 compute, 1000 memory, 50000 tiny launches) is deliberately large to stabilize GPU clocks and is identical across the four modes, so it dominates non-measured wall but does not enter the phase comparison. Collection is near zero for `none` by construction, so its ratio is reported as not applicable when the baseline median is below 0.01 ms.

| Workload | Mode | Total wall med | p95 | Stdev | Collection med | p95 | Serialization med | p95 | Wall/phase |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| compute | none | 357.7 | 364.3 | 5.8 | 0.00 | 0.00 | 346.2 | 352.4 | 31.03 |
| compute | activity | 377.4 | 382.9 | 6.7 | 0.63 | 0.84 | 364.2 | 370.5 | 29.90 |
| compute | pm | 659.4 | 673.6 | 7.5 | 21.10 | 21.56 | 648.4 | 662.5 | 59.66 |
| compute | both | 665.6 | 675.9 | 9.7 | 21.86 | 22.14 | 653.1 | 663.4 | 52.77 |
| memory | none | 294.0 | 344.7 | 35.4 | 0.00 | 0.00 | 282.6 | 332.2 | 24.66 |
| memory | activity | 311.5 | 324.3 | 7.0 | 0.37 | 0.48 | 299.3 | 311.6 | 25.14 |
| memory | pm | 598.2 | 605.6 | 7.9 | 20.30 | 21.35 | 586.0 | 594.1 | 51.42 |
| memory | both | 606.9 | 620.4 | 7.9 | 20.77 | 22.01 | 594.2 | 607.7 | 48.24 |
| tiny | none | 307.1 | 314.3 | 5.3 | 0.00 | 0.00 | 296.2 | 303.3 | 28.13 |
| tiny | activity | 328.7 | 343.9 | 9.0 | 3.60 | 6.02 | 312.4 | 328.8 | 20.65 |
| tiny | pm | 605.7 | 830.9 | 166.6 | 18.85 | 21.28 | 594.4 | 819.8 | 56.86 |
| tiny | both | 618.1 | 635.2 | 9.5 | 24.17 | 27.81 | 603.1 | 620.4 | 42.17 |

## Ratios against none

| Workload | Mode | Phase | Total wall | Collection | Serialization |
|---|---|---:|---:|---:|---:|
| compute | none | 1.00 | 1.00 | n/a | 1.00 |
| compute | activity | 1.08 | 1.06 | n/a | 1.05 |
| compute | pm | 0.95 | 1.84 | n/a | 1.87 |
| compute | both | 1.08 | 1.86 | n/a | 1.89 |
| memory | none | 1.00 | 1.00 | n/a | 1.00 |
| memory | activity | 1.01 | 1.06 | n/a | 1.06 |
| memory | pm | 0.97 | 2.03 | n/a | 2.07 |
| memory | both | 1.04 | 2.06 | n/a | 2.10 |
| tiny | none | 1.00 | 1.00 | n/a | 1.00 |
| tiny | activity | 1.46 | 1.07 | n/a | 1.05 |
| tiny | pm | 0.96 | 1.97 | n/a | 2.01 |
| tiny | both | 1.36 | 2.01 | n/a | 2.04 |

## Collector costs (median ms, outside the measurement phase)

| Workload | Mode | PM start | PM stop | PM decode | PM CSV | PM teardown | Activity flush | Activity CSV |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| compute | none | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |
| compute | activity | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.58 | 0.03 |
| compute | pm | 1.37 | 2.44 | 2.67 | 0.89 | 12.50 | 0.00 | 0.00 |
| compute | both | 1.34 | 2.46 | 2.71 | 1.00 | 12.77 | 0.60 | 0.03 |
| memory | none | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |
| memory | activity | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.34 | 0.02 |
| memory | pm | 1.34 | 2.43 | 2.66 | 0.96 | 12.45 | 0.00 | 0.00 |
| memory | both | 1.37 | 2.46 | 2.73 | 1.03 | 13.14 | 0.38 | 0.02 |
| tiny | none | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |
| tiny | activity | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 3.55 | 0.03 |
| tiny | pm | 1.35 | 2.44 | 2.62 | 0.85 | 12.49 | 0.00 | 0.00 |
| tiny | both | 1.35 | 2.50 | 2.88 | 1.14 | 12.41 | 5.25 | 0.02 |

## Activity kernel duration

Kernel sum is the sum of CUPTI Activity kernel durations in the measurement phase. `none` and `pm` have no Activity kernel records.

| Workload | Mode | Kernels/run | Kernel sum med (ms) | Phase med (ms) |
|---|---|---:|---:|---:|
| compute | activity | 375 | 10.168 | 12.544 |
| compute | both | 375 | 10.123 | 12.580 |
| memory | activity | 120 | 10.525 | 12.289 |
| memory | both | 120 | 10.953 | 12.579 |
| tiny | activity | 5000 | 4.679 | 15.970 |
| tiny | both | 5000 | 4.729 | 14.864 |

## PM metric medians (valid samples, device-level)

These are device-level values over valid samples; they are not per-kernel measurements and are not used to rank operators. The two excluded always-zero metrics are shown to confirm they remain zero.

| Workload | Mode | sm active | sm elapsed | gpu duration | lts sectors | lts hit % | l1tex hit % | gpc cgas |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| compute | pm | 201892 | 252034 | 100000 | 30465 | 99.3183 | 0 | 0 |
| compute | both | 201880 | 250884 | 100000 | 30165.5 | 99.2948 | 0 | 0 |
| memory | pm | 240094 | 253326 | 100000 | 1.20339e+06 | 99.9933 | 49.3414 | 0 |
| memory | both | 239207 | 253299 | 100000 | 1.18896e+06 | 99.9909 | 49.3296 | 0 |
| tiny | pm | 5651.33 | 253367 | 100000 | 9434 | 66.4366 | 0 | 0 |
| tiny | both | 7471.46 | 253368 | 100000 | 9424.5 | 72.7546 | 0 | 0 |

## Alignment

`aligned_trace.csv` is derived for `both` runs only. A PM sample is device-level; alignment lists kernels whose Activity interval intersects the sample window and never attributes the sample to one kernel. `pm`-only runs have no Activity records, so no aligned trace is fabricated.

| Workload | Valid samples | Aligned rows | inside_kernel | boundary | between_kernels |
|---|---:|---:|---:|---:|---:|
| compute | 1618 | 1618 | 28 | 1431 | 159 |
| memory | 1748 | 1748 | 67 | 1523 | 158 |
| tiny | 2062 | 2062 | 0 | 1874 | 188 |

## Validity

- All cells >= 10 valid runs: True
- Aligned row counts match valid PM samples: True
- Cells below the minimum:
  - none
- Excluded runs:
  - compute/both: ['pm_phase=22.77ms']
  - memory/pm: ['pm_phase=9.53ms']

## Environment caveat

The GB10 is shared. A co-tenant vLLM process (`liz`, PID 3181766) was resident during the session and was observed at 0% SM utilization before and after this matrix. An earlier matrix attempt was discarded because its first iterations ran roughly 2x slower while the tenant was busy. Per-run tenant utilization was not sampled, so residual interference cannot be excluded; medians and p95 above are reported rather than a single best run.
