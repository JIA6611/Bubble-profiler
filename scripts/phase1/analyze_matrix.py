#!/usr/bin/env python3
"""Validate and analyze the P1-M0.5 overhead matrix.

Reads a run_matrix.sh output root, applies the execution-protocol validity
gates, derives aligned_trace.csv for Activity+PM runs, and reports median,
p95, standard deviation, and overhead ratios against the `none` mode.

PM values are device-level. Alignment lists intersecting kernels but never
attributes a sample to one kernel.
"""

import argparse
import csv
import hashlib
import json
import math
import subprocess
from collections import Counter, defaultdict
from pathlib import Path

ALIGNED_HEADER = [
    "run_id", "phase_id", "sample_id", "window_start", "window_end",
    "active_kernel_names", "active_stream_ids", "metric_vector",
    "attribution_scope", "alignment_status", "boundary_status",
]
MODES = ["none", "activity", "pm", "both"]
WORKLOADS = ["compute", "memory", "tiny"]
PM_MODES = {"pm", "both"}
ACTIVITY_MODES = {"activity", "both"}
TIMING_KEYS = [
    "pm_start", "pm_stop", "pm_decode", "pm_csv_write", "pm_teardown",
    "activity_flush", "activity_csv_write", "warmup", "total_wall",
]
MIN_RUNS_PER_CELL = 10


def percentile(values, pct):
    values = sorted(values)
    if not values:
        return 0.0
    if len(values) == 1:
        return values[0]
    rank = (len(values) - 1) * pct / 100.0
    low = math.floor(rank)
    high = math.ceil(rank)
    if low == high:
        return values[low]
    return values[low] + (values[high] - values[low]) * (rank - low)


def stdev(values):
    if len(values) < 2:
        return 0.0
    mean = sum(values) / len(values)
    return math.sqrt(sum((v - mean) ** 2 for v in values) / (len(values) - 1))


def median(values):
    return percentile(values, 50)


def read_csv(path):
    with Path(path).open(newline="") as handle:
        return list(csv.DictReader(handle))


def load_phases(run_dir):
    phases = read_csv(run_dir / "workload_phases.csv")
    measurement = next(p for p in phases if p["phase_type"] == "measurement")
    collection = next(p for p in phases if p["phase_type"] == "collection")
    return phases, measurement, collection


def kernel_rows(run_dir, measurement_phase_id):
    rows = read_csv(run_dir / "activity_trace.csv")
    return [r for r in rows
            if r["record_type"] == "kernel"
            and r["phase_id"] == measurement_phase_id]


def pm_samples(run_dir):
    rows = read_csv(run_dir / "pm_sampling_trace.csv")
    grouped = defaultdict(list)
    for row in rows:
        grouped[int(row["sample_id"])].append(row)
    return [grouped[key] for key in sorted(grouped)]


def derive_aligned(run_dir, metadata, measurement, kernels):
    """Write aligned_trace.csv for one Activity+PM run.

    Returns (row_count, status_counts, wrote_file).
    """
    samples = pm_samples(run_dir)
    if not samples:
        return 0, Counter(), False
    interval_metrics = list(metadata["metric_list"])
    phase_id = measurement["phase_id"]
    intervals = [
        (int(k["start_ns"]), int(k["end_ns"]), k["name"], k["stream_id"])
        for k in kernels
    ]
    out_rows = []
    statuses = Counter()
    for group in samples:
        if group[0]["valid_status"] != "valid":
            continue
        window_start = int(group[0]["evaluation_window_start"])
        window_end = int(group[0]["evaluation_window_end"])
        hits = [item for item in intervals
                if item[0] < window_end and item[1] > window_start]
        inside = [item for item in hits
                  if window_start >= item[0] and window_end <= item[1]]
        if inside:
            alignment = "inside_kernel"
        elif hits:
            alignment = "boundary"
        else:
            alignment = "between_kernels"
        names = sorted({item[2] for item in hits})
        streams = sorted({item[3] for item in hits})
        values = {row["metric_name"]: float(row["metric_value"])
                  for row in group if row["metric_value"] not in ("", "nan")}
        metric_vector = {name: values[name] for name in interval_metrics
                         if name in values}
        statuses[alignment] += 1
        out_rows.append({
            "run_id": group[0]["run_id"],
            "phase_id": phase_id,
            "sample_id": group[0]["sample_id"],
            "window_start": group[0]["evaluation_window_start"],
            "window_end": group[0]["evaluation_window_end"],
            "active_kernel_names": ";".join(names),
            "active_stream_ids": ";".join(streams),
            "metric_vector": json.dumps(metric_vector, separators=(",", ":")),
            "attribution_scope": "device_level",
            "alignment_status": alignment,
            "boundary_status": group[0]["valid_status"],
        })
    with (run_dir / "aligned_trace.csv").open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=ALIGNED_HEADER)
        writer.writeheader()
        writer.writerows(out_rows)
    return len(out_rows), statuses, True


