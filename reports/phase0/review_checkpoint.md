# Review Checkpoint

Snapshot for the Live Independent Review Protocol (AGENTS.md section 11.1).

## 1. Current Milestone and Task

- Milestone: **M2 — GB10 Metric Capability Inventory**
- Task: finish M2 deliverables, refresh review artifacts, commit and push
  `phase0(metrics): document GB10 profiling capabilities`.

## 2. Last Completed Step

Metric-capability report written and all M2 evidence logs captured. The PM Sampling
permission blocker was isolated to the counter-availability image fill
(`CUPTI_ERROR_INSUFFICIENT_PRIVILEGES`); host-side metric enumeration and single-pass
analysis completed without privileges.

## 3. Files Created or Modified This Checkpoint

Created:

- `reports/phase0/gb10_metric_capability.md`
- `reports/phase0/review_checkpoint.md`
- `scripts/phase0/update_review_manifest.py`
- `src/phase0/metric_inventory/probe_device_support.cu`
- `src/phase0/metric_inventory/enumerate_metrics.cu`
- `src/phase0/metric_inventory/CMakeLists.txt`
- `scripts/phase0/validate_metric_sets.sh`
- `data/phase0/processed/candidate_metrics_ncu_pmsampling.txt`
- `data/phase0/processed/gb10_metric_inventory.csv`
- `data/phase0/processed/gb10_metric_inventory.json`
- `data/phase0/processed/metric_pass_results.csv`
- `data/phase0/processed/pm_sampling_metric_set_v1.txt`
- `reports/phase0/logs/m2_device_support_probe.log`
- `reports/phase0/logs/m2_enumerate_metrics.log`
- `reports/phase0/logs/m2_metric_pass_survey.log`
- `reports/phase0/logs/m2_metric_set_test.log`
- `reports/phase0/logs/m2_official_sample_query.log`

Modified:

- `CMakeLists.txt` (adds `src/phase0/metric_inventory` subdirectory)
- `AGENTS.md` (adds the Live Independent Review Protocol, section 11.1)
- `.gitignore` (allows `reports/phase0/logs/**` evidence logs)
- `docs/development_roadmap.md` (M1/M2 status)
- `reports/phase0/findings.md`, `command_history.log`, `agent_status.md`

## 4. Commands Run Since the Previous Checkpoint

All successful unless marked otherwise:

- Read CUPTI headers under `/usr/local/cuda-13.0/targets/sbsa-linux/include`.
- Built and ran the official `pm_sampling` sample's availability query → error 35.
- `cmake -S . -B build -DCMAKE_CUDA_ARCHITECTURES=121`; `cmake --build build`.
- Ran `probe_device_support` (device support + two-step availability query).
- Ran `enumerate_metrics` (base inventory, pass analysis, metrics-file survey).
- Ran `scripts/phase0/validate_metric_sets.sh` (candidate-set pass counts).
- Ran `ncu --list-sets` (works) and `ncu --query-metrics` (fails `ERR_NVGPUCTRPERM`).

Exact recorded commands and outcomes are in `reports/phase0/command_history.log`.

## 5. Build and Test Status

- Build: **PASS** (all three targets compile for `sm_121`).
- Runtime probe: **PASS** for device support and metric enumeration.
- Runtime sampling: **BLOCKED** by counter permissions; no fabricated data collected.
- No automated test suite exists yet for M2; the pass-count survey is the validation.

## 6. Experiments in Progress

None. M2 is a read-only capability inventory; no experiment is running.

## 7. Known Blockers

- `RmProfilingAdminOnly: 1` prevents non-root PM Sampling and Nsight Compute counter
  queries. M4/M5 depend on a user decision (privileged run, policy change, or documented
  partial result). No sudo or configuration change has been made.

## 8. Review These First

1. `reports/phase0/gb10_metric_capability.md` — capability claims and evidence pointers.
2. `reports/phase0/logs/m2_device_support_probe.log` — the privilege boundary.
3. `data/phase0/processed/metric_pass_results.csv` — 184-metric pass survey.
4. `src/phase0/metric_inventory/enumerate_metrics.cu` — host API usage and schema.
5. `data/phase0/processed/gb10_metric_inventory.json` — 1,496-metric inventory.

## 9. Incomplete or Unverified

- Runtime PM Sampling values and `GPU_TIME_INTERVAL` behavior: unverified (blocked).
- PC Sampling and Range Profiling runtime behavior: device-supported, not exercised.
- M3 Activity collector: not started.
- `review_manifest.json` is generated after this checkpoint is written; its hashes cover the
  final state of this snapshot.
- M2 commit/push pending at snapshot time; status will be recorded in `agent_status.md`.

## 10. Snapshot Metadata

- Timestamp: 2026-12-06 19:25 (Asia/Shanghai)
- Branch: `phase0/gb10-feasibility`
- HEAD at snapshot: `c292f19bcecab8eca0e1c35507a16cb7f958293b` (M1), M2 uncommitted
- Manifest: `reports/phase0/review_manifest.json`
