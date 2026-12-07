#!/usr/bin/env python3
"""Validate Phase 1 multi-stream CUPTI Activity traces.

Checks every scenario's activity_trace.csv against summary.json:
kernel names, timestamps, duration, stream IDs, correlation IDs, grid/block,
phase attribution, dropped records, and the actual GPU overlap. Scenario B
requires real overlap; scenario C requires event-ordered, non-overlapping
kernels; scenario D requires per-stream ordering.

Usage:
  python3 tests/phase1/validate_multistream.py --root DATA_DIR
"""

import argparse
import csv
import json
import math
import sys
from pathlib import Path

TOLERANCE_NS = 2000


def read_activity_csv(path):
    rows = []
    with path.open(newline="") as handle:
        for row in csv.DictReader(handle):
            if row["record_type"] != "kernel":
                continue
            rows.append(
                {
                    "name": row["name"],
                    "start_ns": int(row["start_ns"]),
                    "end_ns": int(row["end_ns"]),
                    "duration_ns": int(row["duration_ns"]),
                    "stream_id": int(row["stream_id"]),
                    "correlation_id": int(row["correlation_id"]),
                    "grid": (
                        int(row["grid_x"]),
                        int(row["grid_y"]),
                        int(row["grid_z"]),
                    ),
                    "block": (
                        int(row["block_x"]),
                        int(row["block_y"]),
                        int(row["block_z"]),
                    ),
                    "phase_id": int(row["phase_id"]),
                    "run_id": row["run_id"],
                }
            )
    return rows


def overlap_ns(a, b):
    return max(0, min(a[1], b[1]) - max(a[0], b[0]))


def union_busy_ns(intervals):
    if not intervals:
        return 0
    ordered = sorted(intervals)
    total = 0
    current_start, current_end = ordered[0]
    for start, end in ordered[1:]:
        if start > current_end:
            total += current_end - current_start
            current_start, current_end = start, end
        else:
            current_end = max(current_end, end)
    total += current_end - current_start
    return total


def add_check(checks, name, passed, detail):
    checks.append({"name": name, "passed": bool(passed), "detail": detail})


def common_checks(checks, summary, kernels):
    launches = summary["launches"]
    activity = summary["activity"]
    expected_names = sorted(item["kernel"] for item in launches)
    actual_names = sorted(item["name"] for item in kernels)
    add_check(
        checks,
        "kernel_count",
        len(kernels) == len(launches),
        f"records={len(kernels)} expected={len(launches)}",
    )
    add_check(
        checks,
        "kernel_names",
        actual_names == expected_names,
        f"records={actual_names} expected={expected_names}",
    )
    add_check(
        checks,
        "dropped_records_zero",
        activity["dropped_records"] == 0,
        f"dropped={activity['dropped_records']}",
    )
    add_check(
        checks,
        "correlation_ids_unique",
        len({k["correlation_id"] for k in kernels}) == len(kernels),
        f"unique={len({k['correlation_id'] for k in kernels})} "
        f"records={len(kernels)}",
    )
    add_check(
        checks,
        "timestamps_monotonic_per_record",
        all(k["end_ns"] >= k["start_ns"] for k in kernels),
        "end_ns >= start_ns for every record",
    )
    add_check(
        checks,
        "duration_matches_timestamps",
        all(
            k["duration_ns"] == k["end_ns"] - k["start_ns"] and k["duration_ns"] > 0
            for k in kernels
        ),
        "duration_ns equals end_ns - start_ns and is positive",
    )
    expected_grid = tuple(summary["grid"])
    expected_block = tuple(summary["block"])
    add_check(
        checks,
        "grid_block_match",
        all(k["grid"] == expected_grid and k["block"] == expected_block for k in kernels),
        f"grid={expected_grid} block={expected_block}",
    )
    add_check(
        checks,
        "phase_id_attribution",
        all(k["phase_id"] == summary["phase_id"] for k in kernels),
        f"all phase_id={summary['phase_id']}",
    )
    add_check(
        checks,
        "stream_ids_reported",
        len({k["stream_id"] for k in kernels}) == len(activity["stream_ids"]),
        f"csv_streams={len({k['stream_id'] for k in kernels})} "
        f"summary_streams={len(activity['stream_ids'])}",
    )


