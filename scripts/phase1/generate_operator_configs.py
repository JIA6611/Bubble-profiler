#!/usr/bin/env python3
"""Generate the frozen P1-M1 pilot/formal configuration matrix.

One file is emitted per cell and instrumentation mode. run_id is a template;
the driver overrides it with a unique per-run ID. Therefore every run of a
cell/mode is driven by byte-identical config content and one SHA256.

Pilot repetitions and warm-up counts are the pre-registered H values in
docs/phase1/P1-M1-workload-matrix.md. Formal repetitions are read from
configs/phase1/operators/formal_repetitions.json, which must be written and
reviewed after the pilot. Formal GEMM algorithm pinning is read from
configs/phase1/operators/pinned_algorithms.json when present.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import struct
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
METRICS_FILE = "data/phase0/processed/pm_sampling_metric_set_v1.txt"
MODES = {
    "none": {"activity": False, "pm_sampling": False},
    "activity": {"activity": True, "pm_sampling": False},
    "pm": {"activity": False, "pm_sampling": True},
    "both": {"activity": True, "pm_sampling": True},
}

# cell id -> specification. `kind` is operator or synthetic.
PILOT_CELLS = [
    {
        "id": "gemm_2048_bf16",
        "kind": "operator",
        "benchmark": "gemm",
        "workload": {
            "type": "gemm",
            "data_type": "bf16",
            "implementation": "cublasLt",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "short",
            "m": 2048,
            "n": 2048,
            "k": 2048,
            "seed": 1234,
        },
        "warmup": 3000,
        "repetitions": 120,
    },
    {
        "id": "gemm_4096_bf16",
        "kind": "operator",
        "benchmark": "gemm",
        "workload": {
            "type": "gemm",
            "data_type": "bf16",
            "implementation": "cublasLt",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "medium",
            "m": 4096,
            "n": 4096,
            "k": 4096,
            "seed": 1234,
        },
        "warmup": 500,
        "repetitions": 20,
    },
    {
        "id": "gemm_8192_bf16",
        "kind": "operator",
        "benchmark": "gemm",
        "workload": {
            "type": "gemm",
            "data_type": "bf16",
            "implementation": "cublasLt",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "large",
            "m": 8192,
            "n": 8192,
            "k": 8192,
            "seed": 1234,
        },
        "warmup": 80,
        "repetitions": 3,
    },
    {
        "id": "attn_prefill_s1024_bf16",
        "kind": "operator",
        "benchmark": "attention",
        "workload": {
            "type": "attention",
            "data_type": "bf16",
            "implementation": "cublas_batched_unfused",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "prefill_s1024",
            "batch": 1,
            "heads": 32,
            "q_seq": 1024,
            "kv_seq": 1024,
            "head_dim": 128,
            "causal": False,
            "softmax": "custom_cuda_rowwise_fp32",
            "seed": 1234,
        },
        "warmup": 400,
        "repetitions": 14,
    },
    {
        "id": "attn_prefill_s2048_bf16",
        "kind": "operator",
        "benchmark": "attention",
        "workload": {
            "type": "attention",
            "data_type": "bf16",
            "implementation": "cublas_batched_unfused",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "prefill_s2048",
            "batch": 1,
            "heads": 32,
            "q_seq": 2048,
            "kv_seq": 2048,
            "head_dim": 128,
            "causal": False,
            "softmax": "custom_cuda_rowwise_fp32",
            "seed": 1234,
        },
        "warmup": 120,
        "repetitions": 4,
    },
    {
        "id": "attn_decode_b32_sk1024_bf16",
        "kind": "operator",
        "benchmark": "attention",
        "workload": {
            "type": "attention",
            "data_type": "bf16",
            "implementation": "cublas_batched_unfused",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "decode_b32_sk1024",
            "batch": 32,
            "heads": 32,
            "q_seq": 1,
            "kv_seq": 1024,
            "head_dim": 128,
            "causal": False,
            "softmax": "custom_cuda_rowwise_fp32",
            "seed": 1234,
        },
        "warmup": 150,
        "repetitions": 5,
    },
    {
        "id": "mlp_prefill_m4096_bf16",
        "kind": "operator",
        "benchmark": "mlp",
        "workload": {
            "type": "mlp",
            "data_type": "bf16",
            "implementation": "cublasLt+elementwise",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "prefill_m4096",
            "tokens": 4096,
            "hidden": 4096,
            "intermediate": 11008,
            "activation": "silu",
            "seed": 1234,
        },
        "warmup": 100,
        "repetitions": 3,
    },
    {
        "id": "mlp_decode_m1_bf16",
        "kind": "operator",
        "benchmark": "mlp",
        "workload": {
            "type": "mlp",
            "data_type": "bf16",
            "implementation": "cublasLt+elementwise",
            "layout": "row_major",
            "compute_type": "fp32",
            "variant": "decode_m1",
            "tokens": 1,
            "hidden": 4096,
            "intermediate": 11008,
            "activation": "silu",
            "seed": 1234,
        },
        "warmup": 400,
        "repetitions": 12,
    },
    {
        "id": "memory_16m_fp32",
        "kind": "synthetic",
        "benchmark": "memory",
        "workload": {
            "type": "memory",
            "data_type": "fp32",
            "blocks": 512,
            "threads": 256,
            "iters": 1,
            "mem_mb": 16,
            "seed": 1234,
        },
        "warmup": 1000,
        "repetitions": 120,
    },
    {
        "id": "tiny_lowgrid_fp32",
        "kind": "synthetic",
        "benchmark": "tiny",
        "workload": {
            "type": "tiny",
            "data_type": "fp32",
            "blocks": 8,
            "threads": 32,
            "iters": 64,
            "mem_mb": 1,
            "seed": 1234,
        },
        "warmup": 50000,
        "repetitions": 5000,
    },
]


def fp32(value: float) -> float:
    return struct.unpack("f", struct.pack("f", value))[0]


def score_scale(head_dim: int) -> float:
    return fp32(1.0 / math.sqrt(float(head_dim)))


def load_json(path: Path) -> dict:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def formal_values(cell_id: str) -> tuple[int, int | None]:
    path = REPO / "configs/phase1/operators/formal_repetitions.json"
    if not path.exists():
        raise SystemExit(
            f"formal repetitions are not frozen: missing {path}. "
            "Run and review the pilot first."
        )
    data = load_json(path)
    if cell_id not in data:
        raise SystemExit(f"no frozen repetitions for {cell_id} in {path}")
    entry = data[cell_id]
    return int(entry["repetitions"]), int(entry["warmup"])


def pinned_algo(cell_id: str) -> str | None:
    path = REPO / "configs/phase1/operators/pinned_algorithms.json"
    if not path.exists():
        return None
    return load_json(path).get(cell_id)


def build_config(cell: dict, mode: str, stage: str) -> dict:
    cell_id = cell["id"]
    config = {
        "schema": (
            "bubblescope.benchmark_config.v2"
            if cell["kind"] == "operator"
            else "bubblescope.benchmark_config.v1"
        ),
        "benchmark": cell["benchmark"],
        "run_id": f"{cell_id}_{mode}_template",
        "workload": dict(cell["workload"]),
        "execution": {"streams": 1, "mode": "serial"},
        "warmup_iterations": int(cell["warmup"]),
        "repetitions": int(cell["repetitions"]),
        "phase_target_ms": 15.0,
        "instrumentation": dict(MODES[mode]),
    }
    if stage == "formal":
        reps, warmup = formal_values(cell_id)
        config["repetitions"] = reps
        config["warmup_iterations"] = warmup
        algo = pinned_algo(cell_id)
        if algo and cell["kind"] == "operator" and cell["benchmark"] == "gemm":
            config["workload"]["expected_algo_id"] = algo
    if config["workload"]["type"] == "attention":
        config["workload"]["score_scale"] = score_scale(
            int(config["workload"]["head_dim"])
        )
    if config["instrumentation"]["pm_sampling"]:
        config["sampling"] = {
            "interval_ns": 100000,
            "max_samples": 10000,
            "hardware_buffer_mb": 16,
            "metric_set": "gb10_phase0_single_pass_v1",
            "metrics_file": METRICS_FILE,
            "trigger": "auto",
        }
    return config


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stage", choices=("pilot", "formal"), required=True)
    parser.add_argument("--out-dir", default=None)
    parser.add_argument("--cell", action="append", default=None)
    parser.add_argument("--mode", action="append", default=None)
    args = parser.parse_args()

    out_dir = Path(
        args.out_dir
        or REPO / "configs/phase1/operators" / args.stage
    )
    cells = [cell for cell in PILOT_CELLS
             if not args.cell or cell["id"] in args.cell]
    modes = args.mode or list(MODES)
    unknown_modes = [mode for mode in modes if mode not in MODES]
    if unknown_modes:
        raise SystemExit(f"unknown modes: {unknown_modes}")
    if not cells:
        raise SystemExit("no cells selected")

    out_dir.mkdir(parents=True, exist_ok=True)
    manifest = {
        "schema": "bubblescope.operator_config_manifest.v1",
        "stage": args.stage,
        "generated_from": "scripts/phase1/generate_operator_configs.py",
        "configs": [],
    }
    for cell in cells:
        for mode in modes:
            config = build_config(cell, mode, args.stage)
            path = out_dir / f"{cell['id']}__{mode}.json"
            text = json.dumps(config, indent=2) + "\n"
            path.write_text(text, encoding="utf-8")
            manifest["configs"].append(
                {
                    "cell": cell["id"],
                    "mode": mode,
                    "path": str(path.relative_to(REPO)),
                    "sha256": hashlib.sha256(text.encode()).hexdigest(),
                    "schema": config["schema"],
                    "repetitions": config["repetitions"],
                    "warmup_iterations": config["warmup_iterations"],
                }
            )
    manifest_path = out_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n",
                             encoding="utf-8")
    print(f"wrote {len(manifest['configs'])} configs to {out_dir}")
    print(f"manifest: {manifest_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
