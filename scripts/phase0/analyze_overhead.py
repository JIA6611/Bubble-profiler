#!/usr/bin/env python3
"""Summarize the Task 7 overhead experiment.

Inputs: data/phase0/processed/overhead_m6/{none,activity}/run_*/ summaries.
Output: overhead_m6/overhead_summary.json (atomic) and a stdout table.

PM Sampling and Activity+PM were not run because counter access is blocked;
the output records them as BLOCKED rather than estimating their overhead.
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


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    args = parser.parse_args()

    configs = {}
    for name in ("none", "activity"):
        summaries = sorted((args.root / name).glob("run_*/"))
        phase_values = {phase: [] for phase in PHASES}
        wall_values = []
        kernel_values = {"compute": [], "memory": []}
        for run in summaries:
            if name == "none":
                summary_path = run / "workload_summary.json"
            else:
                summary_path = run / "activity_summary.json"
            if not summary_path.is_file():
                print(f"FAIL: missing {summary_path}")
                return 1
            summary = json.loads(summary_path.read_text())
            for phase in PHASES:
                phase_values[phase].append(
                    float(summary["host_phase_means_ns"][phase])
                )
            if name == "none":
                wall_values.append(float(summary["wall_ns"]))
            else:
                if summary.get("dropped_records") != 0:
                    print(f"FAIL: dropped records in {summary_path}")
                    return 1
                wall_values.append(float(summary["collection_wall_ns"]))
                means = kernel_means(run / "activity_trace.csv")
                for phase in kernel_values:
                    if means[phase] is not None:
                        kernel_values[phase].append(means[phase])
        configs[name] = {
            "runs": len(summaries),
            "phases": {phase: stats(phase_values[phase]) for phase in PHASES},
            "wall_ns": stats(wall_values),
            "gpu_kernel_duration_ns": {
                phase: stats(values) for phase, values in kernel_values.items()
            },
        }

    overhead = {}
    for phase in PHASES:
        base = configs["none"]["phases"][phase]["mean"]
        measured = configs["activity"]["phases"][phase]["mean"]
        overhead[phase] = {
            "delta_ns": measured - base,
            "delta_percent": (measured - base) / base * 100.0 if base else None,
        }
    base_wall = configs["none"]["wall_ns"]["mean"]
    act_wall = configs["activity"]["wall_ns"]["mean"]
    overhead["wall"] = {
        "delta_ns": act_wall - base_wall,
        "delta_percent": (act_wall - base_wall) / base_wall * 100.0
        if base_wall
        else None,
    }

    result = {
        "schema": "bubblescope.overhead_summary.v1",
        "experiment": "Task 7 controlled workload overhead",
        "reps_per_run": 5,
        "gap_us": 5000,
        "configs": configs,
        "activity_vs_none": overhead,
        "blocked_configs": {
            "pm_sampling": (
                "cuptiPmSamplingGetCounterAvailability(fill): "
                "CUPTI_ERROR_INSUFFICIENT_PRIVILEGES"
            ),
            "activity_plus_pm": (
                "PM side cannot start; dual_collector would run Activity-only"
            ),
        },
        "notes": [
            "All values are host CLOCK_REALTIME phase durations; GPU kernel "
            "durations are reported separately for the Activity configuration.",
            "Wall time excludes CUDA context initialization in both configs.",
            "10 runs per configuration, 5 workload repetitions per run.",
        ],
    }
    atomic_write(
        args.root / "overhead_summary.json",
        json.dumps(result, indent=2) + "\n",
    )

    header = f"{'config':10s} {'compute_ms':>12s} {'memory_ms':>10s} {'gap_ms':>10s} {'wall_ms':>10s}"
    print(header)
    for name in ("none", "activity"):
        c = configs[name]
        print(
            f"{name:10s} "
            f"{c['phases']['compute']['mean'] / 1e6:12.3f} "
            f"{c['phases']['memory']['mean'] / 1e6:10.3f} "
            f"{c['phases']['gap']['mean'] / 1e6:10.3f} "
            f"{c['wall_ns']['mean'] / 1e6:10.3f}"
        )
    print(
        "delta: "
        f"compute {overhead['compute']['delta_percent']:+.2f}%, "
        f"memory {overhead['memory']['delta_percent']:+.2f}%, "
        f"gap {overhead['gap']['delta_percent']:+.2f}%, "
        f"wall {overhead['wall']['delta_percent']:+.2f}%"
    )
    print(f"wrote {args.root / 'overhead_summary.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
