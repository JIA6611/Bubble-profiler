#!/usr/bin/env python3
"""Validate a P1-M1 operator pilot/formal matrix and derive aligned traces.

This script reads raw run directories, never modifies raw files, and writes
per-run validation.json plus aligned_trace.csv (both mode only), a matrix
summary, and a rejected-run index. A run is rejected when a frozen gate fails;
it stays in place and is linked from rejected/ by run_id.

The validator emits facts only. It makes no performance-bubble claim.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import math
import os
import re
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
SOFTMAX_KERNEL = "bubblescope_attention_softmax_kernel"
SILU_KERNEL = "bubblescope_silu_kernel"
RUN_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")


def read_json(path: Path) -> dict:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def read_csv(path: Path) -> list[dict]:
    with path.open("r", encoding="utf-8", errors="replace", newline="") as handle:
        return list(csv.DictReader(handle))


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def metric_list_digest(names: list[str]) -> str:
    return hashlib.sha256("".join(name + "\n" for name in names).encode()).hexdigest()


def to_int(value, default=None):
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return default


def to_float(value, default=None):
    try:
        return float(str(value).strip())
    except (TypeError, ValueError):
        return default


def phase_rows(run_dir: Path) -> list[dict]:
    return read_csv(run_dir / "workload_phases.csv")


def measurement_phase(rows: list[dict]) -> dict | None:
    for row in rows:
        if row.get("phase_type") == "measurement":
            return row
    return None


def add_gate(gates: list, name: str, passed: bool, detail: str = "") -> bool:
    gates.append({"gate": name, "passed": bool(passed), "detail": detail})
    return bool(passed)


def expected_scale_hex(head_dim: int) -> str:
    import struct

    value = struct.unpack("f", struct.pack("f", 1.0 / math.sqrt(head_dim)))[0]
    return "0x%08x" % struct.unpack("I", struct.pack("f", value))[0]


def validate_identity(run: dict, config_manifest: dict, run_dir: Path,
                      gates: list) -> dict:
    metadata = read_json(run_dir / "run_metadata.json")
    summary = read_json(run_dir / "run_summary.json")
    cell = run["cell"]
    mode = run["mode"]
    key = (cell, mode)
    expected_sha = config_manifest.get(key, {}).get("sha256")
    actual_sha = metadata.get("config", {}).get("sha256", "")
    add_gate(gates, "V3.config_sha",
             expected_sha is not None and actual_sha == expected_sha,
             f"expected={expected_sha} actual={actual_sha}")
    add_gate(gates, "V3.run_id",
             metadata.get("run_id") == run["run_id"]
             and bool(RUN_ID_RE.match(run["run_id"])),
             f"metadata={metadata.get('run_id')} log={run['run_id']}")
    schema = metadata.get("schema", "")
    is_operator = cell.split("_")[0] in {"gemm", "attn", "mlp"}
    add_gate(gates, "V3.schema",
             schema == ("bubblescope.run_metadata.v2" if is_operator
                        else "bubblescope.run_metadata.v1"),
             schema)
    add_gate(gates, "V1.status",
             summary.get("status") == "OK" and run["exit_code"] == 0,
             f"status={summary.get('status')} exit={run['exit_code']}")
    operator = metadata.get("operator")
    identity = {"operator": operator}
    if is_operator:
        operator_file = run_dir / "operator_metadata.json"
        file_identity = read_json(operator_file)["operator"] if operator_file.exists() else None
        add_gate(gates, "V3.operator_metadata", file_identity == operator,
                 "operator_metadata.json matches run_metadata.operator")
        if isinstance(operator, dict):
            if operator.get("class") == "attention":
                head_dim = int(operator.get("shape", {}).get("head_dim", 0))
                ident = operator.get("identity", {})
                expected_hex = expected_scale_hex(head_dim) if head_dim else ""
                add_gate(gates, "V23.attention_scale",
                         ident.get("scale_stage") == "qk_gemm_alpha"
                         and ident.get("score_scale_hex") == expected_hex
                         and ident.get("formula") == "softmax(Q*K^T/sqrt(D))*V",
                         f"head_dim={head_dim} expected_hex={expected_hex} "
                         f"actual={ident.get('score_scale_hex')}")
            if operator.get("class") == "gemm":
                expected_algo = config_manifest.get(key, {}).get(
                    "pinned_algo", "")
                actual_algo = operator.get("algorithm", {}).get("algo_id")
                if expected_algo:
                    add_gate(gates, "V19.gemm_algo",
                             actual_algo == expected_algo,
                             f"expected={expected_algo} actual={actual_algo}")
                else:
                    add_gate(gates, "V19.gemm_algo", True,
                             f"pilot unpinned selected={actual_algo}")
    else:
        add_gate(gates, "V3.operator_metadata", operator is None, "synthetic v1")
    return {
        "metadata": metadata,
        "summary": summary,
        "operator": operator,
        "identity": identity,
    }


def validate_timing(run: dict, meta: dict, stage: str, gates: list) -> dict:
    summary = meta["summary"]
    reps = int(summary.get("workload", {}).get("repetitions", 0))
    duration = int(summary.get("measurement_phase", {}).get("duration_ns", 0))
    block_ns = duration / reps if reps > 0 else 0.0
    in_band = 10_000_000 <= duration <= 21_000_000
    passed = in_band or stage == "pilot"
    add_gate(gates, "V4.duration", passed,
             f"duration_ns={duration} reps={reps} block_ns={block_ns:.0f} "
             f"stage={stage}")
    add_gate(gates, "V5.repetitions", reps > 0, f"reps={reps}")
    return {"repetitions": reps, "duration_ns": duration,
            "block_ns": block_ns, "in_band": in_band}


def validate_activity(run: dict, meta: dict, run_dir: Path, gates: list) -> dict:
    mode = run["mode"]
    if mode not in ("activity", "both"):
        return {"enabled": False}
    phases = phase_rows(run_dir)
    measurement = measurement_phase(phases)
    if measurement is None:
        add_gate(gates, "V2.measurement_phase", False, "missing")
        return {"enabled": True, "error": "missing measurement phase"}
    phase_id = measurement["phase_id"]
    rows = read_csv(run_dir / "activity_trace.csv")
    kernels = [row for row in rows
               if row.get("phase_id") == phase_id
               and row.get("record_type") == "kernel"]
    memops = [row for row in rows
              if row.get("phase_id") == phase_id
              and row.get("record_type") in ("memcpy", "memset")]
    summary = meta["summary"]
    activity = summary.get("activity", {})
    add_gate(gates, "V6.dropped", activity.get("dropped_records", 1) == 0,
             f"dropped={activity.get('dropped_records')}")
    add_gate(gates, "V6.decode", activity.get("decode_errors", 1) == 0,
             f"decode_errors={activity.get('decode_errors')}")
    add_gate(gates, "V8.no_memops", not memops,
             f"memops={len(memops)}")
    streams = sorted({row.get("stream_id") for row in kernels})
    metadata_streams = meta["metadata"].get("streams", [])
    mapped_id = (metadata_streams[0].get("cupti_stream_id")
                 if metadata_streams else None)
    add_gate(gates, "V7.stream",
             len(streams) == 1 and len(metadata_streams) == 1
             and to_int(streams[0]) == mapped_id,
             f"activity={streams} mapped={mapped_id}")
    reps = int(summary.get("workload", {}).get("repetitions", 0))
    names = Counter(row.get("name", "") for row in kernels)
    total = len(kernels)
    divisible = reps > 0 and total > 0 and total % reps == 0
    composition = "unknown"
    if run["cell"].startswith("gemm_"):
        composition = "gemm"
        add_gate(gates, "V8.composition",
                 divisible and 1 <= total // reps <= 4,
                 f"kernels={total} reps={reps}")
    elif run["cell"].startswith("attn_"):
        composition = "attention"
        softmax_count = names.get(SOFTMAX_KERNEL, 0)
        add_gate(gates, "V10.softmax", softmax_count == reps,
                 f"softmax={softmax_count} reps={reps}")
        add_gate(gates, "V8.composition",
                 softmax_count == reps and total >= 3 * reps,
                 f"kernels={total} softmax={softmax_count} reps={reps}")
    elif run["cell"].startswith("mlp_"):
        composition = "mlp"
        silu_count = names.get(SILU_KERNEL, 0)
        add_gate(gates, "V9.activation", silu_count == reps,
                 f"silu={silu_count} reps={reps}")
        add_gate(gates, "V8.composition",
                 silu_count == reps and total >= 3 * reps,
                 f"kernels={total} silu={silu_count} reps={reps}")
    elif run["cell"].startswith("memory_"):
        composition = "memory"
        add_gate(gates, "V8.composition", total == reps,
                 f"kernels={total} reps={reps}")
    elif run["cell"].startswith("tiny_"):
        composition = "tiny"
        add_gate(gates, "V8.composition", total == reps,
                 f"kernels={total} reps={reps}")
    return {
        "enabled": True,
        "measurement_phase_id": phase_id,
        "kernel_records": total,
        "memops": len(memops),
        "kernels_per_rep": total / reps if reps else None,
        "divisible": divisible,
        "composition": composition,
        "kernel_counts": dict(names),
        "streams": streams,
        "mapped_stream_id": mapped_id,
        "softmax_count": names.get(SOFTMAX_KERNEL, 0),
        "silu_count": names.get(SILU_KERNEL, 0),
    }


def parse_pm_samples(run_dir: Path) -> dict:
    rows = read_csv(run_dir / "pm_sampling_trace.csv")
    samples = {}
    for row in rows:
        sample_id = to_int(row.get("sample_id"))
        if sample_id is None:
            continue
        entry = samples.setdefault(sample_id, {
            "sample_id": sample_id,
            "start": to_int(row.get("evaluation_window_start")),
            "end": to_int(row.get("evaluation_window_end")),
            "status": row.get("valid_status"),
            "metrics": {},
        })
        name = row.get("metric_name")
        value = to_float(row.get("metric_value"))
        entry["metrics"][name] = value
    return samples


def validate_pm(run: dict, meta: dict, run_dir: Path, gates: list) -> dict:
    mode = run["mode"]
    if mode not in ("pm", "both"):
        return {"enabled": False}
    summary = meta["summary"]
    pm = summary.get("pm", {})
    trace_path = run_dir / "pm_sampling_trace.csv"
    if not trace_path.exists():
        add_gate(gates, "V11.pm_status", False,
                 f"status={pm.get('status')} missing pm_sampling_trace.csv")
        return {"enabled": True, "status": pm.get("status"),
                "config_passes": pm.get("config_passes"),
                "overflow": pm.get("overflow"), "valid_samples": 0,
                "populated_samples": 0, "valid_ratio": 0.0,
                "missing_core_values": 0, "nonfinite_core_values": 0,
                "zero_elapsed_fraction": 1.0, "samples": {}}
    add_gate(gates, "V11.pm_status",
             pm.get("status") == "ok" and pm.get("config_passes") == 1
             and pm.get("overflow") is False,
             f"status={pm.get('status')} passes={pm.get('config_passes')} "
             f"overflow={pm.get('overflow')}")
    samples = parse_pm_samples(run_dir)
    valid = [sample for sample in samples.values() if sample["status"] == "valid"]
    populated = [sample for sample in samples.values() if sample["metrics"]]
    ratio = len(valid) / len(populated) if populated else 0.0
    add_gate(gates, "V13.valid_windows",
             len(valid) >= 100 and ratio >= 0.80,
             f"valid={len(valid)} populated={len(populated)} ratio={ratio:.3f}")
    missing = 0
    nonfinite = 0
    zero_elapsed = 0
    for sample in valid:
        for metric in CORE_METRICS:
            if metric not in sample["metrics"]:
                missing += 1
                continue
            value = sample["metrics"][metric]
            if value is None or not math.isfinite(value):
                nonfinite += 1
        elapsed = sample["metrics"].get("sm__cycles_elapsed.avg")
        if elapsed is not None and elapsed == 0:
            zero_elapsed += 1
    zero_fraction = zero_elapsed / len(valid) if valid else 1.0
    add_gate(gates, "V21.metric_completeness",
             missing == 0 and nonfinite == 0 and zero_fraction <= 0.05,
             f"missing={missing} nonfinite={nonfinite} "
             f"zero_elapsed_fraction={zero_fraction:.3f}")
    metadata = meta["metadata"]
    metric_names = metadata.get("metric_list", [])
    add_gate(gates, "V12.metric_list_sha",
             metadata.get("metric_list_sha256") == metric_list_digest(metric_names),
             metadata.get("metric_list_sha256", ""))
    expected_metrics_sha = meta.get("expected_metrics_sha256", "")
    add_gate(gates, "V12.metric_file_sha",
             bool(expected_metrics_sha)
             and metadata.get("metrics_file_sha256") == expected_metrics_sha,
             f"expected={expected_metrics_sha} "
             f"actual={metadata.get('metrics_file_sha256')}")
    return {
        "enabled": True,
        "status": pm.get("status"),
        "config_passes": pm.get("config_passes"),
        "overflow": pm.get("overflow"),
        "valid_samples": len(valid),
        "populated_samples": len(populated),
        "valid_ratio": ratio,
        "missing_core_values": missing,
        "nonfinite_core_values": nonfinite,
        "zero_elapsed_fraction": zero_fraction,
        "samples": samples,
    }


def write_aligned_trace(run_dir: Path, activity: dict, pm: dict) -> dict:
    if not activity.get("enabled") or not pm.get("enabled"):
        return {"written": False}
    phase_id = activity.get("measurement_phase_id")
    rows = [row for row in read_csv(run_dir / "activity_trace.csv")
            if row.get("phase_id") == phase_id
            and row.get("record_type") == "kernel"]
    intervals = []
    for row in rows:
        start = to_int(row.get("start_ns"))
        end = to_int(row.get("end_ns"))
        if start is not None and end is not None and end > start:
            intervals.append((start, end, row.get("name", "")))
    intervals.sort()
    output = run_dir / "aligned_trace.csv"
    written = 0
    with output.open("w", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow([
            "run_id", "sample_id", "sample_start_ns", "sample_end_ns",
            "window_ns", "kernel_count", "overlap_ns", "alignment",
            "dominant_kernel_fraction", "attribution_scope",
        ])
        for sample_id, sample in sorted(pm["samples"].items()):
            if sample["status"] != "valid":
                continue
            start = sample["start"]
            end = sample["end"]
            if start is None or end is None or end <= start:
                continue
            overlaps = []
            for k_start, k_end, name in intervals:
                overlap = max(0, min(end, k_end) - max(start, k_start))
                if overlap > 0:
                    overlaps.append((overlap, name))
            window = end - start
            overlap_ns = sum(item[0] for item in overlaps)
            containing = [item for item in overlaps
                          if item[0] >= window - 1]
            if containing:
                alignment = "inside_kernel"
            elif overlaps:
                alignment = "boundary"
            else:
                alignment = "outside"
            dominant = (max(overlaps)[0] / window) if overlaps else 0.0
            writer.writerow([
                run_dir.name, sample_id, start, end, window,
                len(overlaps), overlap_ns, alignment, f"{dominant:.6f}",
                "device_level",
            ])
            written += 1
    return {"written": True, "rows": written, "valid_samples": pm["valid_samples"],
            "matches_valid": written == pm["valid_samples"]}


def validate_interference(run_dir: Path, gates: list) -> dict:
    path = run_dir / "interference_monitor.csv"
    if not path.exists():
        add_gate(gates, "V18.interference", False, "missing monitor")
        return {"available": False}
    rows = read_csv(path)
    by_pid = defaultdict(list)
    device_rows = []
    for row in rows:
        if row.get("row_type") == "process":
            pid = to_int(row.get("pid"))
            if pid is None:
                continue
            # pmon truncates to 15 chars: "benchmark_runne" for direct runs,
            # "ld-linux-aarch6" for the authorized privileged Docker route.
            if row.get("process_name", "").startswith(
                    ("benchmark_run", "ld-linux-aarch6")):
                continue
            by_pid[pid].append(row)
        elif row.get("row_type") == "device":
            device_rows.append(row)
    contaminated = False
    reasons = []
    for pid, samples in by_pid.items():
        sustained = 0
        for sample in samples:
            sm = to_float(sample.get("sm_pct"), 0.0)
            mem = to_float(sample.get("mem_pct"), 0.0)
            if sm >= 5.0 or mem >= 5.0:
                sustained += 1
                if sustained >= 2:
                    contaminated = True
                    reasons.append(
                        f"external pid={pid} name={samples[0].get('process_name')} "
                        f"sm={sm} mem={mem} for two consecutive samples"
                    )
                    break
            else:
                sustained = 0
    baseline_memory_util = None
    if device_rows:
        baseline_memory_util = statistics.median(
            to_float(row.get("gpu_mem_util_pct"), 0.0)
            for row in device_rows[:2]
        )
    elevated = 0
    if baseline_memory_util is not None:
        for row in device_rows:
            value = to_float(row.get("gpu_mem_util_pct"))
            if value is not None and value > baseline_memory_util + 10.0:
                elevated += 1
                if elevated >= 2:
                    contaminated = True
                    reasons.append(
                        "device memory utilization > baseline + 10 pp for "
                        "two consecutive samples"
                    )
                    break
            else:
                elevated = 0
    add_gate(gates, "V18.interference", not contaminated,
             "; ".join(reasons) if reasons else "no sustained external activity")
    return {
        "available": True,
        "contaminated": contaminated,
        "reasons": reasons,
        "external_pids": sorted(by_pid),
        "baseline_memory_util": baseline_memory_util,
        "device_samples": len(device_rows),
    }


def validate_environment(run_dir: Path, gates: list) -> dict:
    pre = run_dir / "environment_pre.txt"
    post = run_dir / "environment_post.txt"
    ok = pre.exists() and post.exists() and pre.stat().st_size > 0 \
        and post.stat().st_size > 0
    add_gate(gates, "V2.environment_snapshot", ok,
             f"pre={pre.exists()} post={post.exists()}")
    return {"pre": pre.exists(), "post": post.exists()}


def validate_run(run: dict, stage: str, manifest: dict, root: Path) -> dict:
    run_dir = root / run["path"]
    gates = []
    try:
        identity = validate_identity(run, manifest, run_dir, gates)
        identity["expected_metrics_sha256"] = manifest.get(
            (run["cell"], run["mode"]), {}).get("metrics_file_sha256", "")
        timing = validate_timing(run, identity, stage, gates)
        activity = validate_activity(run, identity, run_dir, gates)
        pm = validate_pm(run, identity, run_dir, gates)
        aligned = write_aligned_trace(run_dir, activity, pm)
        if aligned.get("written"):
            add_gate(gates, "V16.alignment",
                     aligned["matches_valid"],
                     f"rows={aligned['rows']} valid={aligned['valid_samples']}")
        interference = validate_interference(run_dir, gates)
        environment = validate_environment(run_dir, gates)
    except Exception as exc:  # keep an honest per-run failure record
        add_gate(gates, "V1.artifact_parse", False, repr(exc))
        identity = {}
        timing = {}
        activity = {}
        pm = {}
        aligned = {}
        interference = {}
        environment = {}
    passed = all(gate["passed"] for gate in gates)
    result = {
        "schema": "bubblescope.run_validation.v1",
        "run_id": run["run_id"],
        "cell": run["cell"],
        "mode": run["mode"],
        "stage": stage,
        "status": "valid" if passed else "rejected",
        "gates": gates,
        "timing": timing,
        "activity": {key: value for key, value in activity.items()
                     if key != "samples"},
        "pm": {key: value for key, value in pm.items() if key != "samples"},
        "aligned_trace": aligned,
        "interference": interference,
        "environment": environment,
        "operator": identity.get("operator"),
    }
    with (run_dir / "validation.json").open("w", encoding="utf-8") as handle:
        json.dump(result, handle, indent=2)
        handle.write("\n")
    return result


def load_manifest(config_dir: Path, repo: Path) -> dict:
    data = read_json(config_dir / "manifest.json")
    entries = {}
    for item in data["configs"]:
        entry = dict(item)
        config = read_json(repo / item["path"])
        if config["instrumentation"].get("pm_sampling"):
            metrics_path = repo / config["sampling"]["metrics_file"]
            entry["metrics_file_sha256"] = sha256_file(metrics_path)
        else:
            entry["metrics_file_sha256"] = ""
        entry["pinned_algo"] = config["workload"].get(
            "expected_algo_id", "")
        entries[(item["cell"], item["mode"])] = entry
    return entries


def load_runs(root: Path) -> list[dict]:
    log_path = root / "matrix_run_log.csv"
    rows = read_csv(log_path)
    runs = []
    for row in rows:
        path = row.get("run_dir", "")
        if not path:
            continue
        runs.append({
            "cell": row["cell"],
            "mode": row["mode"],
            "run_id": row["run_id"],
            "path": path,
            "exit_code": to_int(row.get("exit_code"), 1),
            "iteration": to_int(row.get("iteration"), 0),
        })
    return runs


def summarize(results: list[dict], root: Path, stage: str) -> dict:
    per_cell = defaultdict(lambda: defaultdict(lambda: {
        "observed": 0, "valid": 0, "rejected": 0, "block_ns": [],
        "valid_windows": [], "composition": Counter(),
    }))
    for result in results:
        bucket = per_cell[result["cell"]][result["mode"]]
        bucket["observed"] += 1
        bucket["valid" if result["status"] == "valid" else "rejected"] += 1
        if result.get("timing", {}).get("block_ns"):
            bucket["block_ns"].append(result["timing"]["block_ns"])
        if result.get("pm", {}).get("valid_samples"):
            bucket["valid_windows"].append(result["pm"]["valid_samples"])
        composition = result.get("activity", {}).get("composition")
        if composition:
            bucket["composition"][composition] += 1
    cells = {}
    for cell, modes in sorted(per_cell.items()):
        cells[cell] = {}
        for mode, bucket in sorted(modes.items()):
            blocks = sorted(bucket["block_ns"])
            windows = sorted(bucket["valid_windows"])
            cells[cell][mode] = {
                "observed": bucket["observed"],
                "valid": bucket["valid"],
                "rejected": bucket["rejected"],
                "block_ns_median": statistics.median(blocks) if blocks else None,
                "block_ms_median": (statistics.median(blocks) / 1e6) if blocks else None,
                "valid_windows_median": statistics.median(windows) if windows else None,
                "composition_counts": dict(bucket["composition"]),
            }
    rejected = [result for result in results if result["status"] != "valid"]
    rejected_dir = root / "rejected"
    rejected_dir.mkdir(exist_ok=True)
    with (rejected_dir / "index.csv").open("w", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(["run_id", "cell", "mode", "path", "failed_gates"])
        for result in rejected:
            failed = ",".join(
                gate["gate"] for gate in result.get("gates", [])
                if not gate["passed"]
            )
            writer.writerow([
                result["run_id"], result["cell"], result["mode"],
                result["run_id"], failed,
            ])
            link = rejected_dir / result["run_id"]
            if not link.exists():
                try:
                    link.symlink_to(Path("..") / result["cell"] / result["mode"]
                                    / result["run_id"])
                except OSError:
                    pass
    return {
        "schema": "bubblescope.matrix_validation_summary.v1",
        "stage": stage,
        "evidence_root": str(root),
        "runs_observed": len(results),
        "runs_valid": len(results) - len(rejected),
        "runs_rejected": len(rejected),
        "cells": cells,
        "rejected_run_ids": [result["run_id"] for result in rejected],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stage", choices=("pilot", "formal"), required=True)
    parser.add_argument("--root", required=True)
    parser.add_argument("--config-dir", default=None)
    parser.add_argument("--allow-partial", action="store_true")
    args = parser.parse_args()

    repo = Path(__file__).resolve().parents[2]
    root = Path(args.root).resolve()
    config_dir = Path(
        args.config_dir
        or repo / "configs/phase1/operators" / args.stage
    )
    if not root.exists():
        raise SystemExit(f"missing evidence root: {root}")
    manifest = load_manifest(config_dir, repo)
    runs = load_runs(root)
    for run in runs:
        path = Path(run["path"])
        if not path.is_absolute():
            candidate = root / path
            if not candidate.exists():
                candidate = repo / path
            run["path"] = str(candidate.resolve())
    if not runs:
        raise SystemExit(f"no runs in {root}/matrix_run_log.csv")
    expected_runs = 10 * 4 * (2 if args.stage == "pilot" else 12)
    if len(runs) < expected_runs and not args.allow_partial:
        raise SystemExit(
            f"observed {len(runs)} runs, expected {expected_runs}; "
            "use --allow-partial only for an explicitly partial matrix"
        )
    results = []
    for run in runs:
        result = validate_run(run, args.stage, manifest, root)
        results.append(result)
    summary = summarize(results, root, args.stage)
    summary_path = root / "matrix_validation_summary.json"
    with summary_path.open("w", encoding="utf-8") as handle:
        json.dump(summary, handle, indent=2)
        handle.write("\n")
    print(json.dumps({
        "summary": str(summary_path),
        "runs_observed": summary["runs_observed"],
        "runs_valid": summary["runs_valid"],
        "runs_rejected": summary["runs_rejected"],
    }))
    return 0 if summary["runs_rejected"] == 0 else 2


if __name__ == "__main__":
    sys.exit(main())
