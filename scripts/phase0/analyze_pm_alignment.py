#!/usr/bin/env python3
"""Fuse PM Sampling samples with CUPTI Activity and host phase brackets.

Input: data/phase0/processed/overhead_m7/both/run_*/ (dual_collector output).
Output: <out>/aligned_trace.csv and <out>/pm_alignment_summary.json.

PM Sampling is device-level. This script only places each PM sample on the
host phase timeline and reports whether its midpoint falls inside a kernel
interval; it does not attribute a sample to one kernel.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import tempfile
from pathlib import Path
from statistics import mean, median

PM_METRICS = (
    "sm__cycles_active.avg",
    "sm__cycles_elapsed.avg",
    "gpu__time_duration.sum",
    "lts__t_sectors.sum",
    "lts__average_t_sector_hit_rate_realtime.pct",
    "l1tex__t_sectors.sum",
    "l1tex__t_sector_hit_rate.pct",
    "gpc__cgas_active_realtime.avg",
)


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


def load_phases(path: Path) -> list[tuple[int, int, str]]:
    phases = []
    with path.open(newline="") as handle:
        for row in csv.DictReader(handle):
            phases.append(
                (int(row["host_start_ns"]), int(row["host_end_ns"]), row["phase"])
            )
    phases.sort()
    return phases


def load_activity(path: Path) -> list[dict]:
    records = []
    with path.open(newline="") as handle:
        for row in csv.DictReader(handle):
            records.append(
                {
                    "type": row["record_type"],
                    "name": row["name"],
                    "start": int(row["start_ns"]),
                    "end": int(row["end_ns"]),
                }
            )
    return records


def summarize(values: list[float]) -> dict:
    if not values:
        return {"n": 0}
    ordered = sorted(values)
    return {
        "n": len(ordered),
        "mean": mean(ordered),
        "median": median(ordered),
        "min": ordered[0],
        "p95": ordered[int(0.95 * (len(ordered) - 1))],
        "max": ordered[-1],
    }


def analyze_run(run: Path, interval_ns: int, out_rows: list[dict]) -> dict:
    pm_rows = list(csv.DictReader((run / "pm_sampling_trace.csv").open(newline="")))
    phases = load_phases(run / "host_phases.csv")
    activity = load_activity(run / "activity_trace.csv")
    kernels = [r for r in activity if r["type"] == "kernel"]

    first_phase = min(p[0] for p in phases)
    last_phase = max(p[1] for p in phases)
    first_kernel = min((k["start"] for k in kernels), default=None)

    valid = []
    anomalies = []
    for row in pm_rows:
        start = int(row["start_ns"])
        end = int(row["end_ns"])
        duration = end - start
        if duration <= 0 or duration > 10 * interval_ns:
            anomalies.append(
                {
                    "sample_index": int(row["sample_index"]),
                    "start_ns": start,
                    "end_ns": end,
                    "duration_ns": duration,
                }
            )
            continue
        valid.append((row, start, end))

    phase_counts: dict[str, int] = {}
    phase_metric_values: dict[str, dict[str, list[float]]] = {}
    cadence = []
    kernel_hits = 0
    kernel_overlaps = 0
    for index, (row, start, end) in enumerate(valid):
        mid = (start + end) // 2
        phase = "pre"
        for p_start, p_end, p_name in phases:
            if p_start <= mid < p_end:
                phase = p_name
                break
        else:
            if mid >= last_phase:
                phase = "post"

        overlaps = [
            max(0, min(end, k["end"]) - max(start, k["start"])) for k in kernels
        ]
        overlap_ns = min(sum(overlaps), end - start)
        inside = any(k["start"] <= mid < k["end"] for k in kernels)
        kernel_hits += int(inside)
        kernel_overlaps += int(overlap_ns > 0)

        if index > 0:
            cadence.append(start - valid[index - 1][1])

        phase_counts[phase] = phase_counts.get(phase, 0) + 1
        bucket = phase_metric_values.setdefault(
            phase, {metric: [] for metric in PM_METRICS}
        )
        for metric in PM_METRICS:
            try:
                bucket[metric].append(float(row[metric]))
            except (KeyError, ValueError):
                pass

        out_rows.append(
            {
                "run": run.name,
                "sample_index": row["sample_index"],
                "start_ns": start,
                "end_ns": end,
                "duration_ns": end - start,
                "phase": phase,
                "midpoint_inside_kernel": int(inside),
                "kernel_overlap_ns": overlap_ns,
                "kernel_count": sum(
                    1 for k in kernels if k["start"] < end and k["end"] > start
                ),
                **{metric: row.get(metric, "") for metric in PM_METRICS},
            }
        )

    per_phase = {
        phase: {
            "samples": phase_counts[phase],
            "metrics": {
                metric: summarize(values)
                for metric, values in phase_metric_values[phase].items()
            },
        }
        for phase in phase_counts
    }

    first_valid = valid[0][1] if valid else None
    last_valid = valid[-1][2] if valid else None
    return {
        "run": run.name,
        "pm_rows": len(pm_rows),
        "valid_samples": len(valid),
        "anomalous_samples": anomalies,
        "sample_0_excluded": bool(anomalies and anomalies[0]["sample_index"] == 0),
        "sample_count_by_phase": phase_counts,
        "midpoint_inside_kernel": kernel_hits,
        "interval_overlaps_kernel": kernel_overlaps,
        "midpoint_inside_kernel_fraction": (
            kernel_hits / len(valid) if valid else None
        ),
        "cadence_ns": summarize([float(v) for v in cadence]),
        "pm_span": {
            "first_valid_start_ns": first_valid,
            "last_valid_end_ns": last_valid,
        },
        "first_pm_sample_minus_first_kernel_ns": (
            first_valid - first_kernel
            if first_valid is not None and first_kernel is not None
            else None
        ),
        "first_kernel_start_ns": first_kernel,
        "host_phase_span": {"start_ns": first_phase, "end_ns": last_phase},
        "per_phase": per_phase,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--interval-ns", type=int, default=100000)
    args = parser.parse_args()

    runs = sorted((args.root / "both").glob("run_*/"))
    if not runs:
        print(f"FAIL: no dual runs under {args.root / 'both'}")
        return 1

    out_rows: list[dict] = []
    run_summaries = [
        analyze_run(run, args.interval_ns, out_rows) for run in runs
    ]

    fields = [
        "run",
        "sample_index",
        "start_ns",
        "end_ns",
        "duration_ns",
        "phase",
        "midpoint_inside_kernel",
        "kernel_overlap_ns",
        "kernel_count",
        *PM_METRICS,
    ]
    buffer_lines = [",".join(fields)]
    for row in out_rows:
        buffer_lines.append(",".join(str(row[field]) for field in fields))
    atomic_write(args.out / "aligned_trace.csv", "\n".join(buffer_lines) + "\n")

    aggregate_phase: dict[str, dict[str, list[float]]] = {}
    for row in out_rows:
        bucket = aggregate_phase.setdefault(
            row["phase"], {metric: [] for metric in PM_METRICS}
        )
        for metric in PM_METRICS:
            try:
                bucket[metric].append(float(row[metric]))
            except (TypeError, ValueError):
                pass

    valid_total = sum(r["valid_samples"] for r in run_summaries)
    hits_total = sum(r["midpoint_inside_kernel"] for r in run_summaries)
    zero_metrics = {}
    for metric in PM_METRICS:
        values = [
            value
            for phase in aggregate_phase.values()
            for value in phase[metric]
        ]
        zero_metrics[metric] = sum(1 for value in values if value == 0)

    summary = {
        "schema": "bubblescope.pm_alignment_summary.v1",
        "source": str(args.root / "both"),
        "pm_interval_ns": args.interval_ns,
        "attribution_scope": "device_level",
        "runs": len(run_summaries),
        "valid_samples": valid_total,
        "midpoint_inside_kernel": hits_total,
        "midpoint_inside_kernel_fraction": (
            hits_total / valid_total if valid_total else None
        ),
        "anomalous_sample_count": sum(
            len(r["anomalous_samples"]) for r in run_summaries
        ),
        "zero_metric_counts": zero_metrics,
        "aggregate_metrics_by_phase": {
            phase: {
                metric: summarize(values)
                for metric, values in metrics.items()
                if values
            }
            for phase, metrics in aggregate_phase.items()
        },
        "per_run": run_summaries,
        "notes": [
            "PM Sampling is device-level; sample placement on the host phase "
            "timeline is contextual, not per-kernel attribution.",
            "Sample 0 is retained in the raw CSV but excluded from statistics: "
            "its start_ns is far before the epoch-consistent timeline, giving "
            "a multi-day duration. See anomalous_samples per run.",
            "midpoint_inside_kernel means the device-level sample midpoint fell "
            "inside at least one kernel interval; a sample may cover a kernel "
            "and adjacent gap time.",
            "phase=pre/post means the sample midpoint was outside the recorded "
            "host phase brackets.",
        ],
    }
    atomic_write(
        args.out / "pm_alignment_summary.json",
        json.dumps(summary, indent=2) + "\n",
    )

    print(
        f"runs={summary['runs']} valid_samples={valid_total} "
        f"inside_kernel={summary['midpoint_inside_kernel_fraction']:.3f}"
    )
    for phase, metrics in summary["aggregate_metrics_by_phase"].items():
        active = metrics.get("sm__cycles_active.avg", {})
        print(
            f"  {phase:6s} n={active.get('n', 0):5d} "
            f"sm_cycles_active_mean={active.get('mean', 0):.1f}"
        )
    print(f"wrote {args.out / 'aligned_trace.csv'}")
    print(f"wrote {args.out / 'pm_alignment_summary.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
