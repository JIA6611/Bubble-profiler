#!/usr/bin/env python3
"""P1-M1 v2 config validation tests. Exit 0 only when every case matches."""

from __future__ import annotations

import copy
import json
import math
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def fp32(value: float) -> float:
    return struct.unpack("f", struct.pack("f", value))[0]


BASE_GEMM = {
    "schema": "bubblescope.benchmark_config.v2",
    "benchmark": "gemm",
    "run_id": "config_test_gemm",
    "workload": {
        "type": "gemm",
        "data_type": "bf16",
        "implementation": "cublasLt",
        "layout": "row_major",
        "compute_type": "fp32",
        "variant": "test",
        "m": 128,
        "n": 128,
        "k": 128,
        "seed": 1234,
    },
    "execution": {"streams": 1, "mode": "serial"},
    "warmup_iterations": 10,
    "repetitions": 3,
    "phase_target_ms": 15.0,
    "instrumentation": {"activity": False, "pm_sampling": False},
}

BASE_ATTN = {
    "schema": "bubblescope.benchmark_config.v2",
    "benchmark": "attention",
    "run_id": "config_test_attn",
    "workload": {
        "type": "attention",
        "data_type": "bf16",
        "implementation": "cublas_batched_unfused",
        "layout": "row_major",
        "compute_type": "fp32",
        "variant": "test",
        "batch": 1,
        "heads": 2,
        "q_seq": 32,
        "kv_seq": 32,
        "head_dim": 128,
        "causal": False,
        "softmax": "custom_cuda_rowwise_fp32",
        "score_scale": fp32(1.0 / math.sqrt(128)),
        "seed": 1234,
    },
    "execution": {"streams": 1, "mode": "serial"},
    "warmup_iterations": 10,
    "repetitions": 3,
    "phase_target_ms": 15.0,
    "instrumentation": {"activity": False, "pm_sampling": False},
}

BASE_MLP = {
    "schema": "bubblescope.benchmark_config.v2",
    "benchmark": "mlp",
    "run_id": "config_test_mlp",
    "workload": {
        "type": "mlp",
        "data_type": "bf16",
        "implementation": "cublasLt+elementwise",
        "layout": "row_major",
        "compute_type": "fp32",
        "variant": "test",
        "tokens": 8,
        "hidden": 32,
        "intermediate": 64,
        "activation": "silu",
        "seed": 1234,
    },
    "execution": {"streams": 1, "mode": "serial"},
    "warmup_iterations": 10,
    "repetitions": 3,
    "phase_target_ms": 15.0,
    "instrumentation": {"activity": False, "pm_sampling": False},
}

BASE_V1 = {
    "schema": "bubblescope.benchmark_config.v1",
    "benchmark": "tiny",
    "run_id": "config_test_v1",
    "workload": {
        "type": "tiny",
        "data_type": "fp32",
        "blocks": 8,
        "threads": 32,
        "iters": 64,
        "mem_mb": 1,
        "seed": 1234,
    },
    "execution": {"streams": 1, "mode": "serial"},
    "warmup_iterations": 10,
    "repetitions": 3,
    "phase_target_ms": 12.0,
    "instrumentation": {"activity": False, "pm_sampling": False},
}


def without(mapping: dict, *keys: str) -> dict:
    result = copy.deepcopy(mapping)
    for key in keys:
        result.pop(key, None)
    return result


def with_workload(base: dict, **updates) -> dict:
    result = copy.deepcopy(base)
    result["workload"].update(updates)
    return result


CASES = [
    ("v2_gemm_valid", BASE_GEMM, 0),
    ("v2_attention_valid", BASE_ATTN, 0),
    ("v2_mlp_valid", BASE_MLP, 0),
    ("v1_synthetic_valid", BASE_V1, 0),
    ("v2_bad_type", with_workload(BASE_GEMM, type="compute"), 5),
    ("v2_bad_dtype", with_workload(BASE_GEMM, data_type="fp32"), 5),
    ("v2_bad_impl", with_workload(BASE_GEMM, implementation="cutlass"), 5),
    ("v2_bad_layout", with_workload(BASE_GEMM, layout="column_major"), 5),
    ("v2_bad_compute", with_workload(BASE_GEMM, compute_type="fp16"), 5),
    ("v2_missing_m", (lambda c: (c["workload"].pop("m"), c)[1])(
        copy.deepcopy(BASE_GEMM)), 5),
    ("v2_zero_reps", {**copy.deepcopy(BASE_GEMM), "repetitions": 0}, 5),
    ("v2_two_streams", {
        **copy.deepcopy(BASE_GEMM),
        "execution": {"streams": 2, "mode": "concurrent"},
    }, 5),
    ("v2_bad_algo",
     with_workload(BASE_GEMM, expected_algo_id="algo15"), 5),
    ("v2_attn_missing_scale",
     with_workload(BASE_ATTN, score_scale=None), 5),
    ("v2_attn_wrong_scale",
     with_workload(BASE_ATTN, score_scale=0.5), 5),
    ("v2_attn_wrong_softmax",
     with_workload(BASE_ATTN, softmax="fused_library"), 5),
    ("v2_mlp_wrong_activation",
     with_workload(BASE_MLP, activation="gelu"), 5),
    ("v2_unknown_schema", {**copy.deepcopy(BASE_GEMM),
                           "schema": "bubblescope.benchmark_config.v3"}, 5),
]


def run_case(binary: Path, name: str, config: dict) -> tuple[bool, str]:
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / f"{name}.json"
        if config["workload"].get("score_scale", "missing") is None:
            del config["workload"]["score_scale"]
        path.write_text(json.dumps(config, indent=2) + "\n")
        result = subprocess.run(
            [str(binary), "--config", str(path), "--check-config"],
            capture_output=True, text=True, check=False,
        )
        ok = result.returncode == 0
        detail = (result.stdout + result.stderr).strip()
        return ok, f"exit={result.returncode} {detail}"


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: test_operator_configs.py BUILD_RUNNER", file=sys.stderr)
        return 5
    binary = Path(sys.argv[1]).resolve()
    if not binary.exists():
        print(f"missing runner: {binary}", file=sys.stderr)
        return 5
    failures = 0
    for name, config, expected_exit in CASES:
        copy_config = copy.deepcopy(config)
        if copy_config["workload"].get("score_scale", "missing") is None:
            del copy_config["workload"]["score_scale"]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / f"{name}.json"
            path.write_text(json.dumps(copy_config, indent=2) + "\n")
            result = subprocess.run(
                [str(binary), "--config", str(path), "--check-config"],
                capture_output=True, text=True, check=False,
            )
        ok = result.returncode == expected_exit
        print(f"[{'PASS' if ok else 'FAIL'}] {name}: "
              f"exit={result.returncode} expected={expected_exit}")
        if not ok:
            failures += 1
            print(result.stdout)
            print(result.stderr)
    # Every generated pilot config must parse.
    pilot_dir = REPO / "configs/phase1/operators/pilot"
    if pilot_dir.exists():
        for path in sorted(pilot_dir.glob("*.json")):
            if path.name == "manifest.json":
                continue
            result = subprocess.run(
                [str(binary), "--config", str(path), "--check-config"],
                capture_output=True, text=True, check=False,
            )
            ok = result.returncode == 0
            print(f"[{'PASS' if ok else 'FAIL'}] generated/{path.name}")
            if not ok:
                failures += 1
                print(result.stdout)
                print(result.stderr)
    if failures:
        print(f"{failures} config test failure(s)")
        return 1
    print("all config tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
