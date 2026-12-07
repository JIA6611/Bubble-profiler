#!/usr/bin/env python3
"""Record GPU and per-process state around one P1-M1 run.

Runs until SIGTERM/SIGINT. Device rows carry utilization, clocks, temperature,
power and memory; process rows carry nvidia-smi pmon SM/memory percentages and
the process used-memory from --query-compute-apps. This is an observation-only
monitor: it never changes clocks, power, or permissions.

The per-process `mem` percentage is nvidia-smi's memory-controller utilization
signal, not a DRAM byte counter. It is used only for the frozen contamination
rule in docs/phase1/P1-M1-validation.md section 3.3.
"""

from __future__ import annotations

import argparse
import csv
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

STOP = False
# nvidia-smi pmon truncates process names (15 chars). Own-run processes appear
# as "benchmark_runne" when launched directly, and as "ld-linux-aarch6" when
# launched through the authorized privileged Docker loader (the loader is the
# visible process). Both are excluded; the external-tenant rule only applies to
# other processes. The loader prefix is specific to this project's documented
# Docker route.
EXCLUDED_NAME_PREFIXES = ("benchmark_run", "ld-linux-aarch6")


def on_signal(signum, frame):  # noqa: ARG001
    global STOP
    STOP = True


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def run_query(columns: str) -> list[list[str]]:
    command = [
        "nvidia-smi",
        f"--query-gpu={columns}",
        "--format=csv,noheader,nounits",
    ]
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        return []
    rows = []
    for line in result.stdout.splitlines():
        line = line.strip()
        if line:
            rows.append([part.strip() for part in line.split(",")])
    return rows


def run_compute_apps() -> dict[int, int]:
    command = [
        "nvidia-smi",
        "--query-compute-apps=pid,used_memory",
        "--format=csv,noheader,nounits",
    ]
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        return {}
    memory = {}
    for line in result.stdout.splitlines():
        parts = [part.strip() for part in line.split(",")]
        if len(parts) != 2:
            continue
        try:
            memory[int(parts[0])] = int(parts[1])
        except ValueError:
            continue
    return memory


def run_pmon() -> list[dict]:
    command = ["nvidia-smi", "pmon", "-c", "1"]
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        return []
    rows = []
    for line in result.stdout.splitlines():
        if not line or line.lstrip().startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 10:
            continue
        gpu, pid, kind, sm, mem, enc, dec, jpg, ofa = parts[:9]
        name = " ".join(parts[9:])
        if pid == "-" or name.startswith(EXCLUDED_NAME_PREFIXES):
            continue
        try:
            pid_value = int(pid)
            sm_value = int(sm) if sm != "-" else None
            mem_value = int(mem) if mem != "-" else None
        except ValueError:
            continue
        rows.append(
            {
                "gpu": gpu,
                "pid": pid_value,
                "type": kind,
                "sm": sm_value,
                "mem": mem_value,
                "enc": enc,
                "dec": dec,
                "jpg": jpg,
                "ofa": ofa,
                "name": name,
            }
        )
    return rows


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True)
    parser.add_argument("--interval-ms", type=int, default=250)
    args = parser.parse_args()
    if args.interval_ms < 50:
        raise SystemExit("--interval-ms must be >= 50")
    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    path = Path(args.output)
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "timestamp_utc",
                "monotonic_ns",
                "row_type",
                "pid",
                "process_name",
                "sm_pct",
                "mem_pct",
                "gpu_util_pct",
                "gpu_mem_util_pct",
                "sm_clock_mhz",
                "mem_clock_mhz",
                "temperature_c",
                "power_w",
                "memory_used_mib",
            ]
        )
        handle.flush()
        while not STOP:
            stamp = utc_now()
            monotonic_ns = time.monotonic_ns()
            device_rows = run_query(
                "utilization.gpu,utilization.memory,clocks.sm,clocks.mem,"
                "temperature.gpu,power.draw,memory.used"
            )
            apps = run_compute_apps()
            processes = run_pmon()
            for row in device_rows:
                values = row + [""] * (7 - len(row))
                writer.writerow(
                    [
                        stamp,
                        monotonic_ns,
                        "device",
                        "",
                        "",
                        "",
                        "",
                        values[0],
                        values[1],
                        values[2],
                        values[3],
                        values[4],
                        values[5],
                        values[6],
                    ]
                )
            for process in processes:
                writer.writerow(
                    [
                        stamp,
                        monotonic_ns,
                        "process",
                        process["pid"],
                        process["name"],
                        "" if process["sm"] is None else process["sm"],
                        "" if process["mem"] is None else process["mem"],
                        "",
                        "",
                        "",
                        "",
                        "",
                        "",
                        apps.get(process["pid"], ""),
                    ]
                )
            handle.flush()
            deadline = time.monotonic() + args.interval_ms / 1000.0
            while not STOP and time.monotonic() < deadline:
                time.sleep(min(0.05, max(0.0, deadline - time.monotonic())))
    return 0


if __name__ == "__main__":
    sys.exit(main())
