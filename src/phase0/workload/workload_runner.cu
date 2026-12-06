// Runs the controlled workload without any profiler, as the overhead baseline.
//
// Writes the same host phases CSV as the Activity collector plus a JSON summary
// containing the steady-clock wall time and per-phase host means. There is no
// CUPTI initialization on this path.

#include "controlled_workload.h"

#include <cuda_runtime.h>

#include <chrono>
#include <ctime>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>

namespace {

using bubblescope::phase0::WorkloadConfig;
using bubblescope::phase0::run_controlled_workload;

std::string iso8601_now() {
  const std::time_t now = std::time(nullptr);
  std::tm tm{};
  gmtime_r(&now, &tm);
  char buf[32];
  std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buf;
}

void write_atomic(const std::string& path, const std::string& content) {
  const std::string tmp = path + ".tmp";
  {
    std::ofstream out(tmp, std::ios::out | std::ios::trunc);
    if (!out) throw std::runtime_error("cannot write " + tmp);
    out << content;
    out.flush();
    if (!out) throw std::runtime_error("write failed for " + tmp);
  }
  if (std::rename(tmp.c_str(), path.c_str()) != 0) {
    throw std::runtime_error("rename failed for " + path);
  }
}

}  // namespace

int main(int argc, char** argv) {
  std::string out_dir;
  WorkloadConfig config;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--out") == 0 && i + 1 < argc) {
      out_dir = argv[++i];
    } else if (std::strcmp(argv[i], "--reps") == 0 && i + 1 < argc) {
      config.reps = std::atoi(argv[++i]);
    } else if (std::strcmp(argv[i], "--gap-us") == 0 && i + 1 < argc) {
      config.gap_us = std::atoi(argv[++i]);
    } else {
      std::fprintf(stderr,
                   "usage: %s --out DIR [--reps N] [--gap-us US]\n", argv[0]);
      return 2;
    }
  }
  if (out_dir.empty() || config.reps < 1) {
    std::fprintf(stderr, "usage: %s --out DIR [--reps N>=1] [--gap-us US]\n",
                 argv[0]);
    return 2;
  }

  try {
    std::filesystem::create_directories(out_dir);
    // Match the collectors, which initialize the CUDA context before timing.
    cudaError_t init_result = cudaFree(nullptr);
    if (init_result != cudaSuccess) {
      throw std::runtime_error(std::string("cudaFree(0) failed: ") +
                               cudaGetErrorString(init_result));
    }
    const auto wall_start = std::chrono::steady_clock::now();
    const auto result =
        run_controlled_workload(config, out_dir + "/host_phases.csv");
    const auto wall_end = std::chrono::steady_clock::now();
    const auto wall_ns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                             wall_end - wall_start)
                             .count();

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.workload_runner.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"profiler\": \"none\",\n"
         << "  \"reps\": " << config.reps << ",\n"
         << "  \"gap_us\": " << config.gap_us << ",\n"
         << "  \"wall_ns\": " << wall_ns << ",\n"
         << "  \"host_phase_means_ns\": {\"compute\": "
         << result.compute_host_ns_mean << ", \"memory\": "
         << result.memory_host_ns_mean << ", \"gap\": "
         << result.gap_host_ns_mean << "}\n"
         << "}\n";
    write_atomic(out_dir + "/workload_summary.json", json.str());
    std::cout << "workload_runner: reps=" << config.reps
              << " wall_ns=" << wall_ns << " wrote " << out_dir
              << "/workload_summary.json\n";
    return 0;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "workload_runner: %s\n", ex.what());
    return 1;
  }
}
