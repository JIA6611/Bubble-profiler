# M5 — Timestamp Alignment Validation

Date: 2026-12-06. Revised: 2026-12-07.
Milestone: M5 `phase0(alignment): validate Activity and PM Sampling fusion`
Verdict: **PASS with privileged execution** — Activity↔host verified; Activity↔PM
fusion measured under the user-authorized privileged route. The historical M5
non-root result (fusion blocked) is retained in §3.2/§3.4.

## 0. M7 update (2026-12-07) — Activity↔PM fusion measured

The four-configuration matrix was re-run with 10 runs per configuration and 5
workload repetitions per run under the authorized privileged route (see
`overhead_evaluation.md`). The dual configuration now collects Activity and PM
Sampling in one process.

Artifacts:

- `data/phase0/processed/alignment_m7/aligned_trace.csv` — 7,241 valid PM samples
  joined to the Activity/host timeline.
- `data/phase0/processed/alignment_m7/pm_alignment_summary.json` — per-run and
  aggregate statistics.
- `scripts/phase0/analyze_pm_alignment.py` — fusion analysis.
- `data/phase0/processed/overhead_m7/both/run_1..10/` — source dual runs.

### 0.1 Coexistence and cadence

| Item | Result | Status |
|---|---|---|
| Activity and PM Sampling in one process | Yes; 20 kernels and ~720 PM samples per run, 0 dropped Activity records | VERIFIED |
| PM sample cadence | median 100,008 ns; run-level p95 100,041 ns | VERIFIED |
| PM sample interval count (valid) | 7,241 over 10 runs (one startup anomaly excluded per run) | VERIFIED |
| Hardware-buffer overflow | 0 in all 20 PM/dual matrix runs | VERIFIED |
| PM timestamp domain | Same `CLOCK_REALTIME` ns timeline as Activity; sample midpoints fall inside host phase brackets without an epoch transform | VERIFIED |

`first_pm_sample_minus_first_kernel_ns` is −6.3 to −6.9 ms per run: PM collection
starts before the first kernel because the controlled workload allocates 128 MiB
buffers after `Start`. This is expected startup context, not clock skew.

### 0.2 Sample placement

- 50.8% of valid PM sample midpoints fall inside a kernel interval (3,678 / 7,241).
  This matches the workload duty cycle: compute (~6.9 ms) occupies about 54% of the
  steady compute/memory/gap timeline.
- Samples in the 5 ms host gap drop to `sm__cycles_active.avg` mean **450** cycles
  (median 0), versus **224,896** in compute and **241,086** in memory phases.
- The memory phase shows the expected streaming signature: `lts__t_sectors.sum`
  mean **763,717** vs **4,405** in compute, `l1tex__t_sectors.sum` **762,240** vs
  **1,601**, and `lts__average_t_sector_hit_rate_realtime.pct` **0.0** vs **72.4**.
- Two metrics evaluate to zero everywhere on GB10:
  `l1tex__t_sector_hit_rate.pct` (7,241/7,241 zero) and
  `gpc__cgas_active_realtime.avg` (7,241/7,241 zero). They are retained in the raw
  CSV but excluded from semantic claims.

### 0.3 Attribution rule

PM samples are device-level. The fused CSV reports `midpoint_inside_kernel`,
`kernel_overlap_ns`, and `kernel_count` as **context**, not as per-kernel
attribution. No sample is assigned to a single kernel. This preserves the brief's
overlap rule.

## 1. Question

`docs/experiment_plan.md` M5 requires a controlled compute/memory/gap workload run
under four configurations — no profiling, Activity only, PM Sampling only, and
Activity + PM Sampling — with at least 10 valid repetitions each, then asks:

1. Do PM Sampling and Activity coexist in one process?
2. Which timestamp domains do their records use?
3. What is the clock offset and residual alignment error?
4. What is the PM sample latency, and does the hardware buffer overflow?
5. Can PM samples be mapped to specific kernels?
6. Does the metric signal change detectably between compute, memory, and gap phases?
7. How much does each profiler perturb the workload?

This report answers 1–3 for Activity↔host with measurement, and records 1–7 for
the PM side as blocked. No PM sample is fabricated.

## 2. Method

### 2.1 Clock-domain probe

`src/phase0/alignment/clock_offset_probe.cu` measures

```
offset_ns = CLOCK_REALTIME_ns - cuptiGetTimestamp_ns
```

