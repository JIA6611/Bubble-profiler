#!/usr/bin/env bash
# BubbleScope Phase 0 M2 - PM Sampling metric-set validation.
#
# Uses the CUPTI Profiler Host API to build a config image for each candidate
# metric set and reports numOfPasses. cuptiPmSamplingSetConfig only accepts
# single-pass config images, so passes == 1 is the schedulability criterion.
#
# Read-only: does not start sampling or modify system configuration.
#
# Usage: scripts/phase0/validate_metric_sets.sh [path-to-enumerate_metrics]

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BIN="${1:-${REPO_ROOT}/build/src/phase0/metric_inventory/enumerate_metrics}"

if [ ! -x "${BIN}" ]; then
  echo "error: ${BIN} not found; build first with cmake --build build" >&2
  exit 1
fi

DISPLAY_NAME=""
test_set() {
  DISPLAY_NAME="$1"
  local metrics="$2"
  printf '%-38s ' "${DISPLAY_NAME}"
  timeout 40 "${BIN}" --test-metrics "${metrics}" 2>&1 | tail -1
}

# Baseline: SM + Tensor + GPU time.
test_set "sm+tensor+time" \
  "sm__cycles_active.avg,sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed,gpu__time_duration.sum"

# Warp counters conflict with SM counters.
test_set "sm+warps_active" \
  "sm__cycles_active.avg,smsp__warps_active.avg"

# Warp-only sets also need multiple passes when combined.
test_set "warps_active+warps_eligible" \
  "smsp__warps_active.avg,smsp__warps_eligible.avg"

# L1/L2 counters can share the SM/Tensor pass.
test_set "sm+tensor+l1_hit" \
  "sm__cycles_active.avg,sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed,l1tex__t_sector_hit_rate.pct"

test_set "sm+tensor+l1_hit+lts" \
  "sm__cycles_active.avg,sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed,l1tex__t_sector_hit_rate.pct,lts__t_sectors.sum"

# DRAM metrics are not accepted by the host API on GB10.
test_set "dram_throughput" \
  "dram__throughput.avg.pct_of_peak_sustained_elapsed"

# FMA and L1 throughput additions push the config to multiple passes.
test_set "sm+tensor+fma" \
  "sm__cycles_active.avg,sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed,gpu__time_duration.sum,sm__pipe_fma_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed"

test_set "sm+tensor+l1_throughput" \
  "sm__cycles_active.avg,sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed,gpu__time_duration.sum,l1tex__throughput.avg.pct_of_peak_sustained_elapsed"

# Chosen 10-metric set for the first PM Sampling experiment (validated 1 pass).
test_set "chosen_10_metric_set" \
  "sm__cycles_active.avg,sm__cycles_elapsed.avg,sm__pipe_tensor_cycles_active_realtime.avg.pct_of_peak_sustained_elapsed,gpu__time_duration.sum,l1tex__t_sector_hit_rate.pct,l1tex__t_sectors.sum,l1tex__t_sectors_lookup_miss.sum,lts__t_sectors.sum,lts__average_t_sector_hit_rate_realtime.pct,gpc__cgas_active_realtime.avg"
