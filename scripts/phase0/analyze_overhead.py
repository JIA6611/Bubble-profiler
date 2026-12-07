#!/usr/bin/env python3
"""Summarize the Task 7 four-configuration overhead experiment.

Inputs: data/phase0/processed/overhead_m7/{none,activity,pm,both}/run_*/.
Output: <root>/overhead_summary.json (atomic) and a stdout table.

The matrix was executed under Docker root because PM Sampling requires
privileges on this host (RmProfilingAdminOnly=1). All four configurations are
measured, not estimated.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import tempfile
from pathlib import Path
from statistics import median, stdev

PHASES = ("compute", "memory", "gap")
CONFIGS = ("none", "activity", "pm", "both")
SUMMARY_FILES = {
    "none": "workload_summary.json",
    "activity": "activity_summary.json",
    "pm": "pm_sampling_summary.json",
    "both": "dual_summary.json",
}


def stats(values: list[float]) -> dict:
    if not values:
        return {"n": 0}
    ordered = sorted(values)

    def pick(frac: float) -> float:
        return ordered[int(frac * (len(ordered) - 1))]

    return {
        "n": len(values),
        "mean": sum(values) / len(values),
        "stdev": stdev(values) if len(values) > 1 else 0.0,
        "min": ordered[0],
        "p05": pick(0.05),
        "median": median(values),
        "p95": pick(0.95),
        "max": ordered[-1],
    }


def atomic_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            out.write(text)
            out.flush()
            os.fsync(out.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def kernel_means(trace: Path) -> dict:
    rows = list(csv.DictReader(trace.open(newline="")))
    result = {}
    for phase, marker in (
        ("compute", "phase0_compute_kernel"),
        ("memory", "phase0_memory_kernel"),
    ):
        durations = [
            int(r["duration_ns"])
            for r in rows
            if r["record_type"] == "kernel" and marker in r["name"]
        ]
        result[phase] = sum(durations) / len(durations) if durations else None
    return result


def host_phase_means(run: Path) -> dict:
    values = {phase: [] for phase in PHASES}
    with (run / "host_phases.csv").open(newline="") as handle:
        for row in csv.DictReader(handle):
            if row["phase"] in values:
                values[row["phase"]].append(
                    int(row["host_end_ns"]) - int(row["host_start_ns"])
                )
    return {phase: sum(v) / len(v) for phase, v in values.items() if v}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    args = parser.parse_args()

    configs = {}
    for name in CONFIGS:
        runs = sorted((args.root / name).glob("run_*/"))
        if not runs:
            print(f"FAIL: no runs for {name}")
            return 1
        phase_values = {phase: [] for phase in PHASES}
        wall_values = []
        kernel_values = {"compute": [], "memory": []}
        pm_samples = []
        for run in runs:
            summary_path = run / SUMMARY_FILES[name]
            if not summary_path.is_file():
                print(f"FAIL: missing {summary_path}")
                return 1
            summary = json.loads(summary_path.read_text())

            means = summary.get("host_phase_means_ns")
            if not means:
                means = host_phase_means(run)
            for phase in PHASES:
                phase_values[phase].append(float(means[phase]))

            if name == "none":
                wall_values.append(float(summary["wall_ns"]))
            else:
                wall_values.append(float(summary["collection_wall_ns"]))

            if name in ("activity", "both"):
                if summary.get("dropped_records") != 0:
                    print(f"FAIL: dropped records in {summary_path}")
                    return 1
                means = kernel_means(run / "activity_trace.csv")
                for phase in kernel_values:
                    if means[phase] is not None:
                        kernel_values[phase].append(means[phase])

            if name in ("pm", "both"):
                pm = summary.get("pm", summary)
                if pm.get("status") != "OK":
                    print(f"FAIL: PM status in {summary_path}")
                    return 1
                overflow = pm.get("overflow", pm.get("hardware_buffer_overflow"))
                if overflow != 0:
                    print(f"FAIL: PM overflow in {summary_path}")
                    return 1
                pm_samples.append(int(pm["samples"]["populated"]))
                if int(pm.get("csv_rows", 0)) <= 0:
                    print(f"FAIL: PM csv rows in {summary_path}")
                    return 1

        configs[name] = {
            "runs": len(runs),
            "phases": {phase: stats(phase_values[phase]) for phase in PHASES},
            "wall_ns": stats(wall_values),
            "gpu_kernel_duration_ns": {
                phase: stats(values) for phase, values in kernel_values.items()
            },
        }
        if pm_samples:
            configs[name]["pm_populated_samples"] = stats(pm_samples)

    def delta(config_name: str) -> dict:
        base = configs["none"]
        measured = configs[config_name]
        result = {}
        for phase in PHASES:
            b = base["phases"][phase]["mean"]
            m = measured["phases"][phase]["mean"]
            result[phase] = {
                "delta_ns": m - b,
                "delta_percent": (m - b) / b * 100.0 if b else None,
            }
        b = base["wall_ns"]["mean"]
        m = measured["wall_ns"]["mean"]
        result["wall"] = {
            "delta_ns": m - b,
            "delta_percent": (m - b) / b * 100.0 if b else None,
        }
        return result

    result = {
        "schema": "bubblescope.overhead_summary.v2",
        "experiment": "Task 7 four-configuration controlled workload overhead",
        "reps_per_run": 5,
        "gap_us": 5000,
        "pm_interval_ns": 100000,
        "runs_per_config": 10,
        "execution": (
            "Docker root container (--privileged --gpus all) because PM Sampling "
            "requires privileges under RmProfilingAdminOnly=1; no host "
            "configuration changed"
        ),
        "configs": configs,
        "vs_none": {name: delta(name) for name in CONFIGS[1:]},
        "notes": [
            "All phase values are host CLOCK_REALTIME durations over one "
            "workload repetition; 5 repetitions are averaged per run.",
            "none wall_ns covers the workload only. activity/both "
            "collection_wall_ns additionally cover Activity flush; pm/both "
            "additionally cover PM Sampling stop. Deltas are therefore upper "
            "bounds on the steady-state collection cost.",
            "GPU kernel durations are reported separately for activity and "
            "both; they are not host wall time.",
            "10 runs per configuration, interleaved none->activity->pm->both "
            "within each iteration; 5 workload repetitions per run.",
        ],
    }
    atomic_write(
        args.root / "overhead_summary.json",
        json.dumps(result, indent=2) + "\n",
    )

    header = (
        f"{'config':10s} {'compute_ms':>12s} {'memory_ms':>10s} "
        f"{'gap_ms':>10s} {'wall_ms':>10s} {'runs':>5s}"
    )
    print(header)
    for name in CONFIGS:
        c = configs[name]
        print(
            f"{name:10s} "
            f"{c['phases']['compute']['mean'] / 1e6:12.3f} "
            f"{c['phases']['memory']['mean'] / 1e6:10.3f} "
            f"{c['phases']['gap']['mean'] / 1e6:10.3f} "
            f"{c['wall_ns']['mean'] / 1e6:10.3f} "
            f"{c['runs']:5d}"
        )
    for name in CONFIGS[1:]:
        d = result["vs_none"][name]
        print(
            f"{name} vs none: "
            f"compute {d['compute']['delta_percent']:+.2f}%, "
            f"memory {d['memory']['delta_percent']:+.2f}%, "
            f"gap {d['gap']['delta_percent']:+.2f}%, "
            f"wall {d['wall']['delta_percent']:+.2f}%"
        )
    print(f"wrote {args.root / 'overhead_summary.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
