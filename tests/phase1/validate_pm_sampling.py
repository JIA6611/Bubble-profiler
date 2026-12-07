#!/usr/bin/env python3
"""Validate Phase 1 PM Sampling integration.

Checks the long-format pm_sampling_trace.csv, metric-list identity, sample
windows, measurement-phase validity classification, summary counts, and the
BLOCKED contract (no fabricated samples without counter privileges).

PM data is device-level. This validator never expects or accepts per-kernel
attribution fields.
"""

import argparse
import csv
import hashlib
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

EXPECTED_HEADER = [
    "run_id",
    "sample_id",
    "raw_timestamp",
    "evaluation_window_start",
    "evaluation_window_end",
    "actual_interval",
    "metric_name",
    "metric_value",
    "metric_unit",
    "metric_set_version",
    "privilege_mode",
    "valid_status",
]
CORE_METRICS = [
    "sm__cycles_active.avg",
    "sm__cycles_elapsed.avg",
    "gpu__time_duration.sum",
    "lts__t_sectors.sum",
    "lts__average_t_sector_hit_rate_realtime.pct",
]
VALID_STATUSES = {"valid", "boundary", "outside", "startup_anomaly"}
FORBIDDEN_COLUMNS = {"kernel_id", "correlation_id", "kernel_name", "stream_id"}


def add(checks, name, passed, detail):
    checks.append({"name": name, "passed": bool(passed), "detail": detail})


def classify(sample_id, start, end, measurement_start, measurement_end, interval):
    duration = end - start
    invalid = end <= start
    if sample_id == 0 and (invalid or duration > 2 * interval):
        return "startup_anomaly"
    if invalid or end <= measurement_start or start >= measurement_end:
        return "outside"
    if start >= measurement_start and end <= measurement_end:
        return "valid"
    return "boundary"


