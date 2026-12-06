#pragma once

#include <cstdint>
#include <string>

namespace bubblescope {
namespace phase0 {

// Controlled workload used by the Phase 0 collectors.
//
// Each repetition performs, strictly in order on one stream:
//   1. compute kernel  (FMA dependency chains, SM-heavy)
//   2. memory kernel   (grid-stride float4 streaming reads, memory-heavy)
//   3. host-side gap   (no GPU work queued; GPU is idle)
// Every phase is bracketed by a stream synchronize and a host monotonic
// timestamp, so the host phase CSV and the CUPTI GPU timeline can be joined.
struct WorkloadConfig {
  int reps = 5;
  int compute_blocks = 256;
  int compute_threads = 256;
  int compute_iters = 200000;
  int mem_blocks = 1024;
  int mem_threads = 256;
  int mem_mb = 128;
  int gap_us = 5000;
};

struct WorkloadResult {
  int compute_launches = 0;
  int memory_launches = 0;
  double compute_host_ns_mean = 0.0;
  double memory_host_ns_mean = 0.0;
  double gap_host_ns_mean = 0.0;
};

// Runs the workload on the current device. If phase_csv_path is non-empty,
// writes: phase,rep,host_start_ns,host_end_ns using CLOCK_MONOTONIC.
WorkloadResult run_controlled_workload(const WorkloadConfig& config,
                                       const std::string& phase_csv_path);

}  // namespace phase0
}  // namespace bubblescope
