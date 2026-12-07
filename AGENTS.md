# AGENTS.md — BubbleScope Long-Term Development Rules

This file defines the operating rules for every human or AI agent contributing to BubbleScope.
It is normative. When a rule conflicts with convenience, the rule wins.

## 1. Project Mission

BubbleScope detects and attributes GPU performance bubbles in continuous deep-learning
workloads by fusing execution timelines, hardware counters, and warp-scheduling evidence,
with execution context (operator type, preceding kernels, concurrent kernels) as a first-class
input.

Success criterion for the thesis: a reproducible system that (a) detects temporal bubbles and
resource-underutilization episodes from measured data, and (b) produces evidence-backed,
context-aware attributions that beat context-free baselines.

## 2. Phase Map

| Phase | Name | Output |
|---|---|---|
| 0 | GB10 Hardware Feasibility Spike | Verified collector capability, aligned traces, overhead, verdict |
| 1 | Operator Microbenchmark and Resource Characterization | Operator resource profiles |
| 2 | Transition and Concurrent Benchmarking | Context-effect measurements |
| 3 | Profiling Collection and Semantic Mapping | Fused, semantically mapped traces |
| 4 | Bubble Detection and Root Cause Attribution | Detection + attribution algorithms |
| 5 | Real Workload Evaluation | End-to-end evaluation |

Do not implement later-phase functionality during an earlier phase. Phase 0 must not contain
a bubble-detection heuristic presented as a result.

## 3. Technical Stack

- C++17 and CUDA C++ (target `sm_121`, GB10).
- CUPTI 2025.3.1 shipped with CUDA 13.0.
- CMake >= 3.28, GCC 13.3.
- Python 3.12 for analysis and plotting.
- Bash for reproduction scripts.
- Git + GitHub for version control.

Do not upgrade the driver, CUDA Toolkit, CUPTI, or Nsight tools without explicit user approval.
Do not use `sudo` to change system-level configuration.

## 4. CUPTI / Nsight API Rules

These interfaces are distinct and must never be conflated:

1. **CUPTI Activity API** (`cupti_activity.h`): asynchronous activity records, including kernel
   start/end timestamps, stream IDs, correlation IDs.
2. **CUPTI PM Sampling API** (`cupti_pmsampling.h`): periodic device-level hardware metric
   sampling, typically hardware-triggered at a fixed interval.
3. **CUPTI PC Sampling API** (`cupti_pcsampling.h`): per-SM warp/PC sampling for stall and
   scheduler-state analysis.
4. **CUPTI Range Profiling API** (`cupti_range_profiler.h`): multi-pass metric collection over a
   user-defined or kernel-defined range.
5. **Nsight Compute**: an offline/online profiler that may use replay; its timings are not
   original concurrent execution timings.
6. **Nsight Systems**: timeline tracing built on CUPTI Activity and other sources.

Mandatory practices:

- Read the installed headers under `/usr/local/cuda-13.0/targets/sbsa-linux/include` before
  writing code. Do not write CUPTI calls from memory.
- Verify function signatures, enum names, and initialization sequences against the installed
  headers and the official CUDA 13.0 / CUPTI 2025.3 documentation and samples.
- Treat deprecated APIs explicitly. CUDA 13 deprecates parts of the legacy profiling API;
  do not present a deprecated path as the recommended one.
- PM Sampling is not a substitute for Range Profiling, and vice versa.
- PM Sampling values are device-level (or execution-group-level). When kernels overlap, never
  attribute a sample to a single kernel. Mark `attribution_scope` explicitly.
- Do not claim two nanosecond timestamps share a time base without an experiment that proves it.
- Do not use undefined PTX performance-counter registers.
- Do not present Nsight Compute replay timings as original execution timings.

## 5. Directory Structure

