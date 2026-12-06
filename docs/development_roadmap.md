# Development Roadmap

Status: living document. Last revised 2026-12-06 (Phase 0 complete, PARTIAL PASS).

Legend: `[ ]` not started, `[~]` in progress, `[x]` done, `[!]` blocked.

## Phase 0 — GB10 Hardware Feasibility Spike

Branch: `phase0/gb10-feasibility`
Goal: prove what CUPTI can reliably measure on GB10 and establish evidence-based timestamp
alignment between Activity and PM Sampling.

| Milestone | Deliverable | Status |
|---|---|---|
| M0 Project Bootstrap | Repo, README, AGENTS.md, .gitignore, docs, branch | [x] |
| M1 Environment Inspection | `reports/phase0/environment_report.md`, env script | [x] |
| M2 Hardware Metric Inventory | capability md + inventory csv/json | [x] (PARTIAL: PM Sampling runtime blocked by counter privileges) |
| M3 Activity Collector | source, build, `activity_trace.csv`, validation | [x] |
| M4 PM Sampling Collector | source, metric set, `pm_sampling_trace.csv`, validation | [!] implemented; runtime blocked by counter privileges |
| M5 Dual Collector + Alignment | dual collector, clock-offset probe, alignment report | [!] partial: Activity↔host verified (offset 0 ±8 ns); PM fusion blocked by counter privileges |
| M6 Phase 0 Completion | deep-profiling survey, overhead, final report, Phase 1 recommendation | [x] PARTIAL PASS (counter paths blocked) |

Exit criteria:

- [x] Environment and metric capability documented with evidence.
- [x] Activity collector runs; kernel timeline validated.
- [x] PM Sampling collector runs, or blocker evidenced (blocker evidenced; no samples).
- [!] Dual collection works in one process (or conflict evidenced) — PM initialization
  failure is isolated from Activity (verified); running coexistence blocked.
- [x] Timestamp relation measured: CUPTI → CLOCK_REALTIME offset median 0 ns, p05/p95
  ±8 ns; Activity↔host launch pairing median 22.6 µs.
- [!] Overhead measured (>= 10 runs/config) for none and Activity (10 each); PM and
  both-enabled blocked.
- [x] Final verdict published: **PARTIAL PASS**. See
  `reports/phase0/final_feasibility_report.md`.

Known platform constraints to carry forward:

- GB10 unified memory; `nvidia-smi` lacks GPU memory usage/clocks/power limit (VERIFIED).
- CUDA 13.0 deprecates parts of the legacy CUPTI profiling API; use documented 2025.3 interfaces.
- Device-level PM samples cannot be attributed to a single kernel under concurrency.
- `RmProfilingAdminOnly: 1` blocks non-root PM Sampling and Nsight Compute counter queries
  (VERIFIED in M2); M4/M5 need a user-approved access route.
- No `dram__*` PM Sampling metrics on GB10; L1TEX/LTS counters are the memory proxies (VERIFIED).
- SM and warp/scheduler metrics cannot share a single-pass PM Sampling config (VERIFIED).
- CUPTI Activity works for the non-root user; PM Sampling does not (VERIFIED in M2/M3).
- Activity timestamps are CLOCK_REALTIME ns on this host: median offset 0 ns, p05/p95
  ±8 ns (VERIFIED in M5). PM Sampling timestamp domain remains unmeasured while blocked.
- PC Sampling enable/configure succeed (36 stall reasons) but Start fails with the same
  permission error; Range Profiling fails at counter availability (VERIFIED in M6).

## Phase 1 — Operator Microbenchmark and Resource Characterization

Branch: `phase1/operator-microbench`
Tasks:

- [ ] Benchmark harness (CUDA C++), operator catalog.
- [ ] Compute/memory/tensor/reduction/attention-like operators.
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