def scenario_checks(checks, summary, kernels):
    scenario = summary["scenario"]
    launches = summary["launches"]
    expected_streams = 2
    stream_ids = {k["stream_id"] for k in kernels}
    add_check(
        checks,
        "distinct_streams",
        len(stream_ids) == expected_streams,
        f"streams={len(stream_ids)} expected={expected_streams}",
    )

    intervals = [(k["start_ns"], k["end_ns"]) for k in kernels]
    span = max(e for _, e in intervals) - min(s for s, _ in intervals)
    busy = union_busy_ns(intervals)
    metrics = {
        "gpu_span_ns": span,
        "union_busy_ns": busy,
        "gpu_idle_ns": span - busy,
        "host_launch_span_ns": max(x["host_start_ns"] for x in launches)
        - min(x["host_start_ns"] for x in launches),
        "wall_ns": summary["wall_ns"],
    }

    if scenario == "A":
        overlap = overlap_ns(intervals[0], intervals[1])
        metrics["actual_overlap_ns"] = overlap
        metrics["overlap_fraction_of_shorter"] = overlap / min(
            k["duration_ns"] for k in kernels
        )
        metrics["overlap_observed"] = overlap > 0
    elif scenario == "B":
        overlap = overlap_ns(intervals[0], intervals[1])
        shorter = min(k["duration_ns"] for k in kernels)
        metrics["actual_overlap_ns"] = overlap
        metrics["overlap_fraction_of_shorter"] = overlap / shorter
        add_check(
            checks,
            "real_overlap_at_least_half",
            overlap >= 0.5 * shorter,
            f"overlap={overlap} shorter={shorter} "
            f"fraction={overlap / shorter:.3f}",
        )
        add_check(
            checks,
            "busy_fraction_of_span",
            busy / span >= 0.6,
            f"busy={busy} span={span} fraction={busy / span:.3f}",
        )
    elif scenario == "C":
        ordered = sorted(kernels, key=lambda k: k["start_ns"])
        first, second = ordered
        gap = second["start_ns"] - first["end_ns"]
        metrics["inter_kernel_gap_ns"] = gap
        add_check(
            checks,
            "event_dependency_no_overlap",
            overlap_ns(
                (first["start_ns"], first["end_ns"]),
                (second["start_ns"], second["end_ns"]),
            )
            == 0,
            "kernel intervals do not overlap",
        )
        add_check(
            checks,
            "event_dependency_ordering",
            gap >= -TOLERANCE_NS,
            f"kernel2.start - kernel1.end = {gap} ns",
        )
        add_check(
            checks,
            "event_dependency_serialized",
            first["duration_ns"] + second["duration_ns"] <= span + TOLERANCE_NS,
            f"sum_durations={first['duration_ns'] + second['duration_ns']} "
            f"gpu_span={span}",
        )
    elif scenario == "D":
        by_stream = {}
        for kernel in kernels:
            by_stream.setdefault(kernel["stream_id"], []).append(kernel)
        stage_order = [
            "validate_stage1_kernel",
            "validate_stage2_kernel",
            "validate_stage3_kernel",
        ]
        ordered_ok = True
        sequential_ok = True
        detail = []
        for stream_id, stream_kernels in sorted(by_stream.items()):
            stream_kernels.sort(key=lambda k: k["start_ns"])
            names = [k["name"] for k in stream_kernels]
            ordered_ok = ordered_ok and names == stage_order
            for previous, current in zip(stream_kernels, stream_kernels[1:]):
                sequential_ok = sequential_ok and (
                    current["start_ns"] >= previous["end_ns"] - TOLERANCE_NS
                )
            detail.append(f"stream={stream_id} names={names}")
        add_check(
            checks,
            "per_stream_stage_order",
            ordered_ok,
            "; ".join(detail),
        )
        add_check(
            checks,
            "per_stream_sequential",
            sequential_ok,
            "each stream's next kernel starts at/after the previous end",
        )
        add_check(
            checks,
            "three_kernels_per_stream",
            all(len(items) == 3 for items in by_stream.values()),
            f"counts={sorted(len(items) for items in by_stream.values())}",
        )

    return metrics