```text
src/phase0/activity_collector/     CUPTI Activity collector
src/phase0/pm_sampling_collector/  CUPTI PM Sampling collector
src/phase0/dual_collector/         Combined collection + alignment
scripts/phase0/                    Reproduction, parsing, analysis scripts
data/phase0/raw/                   Raw artifacts (large files may stay local)
data/phase0/processed/             Processed CSV outputs
reports/phase0/                    Reports and status
tests/phase0/                      Validation tests
src/phase1/                        Benchmark harness, synthetic workloads, instrumentation
scripts/phase1/                    Phase 1 drivers and analysis
data/phase1/                       Phase 1 raw and summarized runs
reports/phase1/                    Phase 1 reports and review artifacts
tests/phase1/                      Phase 1 validators
docs/phase1/                       Phase 1 architecture, schema, metric, execution docs
docs/                              Research and design documents
```

Do not restructure core directories without updating this file and the user's approval.

## 6. Coding Standards

- C++17, RAII, no leaked CUDA/CUPTI resources.
- Every CUDA and CUPTI call must have its return code checked. Failures must be reported with
  the call name, error code, and a human-readable message.
- No silent fallback that changes what is being measured.
- Collectors must flush and destroy CUPTI state before process exit.
- CSV schemas are stable and documented. Timestamps are emitted in nanoseconds with an explicit
  `timestamp_domain`/`clock_id` field. Do not mix units.
- Keep the measurement path free of unnecessary synchronization, printing, or file I/O inside
  timed regions.
- Prefer small, single-purpose binaries that accept CLI configuration.
- Python analysis scripts must be deterministic and read only committed or checksummed inputs.

## 7. Git Rules

- `main` holds stable, accepted milestones. Never commit directly to `main` during a phase.
- Work happens on `phase0/gb10-feasibility`; Phase 1 work happens on
  `phase1/operator-microbench` (and later `phaseN/...` branches).
- Never merge a working branch into `main` without explicit user approval.
- Never `git push --force`, never rewrite history, never use an orphan branch to overwrite an
  existing repository.
- Never use `git add .`. Stage explicit paths after reviewing `git status` and `git diff --check`.
- Commit milestones separately, with the agreed message prefixes:
  - `chore(init): ...`
  - `phase0(env): ...`
  - `phase0(metrics): ...`
  - `phase0(activity): ...`
  - `phase0(pmsampling): ...`
  - `phase0(alignment): ...`
  - `phase0(report): ...`
- Every commit must correspond to a verified state: code compiles, the relevant test ran, and the
  report matches the raw data.
- Never commit secrets: `.env`, tokens, SSH private keys, passwords. Never commit large build
  artifacts or unchecked raw traces.
- If a push fails, keep the local commit, record its hash and the error, and report truthfully.
  Never claim GitHub was updated when it was not.
- Update `reports/<phase>/agent_status.md` after each milestone with the commit hash and push status.

## 8. Reproducibility Rules

Every experiment must preserve:

- Inputs and workload parameters.
- Exact commands (recorded in `reports/phase0/command_history.log`).
- Code version (commit hash).
- GPU/software environment.
- Raw output or its location, size, type, and SHA256 when too large to commit.
- Processing script and statistics method.
- Interpretation and known limitations.

A result that cannot be reproduced from the repository is not a result.

## 9. Evidence Discipline

- Mark claims VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION.
- Never fabricate data, CSVs, logs, or successful pushes.
- Never describe a failed or partial experiment as PASS.
- Never use H100/A100 measurements as GB10 measurements.
- Never claim a stall is a root cause of a bubble without a controlled experiment.
- Device-level metrics must not be presented as per-kernel metrics under concurrency.
- Record negative results and blockers; they are part of the research record.

## 10. Phase 0 Completion Criteria

Phase 0 is PASS only if all of the following are evidenced:

- [ ] Repository, docs, and branch are initialized.
- [ ] DGX Spark hardware/software environment is verified and documented.
- [ ] GB10 metric capability is inventoried, with API category distinctions.
- [ ] CUPTI Activity collector runs and produces a kernel timeline.
- [ ] CUPTI PM Sampling collector runs (or its blocker is demonstrated with evidence).
- [ ] Activity + PM Sampling run in one process; timestamp relation is measured.
- [ ] Profiling overhead is measured over >= 10 valid repetitions per configuration.
- [ ] Raw data is traceable and checksummed where not committed.
- [ ] Final feasibility report states PASS / PARTIAL PASS / BLOCKED.

