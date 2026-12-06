#!/usr/bin/env python3
"""Validate a Phase 0 CUPTI Activity trace against the controlled workload.

Checks, from the CSV and summary written by activity_collector:
  - schema, device, record counts, zero dropped records;
  - every kernel has 0 < duration and start < end;
  - exactly `reps` compute kernels and `reps` memory kernels, alternating;
  - the measured GPU gap between memory and the next compute is at least half
    the requested host gap;
  - host phase means are positive and the host gap matches the request;
  - timestamps are plausible Unix-epoch nanoseconds (observation only).

Exit code 0 = pass, 1 = validation failure, 2 = bad usage/IO.
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path

COMPUTE_MARKER = "phase0_compute_kernel"
MEMORY_MARKER = "phase0_memory_kernel"
UNIX_NS_MIN = 1.5e18  # 2017-07
UNIX_NS_MAX = 2.5e18  # 2049-03


def fail(message: str) -> None:
    print(f"FAIL: {message}")
    raise SystemExit(1)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--trace", required=True, type=Path)
    parser.add_argument("--summary", required=True, type=Path)
    parser.add_argument("--phases", type=Path)
    parser.add_argument("--reps", type=int, required=True)
    parser.add_argument("--gap-us", type=int, default=5000)
    args = parser.parse_args()

    if not args.trace.is_file() or not args.summary.is_file():
        print("ERROR: trace or summary file missing", file=sys.stderr)
        return 2

    summary = json.loads(args.summary.read_text())
    if summary.get("schema") not in (
        "bubblescope.activity_summary.v1",
        "bubblescope.dual_summary.v1",
    ):
        fail(f"unexpected summary schema: {summary.get('schema')}")
    if "GB10" not in summary.get("device_name", ""):
        fail(f"unexpected device: {summary.get('device_name')}")
    if summary.get("compute_capability") != "12.1":
        fail(f"unexpected compute capability: {summary.get('compute_capability')}")
    if summary.get("dropped_records") != 0:
        fail(f"dropped records: {summary.get('dropped_records')}")
    if summary.get("cupti_api_version") != 130001:
        fail(f"unexpected CUPTI API version: {summary.get('cupti_api_version')}")

    rows = list(csv.DictReader(args.trace.open(newline="")))
    if len(rows) != summary.get("csv_rows"):
        fail(f"CSV rows {len(rows)} != summary rows {summary.get('csv_rows')}")

    kernels = [r for r in rows if r["record_type"] == "kernel"]
    compute = [r for r in kernels if COMPUTE_MARKER in r["name"]]
    memory = [r for r in kernels if MEMORY_MARKER in r["name"]]
    if len(compute) != args.reps:
        fail(f"expected {args.reps} compute kernels, got {len(compute)}")
    if len(memory) != args.reps:
        fail(f"expected {args.reps} memory kernels, got {len(memory)}")
    if summary["records"]["kernel"] != 2 * args.reps:
        fail(f"summary kernel count mismatch: {summary['records']['kernel']}")
    if summary["records"]["memset"] < 1:
        fail("expected at least one memset record for buffer initialization")

    for row in rows:
        start, end = int(row["start_ns"]), int(row["end_ns"])
        duration = int(row["duration_ns"])
        if start <= 0 or end <= 0:
            fail(f"non-positive timestamp in {row['record_type']} record")
        if end <= start:
            fail(f"end <= start in {row['record_type']} record")
        if duration != end - start:
            fail(f"duration mismatch in {row['record_type']} record")

    ordered = sorted(kernels, key=lambda r: int(r["start_ns"]))
    for index, row in enumerate(ordered):
        expected = COMPUTE_MARKER if index % 2 == 0 else MEMORY_MARKER
        if expected not in row["name"]:
            fail(f"kernel order mismatch at index {index}: {row['name']}")

    min_gap_requested = args.gap_us * 1000 * 0.5
    for index in range(args.reps - 1):
        memory_end = int(ordered[2 * index + 1]["end_ns"])
        next_start = int(ordered[2 * index + 2]["start_ns"])
        gap = next_start - memory_end
        if gap < min_gap_requested:
            fail(
                f"GPU gap after rep {index} is {gap} ns, "
                f"below half of requested {args.gap_us} us"
            )

    mean_start = int(ordered[0]["start_ns"])
    if not (UNIX_NS_MIN <= mean_start <= UNIX_NS_MAX):
        fail(f"start timestamp {mean_start} is not plausible Unix-epoch ns")

    if args.phases:
        phase_rows = list(csv.DictReader(args.phases.open(newline="")))
        gaps = [r for r in phase_rows if r["phase"] == "gap"]
        if len(gaps) != args.reps:
            fail(f"expected {args.reps} host gap rows, got {len(gaps)}")
        for row in gaps:
            gap_ns = int(row["host_end_ns"]) - int(row["host_start_ns"])
            if gap_ns < args.gap_us * 1000 * 0.8:
                fail(f"host gap {gap_ns} ns shorter than requested sleep")
        means = summary.get("host_phase_means_ns", {})
        for phase in ("compute", "memory", "gap"):
            if means.get(phase, 0) <= 0:
                fail(f"non-positive host phase mean for {phase}")

    span = summary["span"]["max_end_ns"] - summary["span"]["min_start_ns"]
    if span <= 0:
        fail("non-positive trace span")

    print(
        "PASS: "
        f"{len(compute)} compute + {len(memory)} memory kernels, "
        f"{summary['records']['memset']} memset, "
        f"dropped={summary['dropped_records']}, span={span / 1e6:.2f} ms, "
        f"timestamps consistent with Unix-epoch ns"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