def validate_run(run_dir, expected_status):
    checks = []
    metadata = json.loads((run_dir / "run_metadata.json").read_text())
    summary = json.loads((run_dir / "run_summary.json").read_text())
    with (run_dir / "workload_phases.csv").open(newline="") as handle:
        phases = list(csv.DictReader(handle))
    measurement = next(row for row in phases if row["phase_type"] == "measurement")
    measurement_start = int(measurement["start_timestamp_ns"])
    measurement_end = int(measurement["end_timestamp_ns"])

    pm_csv = run_dir / "pm_sampling_trace.csv"
    add(checks, "pm_enabled", metadata.get("pm_sampling_enabled") is True,
        str(metadata.get("pm_sampling_enabled")))
    add(checks, "pm_csv_exists", pm_csv.exists(), str(pm_csv.name))
    add(checks, "no_dram_metrics",
        all(not name.startswith("dram__") for name in metadata.get("metric_list", [])),
        "no dram__* names in metric list")
    names = metadata.get("metric_list", [])
    add(checks, "metric_list_size", len(names) == 10, str(len(names)))
    add(checks, "core_metrics_present",
        all(name in names for name in CORE_METRICS),
        "core five present" if all(n in names for n in CORE_METRICS) else "missing")
    joined = "".join(name + "\n" for name in names)
    expected_hash = hashlib.sha256(joined.encode()).hexdigest()
    add(checks, "metric_list_sha256",
        metadata.get("metric_list_sha256") == expected_hash,
        f"{metadata.get('metric_list_sha256')} vs {expected_hash}")

    with pm_csv.open(newline="") as handle:
        reader = csv.DictReader(handle)
        header = reader.fieldnames or []
        rows = list(reader)
    add(checks, "pm_csv_header", header == EXPECTED_HEADER, str(header))
    add(checks, "no_kernel_attribution_columns",
        not (set(header) & FORBIDDEN_COLUMNS),
        f"forbidden present: {sorted(set(header) & FORBIDDEN_COLUMNS)}")

    pm_status = summary.get("pm", {}).get("status")
    if expected_status == "blocked":
        add(checks, "summary_blocked", summary.get("status") == "BLOCKED",
            str(summary.get("status")))
        add(checks, "pm_status_blocked", pm_status == "blocked", str(pm_status))
        add(checks, "no_fabricated_samples", len(rows) == 0,
            f"{len(rows)} pm rows")
        add(checks, "error_recorded",
            isinstance(summary.get("error"), dict)
            and summary["error"].get("code") == 35,
            str(summary.get("error")))
    else:
        add(checks, "summary_ok", summary.get("status") == "OK",
            str(summary.get("status")))
        add(checks, "pm_status_ok", pm_status == "ok", str(pm_status))
        add(checks, "not_overflow",
            summary.get("pm", {}).get("overflow") is False,
            str(summary.get("pm", {}).get("overflow")))
        add(checks, "single_pass",
            summary.get("pm", {}).get("config_passes") == 1,
            str(summary.get("pm", {}).get("config_passes")))
        add(checks, "root_privilege",
            metadata.get("privilege_mode") in {"root_docker", "root_host"},
            str(metadata.get("privilege_mode")))
        add(checks, "pm_rows_present", len(rows) > 0, f"{len(rows)} rows")

    if rows:
        add(checks, "row_count_multiple_of_metrics",
            len(rows) % len(names) == 0, f"{len(rows)} rows / {len(names)} metrics")
        samples = defaultdict(list)
        for row in rows:
            samples[int(row["sample_id"])].append(row)
        sample_ids = sorted(samples)
        add(checks, "sample_ids_contiguous",
            sample_ids == list(range(len(sample_ids))),
            f"{len(sample_ids)} samples")

        interval = int(summary["pm"]["interval_ns"])
        per_sample_ok = True
        per_sample_reason = ""
        classification_ok = True
        classification_reason = ""
        duration_ok = True
        duration_reason = ""
        metric_ok = True
        metric_reason = ""
        unit_ok = True
        unit_reason = ""
        status_counts = Counter()
        for sample_id in sample_ids:
            group = samples[sample_id]
            starts = {row["evaluation_window_start"] for row in group}
            ends = {row["evaluation_window_end"] for row in group}
            intervals = {row["actual_interval"] for row in group}
            statuses = {row["valid_status"] for row in group}
            if len(starts) != 1 or len(ends) != 1 or len(intervals) != 1 or len(statuses) != 1:
                per_sample_ok = False
                per_sample_reason = f"sample {sample_id} inconsistent window"
            if len(group) != len(names):
                metric_ok = False
                metric_reason = f"sample {sample_id} has {len(group)} metrics"
            names_in_group = {row["metric_name"] for row in group}
            if names_in_group != set(names):
                metric_ok = False
                metric_reason = f"sample {sample_id} metric names differ"
            for row in group:
                expected_unit = (
                    "pct" if (row["metric_name"].endswith(".pct")
                              or ".pct_of_peak_sustained_elapsed"
                              in row["metric_name"]) else "value"
                )
                if row["metric_unit"] != expected_unit:
                    unit_ok = False
                    unit_reason = f"{row['metric_name']} unit {row['metric_unit']}"
            start = int(group[0]["evaluation_window_start"])
            end = int(group[0]["evaluation_window_end"])
            status = group[0]["valid_status"]
            status_counts[status] += 1
            if status not in VALID_STATUSES:
                classification_ok = False
                classification_reason = f"unknown status {status}"
            recomputed = classify(sample_id, start, end,
                                  measurement_start, measurement_end, interval)
            if recomputed != status:
                classification_ok = False
                classification_reason = (
                    f"sample {sample_id}: {status} != {recomputed}")
            if sample_id != 0 and not (interval // 2 <= int(group[0]["actual_interval"])
                                       <= interval * 2):
                duration_ok = False
                duration_reason = (
                    f"sample {sample_id} interval {group[0]['actual_interval']}")
        add(checks, "per_sample_consistency", per_sample_ok, per_sample_reason or "ok")
        add(checks, "metric_rows_complete", metric_ok, metric_reason or "ok")
        add(checks, "metric_units", unit_ok, unit_reason or "ok")
        add(checks, "classification_matches_phases", classification_ok,
            classification_reason or "ok")
        add(checks, "sample_interval_near_100us", duration_ok,
            duration_reason or "ok")
        count_fields = {
            "valid": summary["pm"]["valid_samples"],
            "boundary": summary["pm"]["boundary_samples"],
            "outside": summary["pm"]["outside_samples"],
            "startup_anomaly": summary["pm"]["startup_anomaly_samples"],
        }
        add(checks, "summary_status_counts_match",
            all(count_fields[k] == status_counts.get(k, 0) for k in count_fields),
            f"csv={dict(status_counts)} summary={count_fields}")
        if expected_status == "ok":
            add(checks, "valid_samples_present", count_fields["valid"] > 0,
                str(count_fields["valid"]))
            add(checks, "measurement_window_10_20ms",
                10_000_000 <= measurement_end - measurement_start <= 21_000_000,
                f"{measurement_end - measurement_start} ns")

    passed = all(item["passed"] for item in checks)
    return {
        "run_dir": str(run_dir),
        "run_id": metadata.get("run_id"),
        "expected_status": expected_status,
        "summary_status": summary.get("status"),
        "samples": summary.get("pm", {}).get("samples", 0),
        "valid_samples": summary.get("pm", {}).get("valid_samples", 0),
        "checks": checks,
        "passed": passed,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    args = parser.parse_args()
    root = Path(args.root)

    candidates = [root] + sorted(root.rglob("*"))
    run_dirs = [
        path for path in candidates
        if path.is_dir() and (path / "run_metadata.json").exists()
        and (path / "run_summary.json").exists()
    ]
    if not run_dirs:
        print(f"no runs found under {root}", file=sys.stderr)
        return 2

    results = []
    for run_dir in run_dirs:
        summary = json.loads((run_dir / "run_summary.json").read_text())
        expected = "blocked" if summary.get("status") == "BLOCKED" else "ok"
        results.append(validate_run(run_dir, expected))

    payload = {
        "schema": "bubblescope.pm_validation.v1",
        "root": str(root),
        "runs": results,
        "all_passed": all(item["passed"] for item in results),
    }
    (root / "pm_validation.json").write_text(json.dumps(payload, indent=2) + "\n")

    lines = [
        "# Phase 1 PM Sampling Validation",
        "",
        "| Run | Expected | Status | Samples | Valid | Result |",
        "|---|---|---|---:|---:|---|",
    ]
    for result in results:
        lines.append(
            f"| {result['run_id']} | {result['expected_status']} | "
            f"{result['summary_status']} | {result['samples']} | "
            f"{result['valid_samples']} | "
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
    (root / "pm_validation.md").write_text("\n".join(lines))

    for result in results:
        print(
            f"{result['run_id']}: {'PASS' if result['passed'] else 'FAIL'} "
            f"({result['expected_status']}, samples={result['samples']}, "
            f"valid={result['valid_samples']})"
        )
    print(f"overall: {'PASS' if payload['all_passed'] else 'FAIL'}")
    return 0 if payload["all_passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