Otherwise the phase is PARTIAL PASS (with an alternative route) or BLOCKED (with evidence).

## 11. Multi-Agent Collaboration

- **Claude Code (this agent / executor)**: environment work, implementation, experiments,
  commits, pushes. Owns the DGX working tree.
- **Codex (Mac / independent reviewer)**: reviews the live DGX working tree over SSH, not only
  pushed commits. The user relays findings; the two agents never edit the same file at once.
- Reviewer comments are recorded and analyzed by the user; do not auto-apply changes to core
  experimental code based on review comments without user approval.
- On a P0-level issue (invalidates conclusions), pause dependent experiments and report to the user.
- Reports and source code must stay in sync at every pushed commit.

### 11.1 Live Independent Review Protocol (normative)

The reviewer must always be able to inspect a consistent, current snapshot of the working tree,
including work that is not yet committed.

Required artifacts (under `reports/<phase>/`; Phase 0 uses `reports/phase0/`,
Phase 1 uses `reports/phase1/`):

| Artifact | Purpose |
|---|---|
| `agent_status.md` | Current milestone, task, commit, push status, blockers, next action |
| `review_checkpoint.md` | Human-readable snapshot of what is done, running, and pending |
| `review_manifest.json` | Machine-readable file list with SHA256 sums and completion state |
| `command_history.log` | Append-only command log with outcomes |
| `findings.md` | Running VERIFIED / ASSUMPTION / RECOMMENDATION / LIMITATION log |
| `logs/` | Captured stdout/stderr of builds, probes, and experiments |

Update triggers — refresh the checkpoint artifacts after **every** logical subtask, compile,
experiment, or key result, not only at milestone boundaries. When a triggered update is not
possible, record the reason in `agent_status.md`.

`review_checkpoint.md` must contain:

1. Current milestone and task.
2. Exact last completed step.
3. Files created/modified since the previous checkpoint.
4. Commands run since the previous checkpoint, with outcomes.
5. Current build/test status.
6. Experiments in progress, with their log files.
7. Known blockers.
8. What the reviewer should inspect first.
9. Explicitly incomplete or unverified items.
10. Timestamp and commit/branch of the snapshot.

`review_manifest.json` must contain the schema version, snapshot timestamp, branch, HEAD commit,
`files` mapping path → `{sha256, size, status}`, `files_in_progress`, and `incomplete_logs`.
Status values: `complete`, `in_progress`, `incomplete`. A file being written must be listed in
`files_in_progress`; a log capturing a still-running process must be listed in
`incomplete_logs`.

Atomic-write and consistency rules:

- Write Markdown and JSON to a temporary file in the same directory, then `mv` it into place.
- Never leave a partially written `.md` or `.json` visible to the reviewer.
- Append to `command_history.log` with a single append write; never rewrite history.
- CSV files are marked ready in the manifest only after the writer has flushed and closed them.
- The executing agent must not edit files while the reviewer holds them; if the reviewer starts
  inspecting, finish the current atomic write and record the state.

Review severity handling:

- **P0** (invalidates a conclusion, falsifies data, or creates a safety/security risk): stop
  dependent experiments, record the issue in `findings.md`, and report to the user. Resume only
  after the user approves the resolution.
- **P1** (material correctness or reproducibility issue): fix before the next milestone commit.
- **P2** (style, documentation, minor efficiency): record and schedule; does not block.

All Git, evidence, and safety rules in Sections 4, 7, 8, and 9 remain in force unchanged.

## 12. Current Verified Environment

Verified on 2026-12-06 (see `reports/phase0/environment_report.md`):

- GPU: NVIDIA GB10, compute capability 12.1, aarch64 SBSA, unified memory.
- Driver 580.178.04; CUDA 13.0 (V13.0.88); CUPTI 2025.3.1.
- Nsight Systems 2025.3.2; Nsight Compute 2025.3.1.
- Ubuntu 24.04.5 LTS; GCC 13.3.0; CMake 3.28.3; Python 3.12.3.
- Network note: `github.com` DNS is misresolved on this host; Git access uses
  `ssh://git@ssh.github.com:443/...` for `origin`.
