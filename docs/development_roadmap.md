# Development Roadmap

Status: living document. Last revised 2026-12-07 (Phase 0 complete, PASS with
privileged counter route).

Legend: `[ ]` not started, `[~]` in progress, `[x]` done, `[!]` blocked.

## Phase 0 — GB10 Hardware Feasibility Spike

Branch: `phase0/gb10-feasibility`
Goal: prove what CUPTI can reliably measure on GB10 and establish evidence-based timestamp
alignment between Activity and PM Sampling.

| Milestone | Deliverable | Status |
|---|---|---|
| M0 Project Bootstrap | Repo, README, AGENTS.md, .gitignore, docs, branch | [x] |
| M1 Environment Inspection | `reports/phase0/environment_report.md`, env script | [x] |
| M2 Hardware Metric Inventory | capability md + inventory csv/json | [x] |
| M3 Activity Collector | source, build, `activity_trace.csv`, validation | [x] |
| M4 PM Sampling Collector | source, metric set, `pm_sampling_trace.csv`, validation | [x] non-root blocker evidenced; privileged run PASS |
| M5 Dual Collector + Alignment | dual collector, clock-offset probe, alignment report | [x] privileged: 10 dual runs, fused `aligned_trace.csv`, 7,241 valid samples |
| M6 Phase 0 Completion | deep-profiling survey, overhead, final report, Phase 1 recommendation | [x] PASS with privileged counter route |
| M7 Privileged Completion | PM/PC/Range runtime, four-config overhead, fusion, report update | [x] |

Exit criteria:

- [x] Environment and metric capability documented with evidence.
- [x] Activity collector runs; kernel timeline validated.
- [x] PM Sampling collector runs (privileged route): samples, cadence, overflow validated.
- [x] Dual collection works in one process: 10 runs, 20 kernels + ~720 PM samples each,
  0 dropped Activity records.
- [x] Timestamp relation measured: CUPTI → CLOCK_REALTIME offset median 0 ns, p05/p95
  ±8 ns; Activity↔host launch pairing median 22.6 µs; PM cadence median 100,008 ns.
- [x] Overhead measured (>= 10 runs/config) for all four configurations.
- [x] Final verdict published: **PASS (privileged counter route)**. See
  `reports/phase0/final_feasibility_report.md`.

Known platform constraints to carry forward:

- GB10 unified memory; `nvidia-smi` lacks GPU memory usage/clocks/power limit (VERIFIED).
- CUDA 13.0 deprecates parts of the legacy CUPTI profiling API; use documented 2025.3 interfaces.
- Device-level PM samples cannot be attributed to a single kernel under concurrency.
- `RmProfilingAdminOnly: 1` blocks non-root PM/PC/Range counter access. Counter work
  requires the user-authorized privileged container route; no host policy was changed
  (VERIFIED in M7).
- No `dram__*` PM Sampling metrics on GB10; L1TEX/LTS counters are the memory proxies (VERIFIED).
- SM and warp/scheduler metrics cannot share a single-pass PM Sampling config (VERIFIED).
- CUPTI Activity works for the non-root user (VERIFIED in M3/M7).
- Activity timestamps are CLOCK_REALTIME ns on this host: median offset 0 ns, p05/p95
  ±8 ns; PM samples use the same domain with a 100,008 ns median cadence (VERIFIED in M5/M7).
- PC Sampling works under privilege (36 stall reasons, per-PC samples); the configured
  sampling buffer must be distinct from the `GetData` buffer (VERIFIED in M7).
- Range Profiling works under privilege; the official sample collected a 1-pass range
  metric and passed verification. Nsight Compute counters remain unusable here (M7).
- Two of the ten PM metrics are always zero on GB10 (`l1tex__t_sector_hit_rate.pct`,
  `gpc__cgas_active_realtime.avg`); exclude them from semantic analysis (VERIFIED in M7).

## Phase 1 — Operator Microbenchmark and Resource Characterization

Branch: `phase1/operator-microbench`
Status: P1-M0 in progress (infrastructure only). No operator profiles yet.

### P1-M0 — Microbenchmark Infrastructure

| Milestone | Deliverable | Status |
|---|---|---|
| M0.1 | Phase 1 planning, architecture, config/data schema, metric policy | [~] |
| M0.2 | Multi-stream Activity validation (independent, overlapping, event-dependent) | [ ] |
| M0.3 | Config-driven benchmark runner + compute/memory/tiny synthetic workloads | [ ] |
| M0.4 | Activity + PM Sampling integration, phase markers, privileged route | [ ] |
| M0.5 | Four-configuration overhead evaluation, validation, final report | [ ] |

P1-M0 exit criteria:

- [ ] Runner reproduces a run from a JSON config and writes the unified schema.
- [ ] Multi-stream timelines validated with zero dropped Activity records.
- [ ] Activity-only, PM-only, and dual modes run under the authorized route.
- [ ] Four configurations measured for each synthetic workload, >=10 runs each,
      with kernel/phase/total wall and teardown/serialization costs separated.
- [ ] Raw data committed or checksummed; aligned trace reproducible.
- [ ] Final report states PASS / PARTIAL PASS / BLOCKED.

### Later Phase 1 work (after P1-M0 acceptance)

- [ ] Operator catalog: GEMM, Attention, MLP, reduction, memory kernels.
- [ ] Per-operator resource profiles via PM Sampling.
- [ ] Variance and stability analysis.
- [ ] Operator profile schema + dataset.

Exit: operator resource-profile table usable as a context-aware baseline.

## Phase 2 — Transition and Concurrent Benchmarking

Branch: `phase2/context-benchmark`
Tasks:

- [ ] Predecessor-effect matrix.
- [ ] Homogeneous and heterogeneous concurrency experiments.
- [ ] Cache-state and shared-resource contention probes.
- [ ] UMA CPU–GPU bandwidth contention probes.

Exit: quantified context effects with confidence intervals.

## Phase 3 — Profiling Collection and Semantic Mapping

Branch: `phase3/profiling-fusion`
Tasks:

- [ ] Fused Activity + PM Sampling pipeline with measured alignment.
- [ ] Optional PC Sampling integration where supported.
- [ ] Kernel-to-operator semantic mapping.
- [ ] Fused trace schema and validator.

Exit: validated fused trace pipeline.

## Phase 4 — Bubble Detection and Root Cause Attribution

Branch: `phase4/bubble-detection`
Tasks:

- [ ] Temporal bubble detector.
- [ ] Context-aware resource-underutilization detector.
- [ ] Attribution ranking with evidence.
- [ ] Baselines (context-free, static thresholds).
- [ ] Controlled-case evaluation.

Exit: detection/attribution metrics on controlled workloads.

## Phase 5 — Real Workload Evaluation

Branch: `phase5/real-workload`
Tasks:

- [ ] Real DL workload integration (framework-level).
- [ ] End-to-end detection/attribution evaluation.
- [ ] Overhead and usability assessment.

Exit: thesis evaluation results.

## Status Reporting

`reports/phase0/agent_status.md` is updated after every milestone with commit hash and push
status. Milestone commits are pushed individually; nothing waits for phase completion.