with bracketed, alternating read order: for even samples, two `CLOCK_REALTIME`
reads surround one `cuptiGetTimestamp`; for odd samples, two CUPTI reads
surround one host read. The bracket width bounds the local uncertainty.

Command:

```
./build/src/phase0/alignment/clock_offset_probe \
  --out data/phase0/processed/alignment_m5 --samples 2000
```

### 2.2 Dual collector

`src/phase0/dual_collector/dual_collector.cu` enables Activity tracing
(`CONCURRENT_KERNEL`, `MEMCPY`, `MEMSET`), then attempts the full PM Sampling
setup sequence in the same process. PM setup failure is recorded, not fatal, so
the Activity side still runs and the run is reported as `PARTIAL_PM_BLOCKED`.
The controlled workload now writes host phase boundaries with
`CLOCK_REALTIME` (`phase,rep,host_start_ns,host_end_ns,clock_id`).

Command (canonical run):

```
./build/src/phase0/dual_collector/dual_collector \
  --out data/phase0/processed/alignment_m5/dual \
  --reps 10 --gap-us 5000 --interval-ns 100000 --max-samples 10000
```

### 2.3 Join analysis

`scripts/phase0/analyze_alignment.py` sorts Activity kernel records by
`start_ns`, pairs them with host compute/memory phases by repetition, and
reports `kernel_start - host_start` and `host_end - kernel_end` per launch.

## 3. Results

### 3.1 CUPTI timestamp vs CLOCK_REALTIME

Artifact: `data/phase0/processed/alignment_m5/clock_offset_summary.json`
(2,000 samples; CUPTI API 130001).

| Statistic | Value |
|---|---|
| median offset | **0 ns** |
| p05 / p95 | **-8 ns / +8 ns** |
| median absolute deviation | 8 ns |
| mean / stdev | -62.7 ns / 2,769.5 ns |
| min / max | -123,889 ns / +8 ns |
| samples within ±100 ns | **1,999 / 2,000** |
| bracket width median / p95 | 48 ns / 64 ns |

The single >1 µs outlier is sample 0 (-123.9 µs), the first iteration after
process start; its bracket was also the largest (247.9 µs), consistent with
scheduler preemption during probe warm-up. Every other sample is within ±8 ns.

**VERIFIED:** On this host, `cuptiGetTimestamp` returns nanoseconds on the
`CLOCK_REALTIME` timeline. The median offset is zero at the probe's resolution,
so no epoch correction is needed to compare CUPTI Activity timestamps with host
`CLOCK_REALTIME` timestamps.

**LIMITATION:** This measures the clock relation, not event-pairing accuracy.
Host launch and synchronization latency (below) is orders of magnitude larger
than the clock offset.

### 3.2 Dual-process attempt and Activity trace

Artifact: `data/phase0/processed/alignment_m5/dual/dual_summary.json`.

| Item | Result |
|---|---|
| PM setup | stopped at `cuptiPmSamplingGetCounterAvailability(fill)`, code 35 `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` |
| PM samples | 0 (no PM CSV created) |
| Activity kernels | 20 (10 compute + 10 memory) |
| Activity memset | 1 |
| Activity memcpy | 0 |
| Dropped Activity records | 0 |
| Trace span | 124.48 ms |
| Validation | `PASS: 10 compute + 10 memory kernels, 1 memset, dropped=0` |

**VERIFIED:** Activity tracing remains functional in a process whose PM
Sampling initialization failed at the counter-availability stage. The failure
does not corrupt or abort Activity collection.

**VERIFIED (scope of the claim):** this demonstrates failure isolation, not
coexistence of running Activity and running PM Sampling. PM Sampling never
started, so question 1 remains open for the success path.

### 3.3 Activity ↔ host pairing

Artifact: `data/phase0/processed/alignment_m5/dual/activity_host_alignment.json`
(10 reps, n=20 launches, identity clock mapping).

| Delta | min | median | p95 | max |
|---|---|---|---|---|
| `kernel_start - host_start` (launch latency) | 5.2 µs | **22.6 µs** | 69.2 µs | 153.2 µs |
| `host_end - kernel_end` (sync + return) | 0.7 µs | **1.1 µs** | 1.9 µs | 1.9 µs |

The per-launch table is
`data/phase0/processed/alignment_m5/dual/activity_host_alignment.csv`.