def analyze_run(run_dir, exit_code, config_path):
    metadata = json.loads((run_dir / "run_metadata.json").read_text())
    summary = json.loads((run_dir / "run_summary.json").read_text())
    _, measurement, collection = load_phases(run_dir)
    measurement_ns = int(measurement["end_timestamp_ns"]) - \
        int(measurement["start_timestamp_ns"])
    collection_ns = int(collection["end_timestamp_ns"]) - \
        int(collection["start_timestamp_ns"])
    timings = summary["timings_ns"]
    mode = metadata["profiling_mode"]
    reps = metadata["repetitions"]
    reasons = []

    if exit_code != 0:
        reasons.append(f"exit={exit_code}")
    if summary.get("status") != "OK":
        reasons.append(f"status={summary.get('status')}")
    activity = summary.get("activity", {})
    if activity.get("dropped_records", 0) != 0:
        reasons.append(f"dropped={activity.get('dropped_records')}")
    if measurement_ns < 5_000_000:
        reasons.append("short_phase")
    if not all((run_dir / name).is_file() and (run_dir / name).stat().st_size > 0
               for name in ["run_metadata.json", "workload_phases.csv",
                            "run_summary.json"]):
        reasons.append("missing_raw_file")

    kernels = []
    if mode in ACTIVITY_MODES:
        kernels = kernel_rows(run_dir, measurement["phase_id"])
        if len(kernels) != reps:
            reasons.append(f"kernel_count={len(kernels)}/{reps}")

    aligned_rows = 0
    aligned_status = Counter()
    if mode in PM_MODES:
        pm = summary.get("pm", {})
        if pm.get("status") != "ok":
            reasons.append(f"pm_status={pm.get('status')}")
        if pm.get("overflow") is not False:
            reasons.append("pm_overflow")
        if pm.get("config_passes") != 1:
            reasons.append(f"passes={pm.get('config_passes')}")
        if not pm.get("valid_samples"):
            reasons.append("no_valid_samples")
        if not (10_000_000 <= measurement_ns <= 21_000_000):
            reasons.append(f"pm_phase={measurement_ns / 1e6:.2f}ms")
        if mode == "both" and not reasons:
            aligned_rows, aligned_status, _ = derive_aligned(
                run_dir, metadata, measurement, kernels)
            if aligned_rows != pm.get("valid_samples"):
                reasons.append(
                    f"aligned={aligned_rows}/{pm.get('valid_samples')}")

    kernel_sum_ns = sum(int(k["duration_ns"]) for k in kernels)
    record = {
        "run_dir": str(run_dir),
        "workload": config_path.stem.split("_")[0],
        "mode": mode,
        "reps": reps,
        "valid": not reasons,
        "reasons": reasons,
        "measurement_ns": measurement_ns,
        "collection_ns": collection_ns,
        "total_wall_ns": timings["total_wall"],
        "serialization_ns": timings["total_wall"] - measurement_ns,
        "serialization_ratio": timings["total_wall"] / measurement_ns,
        "kernel_sum_ns": kernel_sum_ns,
        "kernel_count": len(kernels),
        "pm_samples": summary.get("pm", {}).get("samples", 0),
        "pm_valid_samples": summary.get("pm", {}).get("valid_samples", 0),
        "aligned_rows": aligned_rows,
        "aligned_status": dict(aligned_status),
        "timings_ns": {key: timings.get(key, 0) for key in TIMING_KEYS},
        "config": str(config_path),
        "config_sha256": hashlib.sha256(config_path.read_bytes()).hexdigest(),
    }
    return record


