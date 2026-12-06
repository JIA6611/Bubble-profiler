# BubbleScope

**Context-Aware GPU Performance Bubble Detection and Attribution for Continuous Deep Learning Workloads**

面向深度学习连续执行工作负载的 GPU 性能气泡检测与上下文感知归因系统

BubbleScope is a research system that fuses GPU execution timelines, hardware performance
counters, and warp-scheduling evidence to detect and explain performance bubbles in continuous
deep-learning workloads. The project is developed and evaluated on an NVIDIA DGX Spark
(Grace Blackwell GB10) and is intended as a long-term thesis research codebase.

## Research Questions

1. Are there unreasonable execution gaps between GPU kernels (temporal bubbles)?
2. While a kernel runs, do compute, memory, and scheduling resources deviate significantly from
   a context-appropriate reference state (resource underutilization)?
3. Do preceding or concurrent kernels change a kernel's observed performance (context interference)?
4. Can execution timelines, hardware metrics, and warp-scheduling information be fused to locate
   bubbles and attribute plausible root causes?
5. Does context-aware operator resource profiling improve detection and attribution accuracy?

## System Pipeline (Long-Term)

```text
Operator Characterization
          |
          v
Context Benchmarking
          |
          v
GPU Execution Observation
          |
          v
Semantic Mapping & Time Alignment
          |
          v
Multi-source Feature Fusion
          |
          v
Bubble Detection
          |
          v
Root Cause Attribution
```

## Hardware and Software Environment

Verified on the development machine on 2026-12-06:

| Item | Verified Value | Status |
|---|---|---|
| GPU | NVIDIA GB10 (Blackwell), compute capability 12.1 | VERIFIED |
| Architecture | aarch64 (SBSA), Grace Blackwell SoC | VERIFIED |
| OS | Ubuntu 24.04.5 LTS, kernel 7.0.0-1019-nvidia | VERIFIED |
| Driver | 580.178.04 | VERIFIED |
| CUDA Toolkit | 13.0 (V13.0.88) | VERIFIED |
| CUPTI | 2025.3.1 (`libcupti.so.2025.3.1`) | VERIFIED |
| Nsight Systems | 2025.3.2.474 | VERIFIED |
| Nsight Compute | 2025.3.1.0 | VERIFIED |
| Compiler | GCC/G++ 13.3.0 | VERIFIED |
| CMake | 3.28.3 | VERIFIED |
| Python | 3.12.3 | VERIFIED |

CUPTI headers and libraries are installed at:

- Headers: `/usr/local/cuda-13.0/targets/sbsa-linux/include`
- Libraries: `/usr/local/cuda-13.0/targets/sbsa-linux/lib`

> GB10 uses a unified-memory SoC design. `nvidia-smi` reports GPU memory usage as
> "Not Supported" and does not expose memory clocks or a power limit. This affects how
> memory-related metrics and overhead must be interpreted. Details are recorded in
> `reports/phase0/environment_report.md`.

## Repository Layout

```text
Bubble-profiler/
├── README.md
├── AGENTS.md
├── .gitignore
├── CMakeLists.txt
├── docs/                    # Research scope, architecture, experiment plan, roadmap
├── src/phase0/              # CUPTI Activity, PM Sampling, and dual collectors
├── scripts/phase0/          # Reproduction and analysis scripts
├── data/phase0/raw/         # Raw traces (large files may stay local; see reports)
├── data/phase0/processed/   # Processed CSV results
├── reports/phase0/          # Environment, validation, alignment, overhead, final reports
└── tests/phase0/            # Phase 0 validation tests
```

## Build

Nothing is built in M0; the build tree is established in later milestones. The intended flow is:

```bash
cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121
cmake --build build -j"$(nproc)"
```

CUDA 13.0 is required. The target GPU is `sm_121` (GB10). Do not build for `sm_90` or other
architectures and present the results as GB10 measurements.

## Phase 0 Experiment Flow

Phase 0 is a hardware feasibility spike, not a bubble-detection implementation:

1. Inspect the DGX Spark software stack and CUPTI installation.
2. Inventory GB10 metric capabilities across PM Sampling, Range Profiling, PC Sampling,
   and Nsight Compute.
3. Build a minimal CUPTI Activity collector (kernel timeline).
4. Build a minimal CUPTI PM Sampling collector (device-level hardware metrics).
5. Run both collectors in one process over a controlled compute/memory/gap workload,
   and validate timestamp alignment with measured evidence.
6. Measure profiling overhead across four configurations.
7. Publish a feasibility verdict: PASS / PARTIAL PASS / BLOCKED.

### Phase 0 Result: PARTIAL PASS

- **Verified:** CUPTI Activity timeline collection works for a non-root user on GB10;
  10-repetition traces pass validation with zero dropped records; Activity timestamps
  map to host `CLOCK_REALTIME` (median offset 0 ns, p05/p95 ±8 ns).
- **Blocked:** PM Sampling, PC Sampling, and Range Profiling counter paths fail with
  `CUPTI_ERROR_INSUFFICIENT_PRIVILEGES` under `RmProfilingAdminOnly: 1`. No PM
  samples, fused trace, or counter-based attribution are claimed.
- **Measured:** Activity wall overhead was +4.45% (72.0 → 75.2 ms) on the controlled
  workload; PM and both-enabled overhead are blocked.
- Detail: [final feasibility report](reports/phase0/final_feasibility_report.md),
  [deep profiling survey](reports/phase0/deep_profiling_capability.md),
  [overhead evaluation](reports/phase0/overhead_evaluation.md).

## Documentation

- [Research Scope](docs/research_scope.md)
- [System Architecture](docs/system_architecture.md)
- [Experiment Plan](docs/experiment_plan.md)
- [Development Roadmap](docs/development_roadmap.md)
- [Phase 0 Status](reports/phase0/agent_status.md)
- [Phase 0 Findings](reports/phase0/findings.md)

## Evidence Conventions

Every document marks statements as one of:

- **VERIFIED** — reproduced on the target machine, with command/log/artifact referenced.
- **ASSUMPTION** — believed but not yet tested on GB10.
- **RECOMMENDATION** — a proposed design or next step.
- **LIMITATION** — a known constraint of the hardware, driver, API, or methodology.

Research intent is never presented as an experimental conclusion. Failed experiments and
blockers are committed, not hidden.

## Branching

- `main` — stable, reviewed milestones.
- `phase0/gb10-feasibility` — current Phase 0 work.
- Future: `phase1/operator-microbench`, `phase2/context-benchmark`, `phase3/profiling-fusion`,
  `phase4/bubble-detection`, `phase5/real-workload`.

## License / Use

This repository is a personal graduate research project. No license has been selected yet.