def validate_run(run_dir):
    summary_path = run_dir / "summary.json"
    csv_path = run_dir / "activity_trace.csv"
    if not summary_path.exists() or not csv_path.exists():
        raise RuntimeError(f"missing summary.json or activity_trace.csv in {run_dir}")
    summary = json.loads(summary_path.read_text())
    kernels = read_activity_csv(csv_path)

    checks = []
    common_checks(checks, summary, kernels)
    metrics = scenario_checks(checks, summary, kernels)
    passed = all(item["passed"] for item in checks)
    return {
        "run_dir": str(run_dir),
        "scenario": summary["scenario"],
        "scenario_name": summary["scenario_name"],
        "run_id": summary["run_id"],
        "kernel_records": len(kernels),
        "stream_ids": sorted({k["stream_id"] for k in kernels}),
        "dropped_records": summary["activity"]["dropped_records"],
        "metrics": metrics,
        "checks": checks,
        "passed": passed,
    }


def write_markdown(path, results):
    lines = [
        "# Phase 1 Multi-stream Activity Validation",
        "",
        "| Scenario | Name | Kernels | Streams | Dropped | Overlap/Gap | Result |",
        "|---|---|---|---|---|---|---|",
    ]
    for result in results:
        metrics = result["metrics"]
        if "actual_overlap_ns" in metrics:
            detail = (
                f"overlap={metrics['actual_overlap_ns']} ns "
                f"({metrics['overlap_fraction_of_shorter']:.3f} of shorter)"
            )
        elif "inter_kernel_gap_ns" in metrics:
            detail = f"gap={metrics['inter_kernel_gap_ns']} ns"
        else:
            detail = "per-stream order"
        lines.append(
            f"| {result['scenario']} | {result['scenario_name']} | "
            f"{result['kernel_records']} | {len(result['stream_ids'])} | "
            f"{result['dropped_records']} | {detail} | "
            f"{'PASS' if result['passed'] else 'FAIL'} |"
        )
    lines.append("")
    lines.append("## Checks")
    lines.append("")
    for result in results:
        lines.append(f"### Scenario {result['scenario']} - {result['scenario_name']}")
        lines.append("")
        for check in result["checks"]:
            status = "PASS" if check["passed"] else "FAIL"
            lines.append(f"- [{status}] {check['name']}: {check['detail']}")
        lines.append("")
    path.write_text("\n".join(lines))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, help="directory containing scenario run dirs")
    args = parser.parse_args()
    root = Path(args.root)

    run_dirs = sorted(
        path for path in root.iterdir() if path.is_dir() and (path / "summary.json").exists()
    )
    if not run_dirs:
        print(f"no scenario runs found under {root}", file=sys.stderr)
        return 2

    results = [validate_run(path) for path in run_dirs]
    results.sort(key=lambda item: item["scenario"])

    payload = {
        "schema": "bubblescope.multistream_validation_report.v1",
        "root": str(root),
        "scenarios": results,
        "all_passed": all(item["passed"] for item in results),
    }
    (root / "validation_summary.json").write_text(json.dumps(payload, indent=2) + "\n")
    write_markdown(root / "validation_summary.md", results)

    for result in results:
        print(
            f"scenario {result['scenario']}: "
            f"{'PASS' if result['passed'] else 'FAIL'} "
            f"({result['kernel_records']} kernels)"
        )
    print(f"overall: {'PASS' if payload['all_passed'] else 'FAIL'}")
    return 0 if payload["all_passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
