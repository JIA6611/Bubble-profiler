#!/usr/bin/env python3
"""Validate Phase 1 benchmark-runner outputs.

For every run directory under --root containing run_metadata.json, checks the
required output files, phase table, Activity phase attribution, kernel counts,
stream assignment, grid/block, correlation uniqueness, dropped records, and
summary/metadata consistency.
"""

import argparse
import csv
import json
import sys
from pathlib import Path

REQUIRED_PHASES = [
    "setup",
    "allocation",
    "initialization",
    "warmup",
    "measurement",
    "collection",
    "cleanup",
]


def add(checks, name, passed, detail):
    checks.append({"name": name, "passed": bool(passed), "detail": detail})


def validate_run(run_dir):
    checks = []
    metadata = json.loads((run_dir / "run_metadata.json").read_text())
    summary = json.loads((run_dir / "run_summary.json").read_text())
    with (run_dir / "workload_phases.csv").open(newline="") as handle:
        phases = list(csv.DictReader(handle))

    add(checks, "metadata_schema",
        metadata.get("schema") == "bubblescope.run_metadata.v1",
        str(metadata.get("schema")))
    add(checks, "summary_schema",
        summary.get("schema") == "bubblescope.run_summary.v1",
        str(summary.get("schema")))
    add(checks, "summary_status_ok", summary.get("status") == "OK",
        str(summary.get("status")))
    add(checks, "run_id_consistent",
        metadata.get("run_id") == summary.get("run_id"),
        f"{metadata.get('run_id')} vs {summary.get('run_id')}")
    add(checks, "gpu_reported", metadata.get("gpu_name") == "NVIDIA GB10",
        str(metadata.get("gpu_name")))
    add(checks, "compute_capability", metadata.get("compute_capability") == "12.1",
        str(metadata.get("compute_capability")))

    phase_names = [row["phase_type"] for row in phases]
    add(checks, "phase_sequence", phase_names == REQUIRED_PHASES,
        str(phase_names))
    ids = [int(row["phase_id"]) for row in phases]
    add(checks, "phase_ids_contiguous", ids == list(range(len(phases))),
        str(ids))
    chronological = True
    previous_end = 0
    for row in phases:
        start = int(row["start_timestamp_ns"])
        end = int(row["end_timestamp_ns"])
        chronological = chronological and end >= start >= previous_end
        previous_end = end
    add(checks, "phase_timestamps_monotonic", chronological,
        "each phase starts at/after the previous end")

    measurement = next(row for row in phases if row["phase_type"] == "measurement")
    measurement_ns = int(measurement["end_timestamp_ns"]) - int(
        measurement["start_timestamp_ns"]
    )
    add(checks, "measurement_nonzero", measurement_ns > 0,
        f"{measurement_ns} ns")

    repetitions = summary["workload"]["repetitions"]
    add(checks, "repetitions_positive", repetitions > 0, str(repetitions))
    add(checks, "metadata_repetitions_match",
        metadata["repetitions"] == repetitions,
        f"{metadata['repetitions']} vs {repetitions}")

    blocks = metadata["grid"][0]
    threads = metadata["block"][0]
    add(checks, "grid_block_consistent",
        blocks == summary["workload"]["blocks"]
        and threads == summary["workload"]["threads"],
        f"grid={blocks} block={threads} summary="
        f"{summary['workload']['blocks']}/{summary['workload']['threads']}")

    if summary["activity"]["enabled"]:
        activity_path = run_dir / "activity_trace.csv"
        add(checks, "activity_file_exists", activity_path.exists(),
            str(activity_path.name))
        if activity_path.exists():
            with activity_path.open(newline="") as handle:
                kernels = [
                    row for row in csv.DictReader(handle)
                    if row["record_type"] == "kernel"
                ]
            warmup_id = next(
                row["phase_id"] for row in phases if row["phase_type"] == "warmup"
            )
            measurement_id = measurement["phase_id"]
            measurement_rows = [k for k in kernels if k["phase_id"] == measurement_id]
            warmup_rows = [k for k in kernels if k["phase_id"] == warmup_id]
            other_rows = [
                k for k in kernels
                if k["phase_id"] not in (warmup_id, measurement_id)
            ]
            add(checks, "activity_phase_ids_known",
                not other_rows,
                f"warmup={len(warmup_rows)} measurement={len(measurement_rows)} "
                f"other={len(other_rows)}")
            add(checks, "measurement_kernel_count",
                len(measurement_rows) == repetitions,
                f"{len(measurement_rows)} vs {repetitions}")
            add(checks, "warmup_kernel_count",
                len(warmup_rows) > 0,
                f"{len(warmup_rows)} rows in the warm-up phase")
            measurement_streams = {k["stream_id"] for k in measurement_rows}
            add(checks, "measurement_stream_count",
                len(measurement_streams) == metadata["stream_count"],
                f"{len(measurement_streams)} vs {metadata['stream_count']}")
            add(checks, "correlation_ids_unique",
                len({k["correlation_id"] for k in kernels}) == len(kernels),
                f"unique={len({k['correlation_id'] for k in kernels})} "
                f"rows={len(kernels)}")
            add(checks, "grid_block_match",
                all(
                    int(k["grid_x"]) == blocks
                    and int(k["block_x"]) == threads
                    for k in kernels
                ),
                "every record matches metadata grid/block")
            add(checks, "dropped_records_zero",
                int(summary["activity"]["dropped_records"]) == 0,
                str(summary["activity"]["dropped_records"]))
            add(checks, "activity_record_count_consistent",
                int(summary["activity"]["records"]) == len(kernels),
                f"summary={summary['activity']['records']} csv={len(kernels)}")
    else:
        add(checks, "no_activity_file_in_none_mode",
            not (run_dir / "activity_trace.csv").exists(),
            "activity_trace.csv absent")
        add(checks, "activity_disabled_in_summary",
            summary["activity"]["enabled"] is False,
            str(summary["activity"]["enabled"]))

    passed = all(item["passed"] for item in checks)
    return {
        "run_dir": str(run_dir),
        "run_id": metadata["run_id"],
        "profiling_mode": summary["profiling_mode"],
        "measurement_ns": measurement_ns,
        "repetitions": repetitions,
        "checks": checks,
        "passed": passed,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    args = parser.parse_args()
    root = Path(args.root)

    run_dirs = sorted(
        path for path in root.iterdir()
        if path.is_dir() and (path / "run_metadata.json").exists()
    )
    if not run_dirs:
        print(f"no runs found under {root}", file=sys.stderr)
        return 2

    results = [validate_run(path) for path in run_dirs]
    payload = {
        "schema": "bubblescope.harness_validation.v1",
        "root": str(root),
        "runs": results,
        "all_passed": all(item["passed"] for item in results),
    }
    (root / "harness_validation.json").write_text(
        json.dumps(payload, indent=2) + "\n"
    )

    lines = [
        "# Phase 1 Harness Validation",
        "",
        "| Run ID | Mode | Measurement (ms) | Repetitions | Result |",
        "|---|---|---:|---:|---|",
    ]
    for result in results:
        lines.append(
            f"| {result['run_id']} | {result['profiling_mode']} | "
            f"{result['measurement_ns'] / 1e6:.3f} | {result['repetitions']} | "
            f"{'PASS' if result['passed'] else 'FAIL'} |"
        )
    lines.append("")
    for result in results:
        failed = [c for c in result["checks"] if not c["passed"]]
        if failed:
            lines.append(f"## {result['run_id']} failures")
            for check in failed:
                lines.append(f"- {check['name']}: {check['detail']}")
            lines.append("")
    (root / "harness_validation.md").write_text("\n".join(lines))

    for result in results:
        print(
            f"{result['run_id']}: "
            f"{'PASS' if result['passed'] else 'FAIL'} "
            f"({result['repetitions']} reps, "
            f"{result['measurement_ns'] / 1e6:.3f} ms)"
        )
    print(f"overall: {'PASS' if payload['all_passed'] else 'FAIL'}")
    return 0 if payload["all_passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
