#!/usr/bin/env python3
"""Negative/positive configuration tests for benchmark_runner.

Invalid configs must exit 5 before any GPU work; a minimal valid config must
exit 0 and produce the required output files.
"""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

BASE = {
    "schema": "bubblescope.benchmark_config.v1",
    "benchmark": "compute",
    "run_id": "config_test",
    "workload": {
        "type": "compute",
        "data_type": "fp32",
        "blocks": 1,
        "threads": 32,
        "iters": 1,
        "mem_mb": 1,
        "seed": 1,
    },
    "execution": {"streams": 1, "mode": "serial"},
    "warmup_iterations": 0,
    "repetitions": 1,
    "phase_target_ms": 15.0,
    "instrumentation": {"activity": False, "pm_sampling": False},
}


def variant(**updates):
    config = json.loads(json.dumps(BASE))
    for key, value in updates.items():
        if isinstance(value, dict) and isinstance(config.get(key), dict):
            config[key].update(value)
        else:
            config[key] = value
    return config


def main():
    runner = (
        Path(sys.argv[1])
        if len(sys.argv) > 1
        else Path("build/src/phase1/runner/benchmark_runner")
    )
    if not runner.exists():
        print(f"missing runner: {runner}", file=sys.stderr)
        return 2

    cases = [
        ("malformed_json", "{not json", 5),
        ("wrong_schema", variant(schema="wrong.schema"), 5),
        ("unknown_workload", variant(workload={"type": "gemm"}), 5),
        ("serial_two_streams",
         variant(execution={"streams": 2, "mode": "serial"}), 5),
        ("zero_threads", variant(workload={"threads": 0}), 5),
        ("pm_missing_sampling", variant(instrumentation={"activity": True,
                                                         "pm_sampling": True}), 5),
        ("pm_missing_metrics_file",
         variant(instrumentation={"activity": False, "pm_sampling": True},
                 sampling={"metric_set": "gb10_phase0_single_pass_v1"}), 5),
        ("pm_bad_trigger",
         variant(instrumentation={"activity": False, "pm_sampling": True},
                 sampling={"metrics_file":
                           "data/phase0/processed/pm_sampling_metric_set_v1.txt",
                           "trigger": "bogus"}), 5),
        ("pm_nonexistent_metrics_file",
         variant(instrumentation={"activity": False, "pm_sampling": True},
                 sampling={"metrics_file": "/nonexistent/metrics.txt"}), 5),
        ("valid_minimal", variant(), 0),
    ]

    failures = 0
    with tempfile.TemporaryDirectory(prefix="bubblescope_cfg_") as temp:
        temp_path = Path(temp)
        for name, config, expected in cases:
            config_path = temp_path / f"{name}.json"
            if isinstance(config, str):
                config_path.write_text(config)
            else:
                config_path.write_text(json.dumps(config))
            out_dir = temp_path / f"{name}_out"
            result = subprocess.run(
                [str(runner), "--config", str(config_path), "--out", str(out_dir)],
                capture_output=True,
                text=True,
            )
            ok = result.returncode == expected
            if expected == 0:
                required = [
                    "run_metadata.json",
                    "run_summary.json",
                    "workload_phases.csv",
                ]
                ok = ok and all((out_dir / item).exists() for item in required)
            else:
                ok = ok and not any(out_dir.glob("*")) if out_dir.exists() else ok
            print(
                f"{name}: {'PASS' if ok else 'FAIL'} "
                f"exit={result.returncode} expected={expected}"
            )
            if not ok:
                failures += 1
                print(result.stderr.strip())

        # Non-empty output directory without --force must be rejected.
        out_dir = temp_path / "nonempty_out"
        out_dir.mkdir()
        (out_dir / "existing.txt").write_text("keep")
        config_path = temp_path / "valid_minimal.json"
        result = subprocess.run(
            [str(runner), "--config", str(config_path), "--out", str(out_dir)],
            capture_output=True,
            text=True,
        )
        ok = result.returncode == 5 and (out_dir / "existing.txt").exists()
        print(f"nonempty_out_rejected: {'PASS' if ok else 'FAIL'} "
              f"exit={result.returncode}")
        failures += 0 if ok else 1

    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