def stats(values):
    if not values:
        return {"n": 0, "median": 0.0, "p95": 0.0, "stdev": 0.0}
    return {"n": len(values), "median": median(values),
            "p95": percentile(values, 95), "stdev": stdev(values),
            "min": min(values), "max": max(values)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--report", default="reports/phase1/matrix_results.md")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    repo = Path(__file__).resolve().parents[2]

    log_path = root / "matrix_run_log.csv"
    if not log_path.exists():
        raise SystemExit(f"missing {log_path}")
    exit_codes = {}
    for row in read_csv(log_path):
        exit_codes[str(Path(row["run_dir"]).resolve())] = int(row["exit_code"])

    runs = []
    for wl in WORKLOADS:
        for mode in MODES:
            for run_dir in sorted((root / wl / mode).glob("run_*")):
                config = repo / "configs/phase1/matrix" / f"{wl}_{mode}.json"
                code = exit_codes.get(str(run_dir.resolve()), 1)
                runs.append(analyze_run(run_dir, code, config))

    cells = {}
    for wl in WORKLOADS:
        for mode in MODES:
            subset = [r for r in runs if r["workload"] == wl and r["mode"] == mode]
            valid = [r for r in subset if r["valid"]]
            metrics = {}
            for key in ["measurement_ns", "collection_ns", "total_wall_ns",
                        "serialization_ns", "serialization_ratio",
                        "kernel_sum_ns", "kernel_count"]:
                metrics[key] = stats([r[key] / 1e6 if key.endswith("_ns")
                                      else r[key] for r in valid])
            timings = {}
            for key in TIMING_KEYS:
                if key in ("warmup", "total_wall"):
                    continue
                timings[key] = stats(
                    [r["timings_ns"][key] / 1e6 for r in valid])
            cells[f"{wl}/{mode}"] = {
                "workload": wl, "mode": mode,
                "runs": len(subset), "valid_runs": len(valid),
                "invalid_reasons": [r["reasons"] for r in subset if not r["valid"]],
                "measurement": metrics["measurement_ns"],
                "collection": metrics["collection_ns"],
                "total_wall": metrics["total_wall_ns"],
                "serialization": metrics["serialization_ns"],
                "serialization_ratio": metrics["serialization_ratio"],
                "kernel_sum": metrics["kernel_sum_ns"],
                "kernel_count": metrics["kernel_count"],
                "collector_costs": timings,
                "aligned": {
                    "status": dict(sum((Counter(r["aligned_status"])
                                        for r in valid), Counter())),
                    "rows": sum(r["aligned_rows"] for r in valid),
                },
            }

    ratios = {}
    for wl in WORKLOADS:
        base = cells[f"{wl}/none"]
        for mode in MODES:
            cell = cells[f"{wl}/{mode}"]
            ratios[f"{wl}/{mode}"] = {
                "measurement": cell["measurement"]["median"]
                / base["measurement"]["median"],
                "total_wall": cell["total_wall"]["median"]
                / base["total_wall"]["median"],
                "collection": (cell["collection"]["median"]
                           / base["collection"]["median"]
                           if base["collection"]["median"] >= 0.01 else None),
                "serialization": cell["serialization"]["median"]
                / base["serialization"]["median"],
            }

    gpu = subprocess.run(
        ["nvidia-smi", "--query-gpu=name,driver_version,temperature.gpu,"
         "clocks.sm", "--format=csv,noheader"],
        capture_output=True, text=True, check=False).stdout.strip()
    commit = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"],
                            capture_output=True, text=True,
                            check=False).stdout.strip()
    dirty = bool(subprocess.run(
        ["git", "-C", str(repo), "status", "--porcelain"],
        capture_output=True, text=True, check=False).stdout.strip())
    all_cells_valid = all(cell["valid_runs"] >= MIN_RUNS_PER_CELL
                          for cell in cells.values())
    aligned_ok = all(
        cells[f"{wl}/both"]["aligned"]["rows"]
        == sum(r["pm_valid_samples"] for r in runs
               if r["workload"] == wl and r["mode"] == "both" and r["valid"])
        for wl in WORKLOADS)

    summary = {
        "schema": "bubblescope.matrix_summary.v1",
        "root": str(root),
        "commit": commit,
        "dirty": dirty,
        "gpu": gpu,
        "min_runs_per_cell": MIN_RUNS_PER_CELL,
        "cells": cells,
        "ratios_vs_none": ratios,
        "all_cells_have_min_valid_runs": all_cells_valid,
        "aligned_row_counts_match": aligned_ok,
        "runs": runs,
    }
    (root / "matrix_summary.json").write_text(json.dumps(summary, indent=2) + "\n")

    lines = [
        "# Phase 1 M0.5 - Instrumentation Overhead Matrix",
        "",
        f"- Evidence root: `{root.relative_to(repo) if root.is_relative_to(repo) else root}`",
        f"- Commit: `{commit}` (dirty={dirty})",
        f"- GPU: {gpu}",
        f"- Valid runs required per cell: {MIN_RUNS_PER_CELL}",
        f"- All cells meet the minimum: {all_cells_valid}",
        "",
        "## Measurement duration",
        "",
        "| Workload | Mode | Runs | Valid | Median (ms) | p95 (ms) | Stdev (ms) |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for key, cell in cells.items():
        m = cell["measurement"]
        lines.append(
            f"| {cell['workload']} | {cell['mode']} | {cell['runs']} | "
            f"{cell['valid_runs']} | {m['median']:.3f} | {m['p95']:.3f} | "
            f"{m['stdev']:.3f} |")

    lines += [
        "",
        "## Wall, teardown, and serialization",
        "",
        "`serialization_ratio` is total process wall divided by the benchmark "
        "phase; it includes all setup, sustained warm-up, teardown, and I/O "
        "outside the measured enqueue loop. It is not GPU idle time. The "
        "warm-up volume (5000 compute, 1000 memory, 50000 tiny launches) is "
        "deliberately large to stabilize GPU clocks and is identical across "
        "the four modes, so it dominates non-measured wall but does not enter "
        "the phase comparison. Collection is near zero for `none` by "
        "construction, so its ratio is reported as not applicable when the "
        "baseline median is below 0.01 ms.",
        "",
        "| Workload | Mode | Total wall med | p95 | Stdev | "
        "Collection med | p95 | Serialization med | p95 | Wall/phase |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for key, cell in cells.items():
        lines.append(
            f"| {cell['workload']} | {cell['mode']} | "
            f"{cell['total_wall']['median']:.1f} | "
            f"{cell['total_wall']['p95']:.1f} | "
            f"{cell['total_wall']['stdev']:.1f} | "
            f"{cell['collection']['median']:.2f} | "
            f"{cell['collection']['p95']:.2f} | "
            f"{cell['serialization']['median']:.1f} | "
            f"{cell['serialization']['p95']:.1f} | "
            f"{cell['serialization_ratio']['median']:.2f} |")

    lines += [
        "",
        "## Ratios against none",
        "",
        "| Workload | Mode | Phase | Total wall | Collection | Serialization |",
        "|---|---|---:|---:|---:|---:|",
    ]
    for key, ratio in ratios.items():
        wl, mode = key.split("/")
        collection_ratio = ("n/a" if ratio["collection"] is None
                            else f"{ratio['collection']:.2f}")
        lines.append(
            f"| {wl} | {mode} | {ratio['measurement']:.2f} | "
            f"{ratio['total_wall']:.2f} | {collection_ratio} | "
            f"{ratio['serialization']:.2f} |")

    lines += [
        "",
        "## Collector costs (median ms, outside the measurement phase)",
        "",
        "| Workload | Mode | PM start | PM stop | PM decode | PM CSV | "
        "PM teardown | Activity flush | Activity CSV |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for key, cell in cells.items():
        costs = cell["collector_costs"]
        lines.append(
            f"| {cell['workload']} | {cell['mode']} | "
            f"{costs['pm_start']['median']:.2f} | "
            f"{costs['pm_stop']['median']:.2f} | "
            f"{costs['pm_decode']['median']:.2f} | "
            f"{costs['pm_csv_write']['median']:.2f} | "
            f"{costs['pm_teardown']['median']:.2f} | "
            f"{costs['activity_flush']['median']:.2f} | "
            f"{costs['activity_csv_write']['median']:.2f} |")

    lines += [
        "",
        "## Activity kernel duration",
        "",
        "Kernel sum is the sum of CUPTI Activity kernel durations in the "
        "measurement phase. `none` and `pm` have no Activity kernel records.",
        "",
        "| Workload | Mode | Kernels/run | Kernel sum med (ms) | Phase med (ms) |",
        "|---|---|---:|---:|---:|",
    ]
    for key, cell in cells.items():
        if cell["mode"] not in ACTIVITY_MODES:
            continue
        lines.append(
            f"| {cell['workload']} | {cell['mode']} | "
            f"{cell['kernel_count']['median']:.0f} | "
            f"{cell['kernel_sum']['median']:.3f} | "
            f"{cell['measurement']['median']:.3f} |")

    metric_names = [
        "sm__cycles_active.avg",
        "sm__cycles_elapsed.avg",
        "gpu__time_duration.sum",
        "lts__t_sectors.sum",
        "lts__average_t_sector_hit_rate_realtime.pct",
        "l1tex__t_sector_hit_rate.pct",
        "gpc__cgas_active_realtime.avg",
    ]
    metric_values = defaultdict(list)
    for r in runs:
        if r["mode"] not in PM_MODES or not r["valid"]:
            continue
        run_dir = Path(r["run_dir"])
        for group in pm_samples(run_dir):
            if group[0]["valid_status"] != "valid":
                continue
            for row in group:
                if row["metric_name"] in metric_names:
                    metric_values[(r["workload"], r["mode"],
                                   row["metric_name"])].append(
                        float(row["metric_value"]))
    lines += [
        "",
        "## PM metric medians (valid samples, device-level)",
        "",
        "These are device-level values over valid samples; they are not "
        "per-kernel measurements and are not used to rank operators. The two "
        "excluded metrics are shown raw: `gpc__cgas_active_realtime.avg` is "
        "zero, while `l1tex__t_sector_hit_rate.pct` is zero for compute/tiny "
        "but nonzero for the memory workload. It remains excluded from "
        "interpretation by the M0.1 metric policy.",
        "",
        "| Workload | Mode | sm active | sm elapsed | gpu duration | "
        "lts sectors | lts hit % | l1tex hit % | gpc cgas |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for wl in WORKLOADS:
        for mode in ["pm", "both"]:
            values = [median(metric_values[(wl, mode, name)])
                      for name in metric_names]
            lines.append(
                f"| {wl} | {mode} | " + " | ".join(
                    f"{value:.6g}" for value in values) + " |")

    lines += [
        "",
        "## Alignment",
        "",
        "`aligned_trace.csv` is derived for `both` runs only. A PM sample is "
        "device-level; alignment lists kernels whose Activity interval "
        "intersects the sample window and never attributes the sample to one "
        "kernel. `pm`-only runs have no Activity records, so no aligned trace "
        "is fabricated.",
        "",
        "| Workload | Valid samples | Aligned rows | inside_kernel | boundary | between_kernels |",
        "|---|---:|---:|---:|---:|---:|",
    ]
    for wl in WORKLOADS:
        cell = cells[f"{wl}/both"]
        aligned = cell["aligned"]["status"]
        lines.append(
            f"| {wl} | {cell['aligned']['rows']} | {cell['aligned']['rows']} | "
            f"{aligned.get('inside_kernel', 0)} | {aligned.get('boundary', 0)} | "
            f"{aligned.get('between_kernels', 0)} |")

    failed = [f"{k}: {cell['valid_runs']} valid"
              for k, cell in cells.items()
              if cell["valid_runs"] < MIN_RUNS_PER_CELL]
    invalid_lines = []
    for key, cell in cells.items():
        for reason in cell["invalid_reasons"]:
            invalid_lines.append(f"  - {key}: {reason}")
    lines += [
        "",
        "## Validity",
        "",
        f"- All cells >= {MIN_RUNS_PER_CELL} valid runs: {all_cells_valid}",
        f"- Aligned row counts match valid PM samples: {aligned_ok}",
        "- Cells below the minimum:",
    ]
    lines += [f"  - {item}" for item in failed] if failed else ["  - none"]
    lines.append("- Excluded runs:")
    lines += invalid_lines if invalid_lines else ["  - none"]
    lines += [
        "",
        "## Environment caveat",
        "",
        "The GB10 is shared. A co-tenant vLLM process (`liz`, PID 3181766) was "
        "resident during the session and was observed at 0% SM utilization "
        "before and after this matrix. An earlier matrix attempt was discarded "
        "because its first iterations ran roughly 2x slower while the tenant "
        "was busy. Per-run tenant utilization was not sampled, so residual "
        "interference cannot be excluded; medians and p95 above are reported "
        "rather than a single best run.",
    ]
    Path(args.report).write_text("\n".join(lines) + "\n")

    print(f"cells: {len(cells)}, runs: {len(runs)}")
    for key, cell in cells.items():
        print(f"{key}: {cell['valid_runs']}/{cell['runs']} valid, "
              f"phase_med={cell['measurement']['median']:.2f}ms")
    print(f"all_cells_valid={all_cells_valid} aligned_ok={aligned_ok}")
    return 0 if all_cells_valid and aligned_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
