#!/usr/bin/env python3
"""Build P1-M1 per-operator profiles from validated raw runs.

Inputs are the evidence root, its matrix_validation_summary.json, per-run
validation.json, raw run_summary.json, PM CSV, Activity CSV, and aligned trace.
No raw file is modified.

All PM-derived features are device-level, window-level signals aggregated to
run-level medians. A PM sample is never attributed to one kernel. Kernels
shorter than the 100 us sampling window set low_kernel_resolution instead of
producing a fabricated kernel profile.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import random
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path

CORE_METRICS = [
    "sm__cycles_active.avg",
    "sm__cycles_elapsed.avg",
    "gpu__time_duration.sum",
    "lts__t_sectors.sum",
    "lts__average_t_sector_hit_rate_realtime.pct",
    "l1tex__t_sectors.sum",
    "l1tex__t_sectors_lookup_miss.sum",
]


def read_json(path: Path) -> dict:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def read_csv(path: Path) -> list[dict]:
    with path.open("r", encoding="utf-8", errors="replace", newline="") as handle:
        return list(csv.DictReader(handle))


def to_float(value):
    try:
        result = float(str(value).strip())
        return result if math.isfinite(result) else None
    except (TypeError, ValueError):
        return None


def to_int(value):
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return None


def quantile(values: list[float], q: float) -> float:
    if not values:
        return float("nan")
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    position = (len(ordered) - 1) * q
    lower = int(math.floor(position))
    upper = min(lower + 1, len(ordered) - 1)
    fraction = position - lower
    return ordered[lower] * (1 - fraction) + ordered[upper] * fraction


def bootstrap_median_ci(values: list[float], resamples: int = 10000,
                        seed: int = 20261207) -> list[float] | None:
    if len(values) < 2:
        return None
    generator = random.Random(seed)
    medians = []
    for _ in range(resamples):
        sample = [values[generator.randrange(len(values))]
                  for _ in range(len(values))]
        medians.append(statistics.median(sample))
    medians.sort()
    return [quantile(medians, 0.025), quantile(medians, 0.975)]


def describe(values: list[float]) -> dict:
    clean = [value for value in values if value is not None
             and math.isfinite(value)]
    if not clean:
        return {"n": 0}
    mean = statistics.mean(clean)
    sd = statistics.stdev(clean) if len(clean) > 1 else 0.0
    return {
        "n": len(clean),
        "median": statistics.median(clean),
        "q1": quantile(clean, 0.25),
        "q3": quantile(clean, 0.75),
        "iqr": quantile(clean, 0.75) - quantile(clean, 0.25),
        "p95": quantile(clean, 0.95),
        "mean": mean,
        "sd": sd,
        "cv": sd / mean if mean else None,
        "median_bootstrap_95ci": bootstrap_median_ci(clean),
    }


def pm_window_features(run_dir: Path) -> dict:
    rows = read_csv(run_dir / "pm_sampling_trace.csv")
    samples = {}
    for row in rows:
        sample_id = to_int(row.get("sample_id"))
        if sample_id is None:
            continue
        entry = samples.setdefault(sample_id, {
            "status": row.get("valid_status"),
            "start": to_int(row.get("evaluation_window_start")),
            "end": to_int(row.get("evaluation_window_end")),
            "metrics": {},
        })
        entry["metrics"][row.get("metric_name")] = to_float(row.get("metric_value"))
    features = defaultdict(list)
    valid = 0
    for sample in samples.values():
        if sample["status"] != "valid":
            continue
        valid += 1
        metrics = sample["metrics"]
        if any(metric not in metrics or metrics[metric] is None
               for metric in CORE_METRICS):
            continue
        active = metrics["sm__cycles_active.avg"]
        elapsed = metrics["sm__cycles_elapsed.avg"]
        window_ns = sample["end"] - sample["start"] if sample["start"] is not None \
            and sample["end"] is not None else None
        if elapsed and window_ns and window_ns > 0:
            features["effective_clock_ghz"].append(elapsed / window_ns)
        if elapsed and active is not None:
            features["active_fraction"].append(active / elapsed)
        if elapsed:
            kcycles = elapsed / 1000.0
            if kcycles > 0:
                features["lts_sectors_per_kcycle"].append(
                    metrics["lts__t_sectors.sum"] / kcycles)
                features["l1tex_sectors_per_kcycle"].append(
                    metrics["l1tex__t_sectors.sum"] / kcycles)
                features["l1tex_miss_per_kcycle"].append(
                    metrics["l1tex__t_sectors_lookup_miss.sum"] / kcycles)
        features["gpu_time_duration_sum"].append(metrics["gpu__time_duration.sum"])
        features["lts_hit_rate_pct"].append(
            metrics["lts__average_t_sector_hit_rate_realtime.pct"])
        features["window_ns"].append(window_ns)
    run = {name: describe(values) for name, values in features.items()}
    run["valid_windows"] = valid
    clocks = features.get("effective_clock_ghz", [])
    if clocks:
        median = statistics.median(clocks)
        iqr = quantile(clocks, 0.75) - quantile(clocks, 0.25)
        run["clock_iqr_over_median"] = iqr / median if median else None
        run["clock_instability"] = bool(median and iqr / median > 0.10)
    return run


def activity_features(run_dir: Path, validation: dict) -> dict:
    activity = validation.get("activity", {})
    if not activity.get("enabled"):
        return {"enabled": False}
    phase_id = activity.get("measurement_phase_id")
    rows = [row for row in read_csv(run_dir / "activity_trace.csv")
            if row.get("phase_id") == phase_id
            and row.get("record_type") == "kernel"]
    durations = []
    for row in rows:
        start = to_int(row.get("start_ns"))
        end = to_int(row.get("end_ns"))
        if start is not None and end is not None and end >= start:
            durations.append(end - start)
    measurement_ns = validation.get("timing", {}).get("duration_ns", 0)
    return {
        "enabled": True,
        "kernel_records": len(rows),
        "kernel_busy_ns": sum(durations),
        "kernel_busy_fraction": (sum(durations) / measurement_ns
                                 if measurement_ns else None),
        "kernel_duration_us": describe([value / 1000.0 for value in durations]),
        "composition": activity.get("composition"),
        "kernels_per_rep": activity.get("kernels_per_rep"),
        "kernel_counts": activity.get("kernel_counts", {}),
        "streams": activity.get("streams", []),
    }


def load_runs(root: Path) -> list[dict]:
    rows = read_csv(root / "matrix_run_log.csv")
    runs = []
    for row in rows:
        directory = row.get("run_dir") or row.get("path")
        if not directory:
            continue
        runs.append({
            "cell": row["cell"],
            "mode": row["mode"],
            "run_id": row["run_id"],
            "path": directory,
        })
    return runs


def build_cell_profile(cell: str, runs: list[dict], root: Path) -> dict:
    modes = {}
    for mode in ("none", "activity", "pm", "both"):
        selected = [run for run in runs if run["mode"] == mode]
        run_features = []
        rejected = 0
        for run in selected:
            run_dir = root / run["path"]
            validation_path = run_dir / "validation.json"
            if not validation_path.exists():
                rejected += 1
                continue
            validation = read_json(validation_path)
            if validation.get("status") != "valid":
                rejected += 1
                continue
            summary = read_json(run_dir / "run_summary.json")
            feature = {
                "run_id": run["run_id"],
                "measurement_ns": validation.get("timing", {}).get("duration_ns"),
                "block_ns": validation.get("timing", {}).get("block_ns"),
                "repetitions": validation.get("timing", {}).get("repetitions"),
                "total_wall_ns": summary.get("timings_ns", {}).get("total_wall"),
                "activity": activity_features(run_dir, validation),
            }
            if mode in ("pm", "both"):
                feature["pm"] = pm_window_features(run_dir)
            run_features.append(feature)
        if not run_features:
            modes[mode] = {"n_runs": len(selected), "n_valid": 0,
                           "n_rejected": rejected}
            continue
        feature_names = ["block_ns", "measurement_ns", "total_wall_ns"]
        if mode in ("pm", "both"):
            feature_names.append("pm.valid_windows")
        summary = {
            "n_runs": len(selected),
            "n_valid": len(run_features),
            "n_rejected": rejected,
            "block_ns": describe([f["block_ns"] for f in run_features]),
            "measurement_ns": describe([f["measurement_ns"] for f in run_features]),
            "total_wall_ns": describe([f["total_wall_ns"] for f in run_features]),
        }
        if mode in ("activity", "both"):
            summary["kernel_busy_fraction"] = describe(
                [f["activity"].get("kernel_busy_fraction") for f in run_features])
            all_counts = Counter()
            for feature in run_features:
                all_counts.update(
                    feature["activity"].get("kernel_counts", {}))
            summary["kernel_counts_across_runs"] = dict(all_counts)
        if mode in ("pm", "both"):
            summary["valid_windows"] = describe(
                [f["pm"].get("valid_windows") for f in run_features])
            for name in ("active_fraction", "effective_clock_ghz",
                         "lts_sectors_per_kcycle", "l1tex_sectors_per_kcycle",
                         "l1tex_miss_per_kcycle", "lts_hit_rate_pct"):
                summary[name] = describe(
                    [f["pm"].get(name, {}).get("median")
                     for f in run_features])
            summary["clock_instability_runs"] = sum(
                1 for f in run_features
                if f["pm"].get("clock_instability"))
            inside = []
            for run in selected:
                run_dir = root / run["path"]
                aligned = run_dir / "aligned_trace.csv"
                if aligned.exists():
                    rows = read_csv(aligned)
                    if rows:
                        inside.append(
                            sum(1 for row in rows
                                if row.get("alignment") == "inside_kernel")
                            / len(rows))
            if inside:
                summary["inside_kernel_fraction"] = describe(inside)
                summary["low_kernel_resolution"] = (
                    statistics.median(inside) < 0.05)
        modes[mode] = summary

    none_median = modes.get("none", {}).get("measurement_ns", {}).get("median")
    none_wall = modes.get("none", {}).get("total_wall_ns", {}).get("median")
    overhead = {}
    for mode in ("activity", "pm", "both"):
        mode_median = modes.get(mode, {}).get("measurement_ns", {}).get("median")
        mode_wall = modes.get(mode, {}).get("total_wall_ns", {}).get("median")
        overhead[mode] = {
            "phase_ratio": (mode_median / none_median
                            if mode_median and none_median else None),
            "wall_ratio": (mode_wall / none_wall
                           if mode_wall and none_wall else None),
        }
    return {
        "schema": "bubblescope.operator_profile.v1",
        "cell": cell,
        "modes": modes,
        "overhead": overhead,
        "attribution_scope": "device_level",
        "pm_semantics": (
            "PM samples are device-level 100 us windows aggregated per run; "
            "no sample is attributed to one kernel."
        ),
        "limitations": [
            "No dram__* PM metrics exist on GB10.",
            "L1TEX/LTS values are cache-traffic signals, not DRAM bytes.",
            "Kernel composition is a multiset per run, not a per-window split.",
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stage", choices=("pilot", "formal"), required=True)
    parser.add_argument("--root", required=True)
    parser.add_argument("--out-dir", default=None)
    args = parser.parse_args()
    root = Path(args.root).resolve()
    validation_summary = read_json(root / "matrix_validation_summary.json")
    runs = load_runs(root)
    by_cell = defaultdict(list)
    for run in runs:
        by_cell[run["cell"]].append(run)
    out_dir = Path(args.out_dir or root / "profiles")
    out_dir.mkdir(parents=True, exist_ok=True)
    index = []
    for cell, cell_runs in sorted(by_cell.items()):
        profile = build_cell_profile(cell, cell_runs, root)
        profile["validation_summary"] = {
            "runs_observed": validation_summary.get("runs_observed"),
            "runs_valid": validation_summary.get("runs_valid"),
            "runs_rejected": validation_summary.get("runs_rejected"),
        }
        path = out_dir / f"{cell}.json"
        with path.open("w", encoding="utf-8") as handle:
            json.dump(profile, handle, indent=2)
            handle.write("\n")
        index.append({"cell": cell, "profile": str(path)})
    with (out_dir / "index.json").open("w", encoding="utf-8") as handle:
        json.dump({
            "schema": "bubblescope.operator_profile_index.v1",
            "stage": args.stage,
            "evidence_root": str(root),
            "profiles": index,
        }, handle, indent=2)
        handle.write("\n")
    print(f"wrote {len(index)} profiles to {out_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
