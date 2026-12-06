#!/usr/bin/env python3
"""Compare CUPTI Activity kernel times with CLOCK_REALTIME host phase times.

Inputs are the activity trace and host phase CSV from a single collector run.
Outputs (written atomically):
  - activity_host_alignment.csv  per-launch joined timing table
  - activity_host_alignment.json summary statistics

This validates the Activity <-> host clock relationship only. It does not
validate Activity <-> PM Sampling fusion; PM samples are unavailable while
counter access is blocked, so no PM columns are fabricated here.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import sys
import tempfile
from pathlib import Path
from statistics import median

COMPUTE = "phase0_compute_kernel"
MEMORY = "phase0_memory_kernel"


def atomic_write_text(path: Path, text: str) -> None:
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


def stats(values: list[int]) -> dict:
    if not values:
        return {"n": 0}
    ordered = sorted(values)

    def pick(frac: float) -> int:
        return ordered[int(frac * (len(ordered) - 1))]

    return {
        "n": len(values),
        "min": ordered[0],
        "p05": pick(0.05),
        "median": int(median(values)),
        "p95": pick(0.95),
        "max": ordered[-1],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--trace", required=True, type=Path)
    parser.add_argument("--phases", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--reps", type=int, required=True)
    args = parser.parse_args()

    rows = list(csv.DictReader(args.trace.open(newline="")))
    kernels = sorted(
        (r for r in rows if r["record_type"] == "kernel"),
        key=lambda r: int(r["start_ns"]),
    )
    if len(kernels) != 2 * args.reps:
        print(f"FAIL: expected {2 * args.reps} kernels, got {len(kernels)}",
              file=sys.stderr)
        return 1

    phases = list(csv.DictReader(args.phases.open(newline="")))
    clock_ids = {r.get("clock_id", "") for r in phases}
    if clock_ids != {"CLOCK_REALTIME"}:
        print(f"FAIL: host phases not in CLOCK_REALTIME: {clock_ids}",
              file=sys.stderr)
        return 1
    by_phase = {}
    for row in phases:
        by_phase.setdefault(row["phase"], []).append(row)
    for phase in ("compute", "memory"):
        if len(by_phase.get(phase, [])) != args.reps:
            print(f"FAIL: expected {args.reps} {phase} host phases",
                  file=sys.stderr)
            return 1

    joined = []
    launch_latency = []
    teardown_latency = []
    pairs = []
    for rep in range(args.reps):
        for phase, kernel in (
            ("compute", kernels[2 * rep]),
            ("memory", kernels[2 * rep + 1]),
        ):
            host = by_phase[phase][rep]
            if phase not in kernel["name"]:
                print(f"FAIL: kernel order mismatch at rep {rep}", file=sys.stderr)
                return 1
            host_start = int(host["host_start_ns"])
            host_end = int(host["host_end_ns"])
            kernel_start = int(kernel["start_ns"])
            kernel_end = int(kernel["end_ns"])
            start_delta = kernel_start - host_start
            end_delta = host_end - kernel_end
            launch_latency.append(start_delta)
            teardown_latency.append(end_delta)
            record = {
                "phase": phase,
                "rep": rep,
                "host_start_ns": host_start,
                "host_end_ns": host_end,
                "kernel_start_ns": kernel_start,
                "kernel_end_ns": kernel_end,
                "gpu_duration_ns": kernel_end - kernel_start,
                "host_duration_ns": host_end - host_start,
                "launch_to_kernel_start_ns": start_delta,
                "kernel_end_to_host_return_ns": end_delta,
                "clock_id": "CLOCK_REALTIME",
            }
            joined.append(record)
            pairs.append(record)

    header = list(joined[0].keys())
    output = [",".join(header)]
    for record in joined:
        output.append(",".join(str(record[key]) for key in header))
    atomic_write_text(args.out / "activity_host_alignment.csv", "\n".join(output) + "\n")

    summary = {
        "schema": "bubblescope.activity_host_alignment.v1",
        "source_trace": str(args.trace),
        "source_phases": str(args.phases),
        "reps": args.reps,
        "clock_mapping": "identity",
        "mapping_basis": (
            "M5 clock_offset_probe: median(CLOCK_REALTIME - cuptiGetTimestamp) "
            "= 0 ns, p05/p95 = -8/+8 ns over 2000 samples; no epoch correction "
            "applied"
        ),
        "launch_to_kernel_start_ns": stats(launch_latency),
        "kernel_end_to_host_return_ns": stats(teardown_latency),
        "pm_fusion": {
            "status": "BLOCKED",
            "reason": (
                "cuptiPmSamplingGetCounterAvailability(fill) returns "
                "CUPTI_ERROR_INSUFFICIENT_PRIVILEGES (35); no PM samples exist "
                "to align"
            ),
        },
        "limitation": (
            "Launch/teardown deltas are host/GPU scheduling latency, not clock "
            "error, and include synchronization overhead."
        ),
    }
    atomic_write_text(
        args.out / "activity_host_alignment.json",
        json.dumps(summary, indent=2) + "\n",
    )

    print(
        "activity_host_alignment: "
        f"launch_to_start median={summary['launch_to_kernel_start_ns']['median']} ns "
        f"p95={summary['launch_to_kernel_start_ns']['p95']} ns, "
        f"kernel_end_to_host_return median="
        f"{summary['kernel_end_to_host_return_ns']['median']} ns "
        f"p95={summary['kernel_end_to_host_return_ns']['p95']} ns"
    )
    print(f"wrote {args.out / 'activity_host_alignment.csv'} and .json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