**VERIFIED:** With identity mapping, Activity kernel intervals fall inside the
corresponding host phase brackets within tens of microseconds. The residual is
host/GPU scheduling and synchronization latency, not clock skew; the measured
clock offset (±8 ns) is negligible against it.

**VERIFIED:** `host_phase_means_ns` from this run: compute 6.886 ms, memory
0.524 ms, gap 5.384 ms for a requested 5,000 µs sleep. Values are durations, so
they remain comparable to the M3 run even though M3 used `CLOCK_MONOTONIC`.

### 3.4 PM sample timestamps

**BLOCKED:** no PM samples exist. The PM timestamp domain, sample latency,
hardware-buffer overflow behavior, sample-to-kernel mapping, and per-phase
metric response are all unmeasured on this host. The collector reports
`sampling_interval: 0` and `config_passes: 0` because configuration is never
reached.

## 4. Answers to the M5 questions

| # | Question | Answer | Status |
|---|---|---|---|
| 1 | Do PM Sampling and Activity coexist? | PM initialization in the same process as running Activity fails at counter availability; running coexistence untested | BLOCKED |
| 2 | Timestamp domains? | Activity = `CLOCK_REALTIME` ns (verified); PM domain unknown | PARTIAL |
| 3 | Offset and residual error? | Offset median 0 ns, p05/p95 ±8 ns; residual event pairing ~22.6 µs median launch latency | VERIFIED (Activity↔host) |
| 4 | Sample latency / overflow? | No samples; unmeasured | BLOCKED |
| 5 | Sample-to-kernel mapping? | No samples; CUPTI PM Sampling provides device-level samples even when available | BLOCKED |
| 6 | Per-phase signal? | No PM signal | BLOCKED |
| 7 | Profiler perturbation? | Deferred to M6/Task 7 overhead evaluation | PARTIAL |

## 5. Fusion conclusion

**VERIFIED (2026-12-07):** with the authorized privileged route, the milestone's
core deliverable exists: `data/phase0/processed/alignment_m7/aligned_trace.csv`
contains Activity records and PM samples on one `CLOCK_REALTIME` timeline, from
10 dual runs with ≥10 repetitions per configuration. Identity mapping is used;
no epoch correction was needed.

**RECOMMENDATION:** use identity mapping between CUPTI Activity timestamps and
host `CLOCK_REALTIME` for Phase 1. Re-check the PM timestamp domain if the driver,
CUPTI version, or privilege route changes.

**LIMITATION:** PM Sampling is device-level. The fused CSV annotates kernel
overlap but does not assign samples to individual kernels. Two metrics are always
zero on GB10 and must not be used semantically. The historical non-root fusion
blocker remains accurately recorded in §3.2/§3.4.

## 6. Limitations

- The clock probe and dual run are single-process, single-GPU, single-stream
  experiments on one GB10 host.
- The launch-latency distribution is workload- and load-dependent; it is not a
  general synchronization bound.
- The first clock sample is a process-start outlier and is retained in the
  statistics to make the tail visible.
- No claim is made about PM Sampling timestamp units (ns, cycles, or otherwise)
  until samples are collected.

## 7. Reproduce

```
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j8
./build/src/phase0/alignment/clock_offset_probe \
  --out data/phase0/processed/alignment_m5 --samples 2000
./build/src/phase0/dual_collector/dual_collector \
  --out data/phase0/processed/alignment_m5/dual \
  --reps 10 --gap-us 5000 --interval-ns 100000 --max-samples 10000
python3 tests/phase0/validate_activity_trace.py \
  --trace data/phase0/processed/alignment_m5/dual/activity_trace.csv \
  --summary data/phase0/processed/alignment_m5/dual/dual_summary.json \
  --phases data/phase0/processed/alignment_m5/dual/host_phases.csv \
  --reps 10 --gap-us 5000
python3 scripts/phase0/analyze_alignment.py \
  --trace data/phase0/processed/alignment_m5/dual/activity_trace.csv \
  --phases data/phase0/processed/alignment_m5/dual/host_phases.csv \
  --out data/phase0/processed/alignment_m5/dual --reps 10
```

The expected PM result on this host/user is exit 0 with
`pm_status=PM_BLOCKED` and zero PM samples; a privileged run or
`RmProfilingAdminOnly=0` is required to exercise the success path.
