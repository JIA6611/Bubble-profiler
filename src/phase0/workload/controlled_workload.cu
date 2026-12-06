// Controlled compute / memory / gap workload for Phase 0 collection.
//
// The workload is deliberately simple and deterministic: one compute kernel,
// one memory kernel, and one host-side idle gap per repetition, all on the
// default stream. It exists to give the Activity and PM Sampling collectors a
// workload with known phase boundaries, not to model a real DL operator.

#include "controlled_workload.h"

#include <cuda_runtime.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <stdexcept>
#include <string>
#include <thread>

namespace bubblescope {
namespace phase0 {
namespace {

#define CUDA_CHECK(call)                                                     \
  do {                                                                       \
    cudaError_t err__ = (call);                                              \
    if (err__ != cudaSuccess) {                                              \
      std::fprintf(stderr, "CUDA error at %s:%d: %s -> %s\n", __FILE__,      \
                   __LINE__, #call, cudaGetErrorString(err__));              \
      throw std::runtime_error("CUDA call failed: " #call);                  \
    }                                                                        \
  } while (0)

// CLOCK_REALTIME (via system_clock) so host phase boundaries share the Unix
// epoch of CUPTI Activity timestamps; see M5 clock-offset measurement.
using Clock = std::chrono::system_clock;

uint64_t now_ns() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(
          Clock::now().time_since_epoch())
          .count());
}

// Four independent FMA chains per thread. The conditional store depends on the
// chain result, so the compiler cannot eliminate the arithmetic.
__global__ void phase0_compute_kernel(float* out, int iters, float a, float b) {
  const int tid = blockIdx.x * blockDim.x + threadIdx.x;
  float x0 = static_cast<float>(tid) * 1.0e-7f + 0.125f;
  float x1 = x0 + 0.25f;
  float x2 = x0 + 0.5f;
  float x3 = x0 + 0.75f;
#pragma unroll 1
  for (int i = 0; i < iters; ++i) {
    x0 = fmaf(x0, a, b);
    x1 = fmaf(x1, a, b);
    x2 = fmaf(x2, a, b);
    x3 = fmaf(x3, a, b);
  }
  const float sum = x0 + x1 + x2 + x3;
  if (sum == 12345.678f) {
    out[tid] = sum;
  }
}

// Grid-stride streaming reads. The guard store depends on every loaded value,
// so the loads cannot be dead-code eliminated.
__global__ void phase0_memory_kernel(const float4* in, float4* out,
                                     size_t n4) {
  size_t i = static_cast<size_t>(blockIdx.x) * blockDim.x + threadIdx.x;
  const size_t stride = static_cast<size_t>(gridDim.x) * blockDim.x;
  float4 acc = make_float4(0.0f, 0.0f, 0.0f, 0.0f);
  for (; i < n4; i += stride) {
    const float4 v = in[i];
    acc.x += v.x;
    acc.y += v.y;
    acc.z += v.z;
    acc.w += v.w;
  }
  if (acc.x == 1.0e30f && acc.y == 1.0e30f && acc.z == 1.0e30f &&
      acc.w == 1.0e30f) {
    out[0] = acc;
  }
}

struct PhaseWriter {
  explicit PhaseWriter(const std::string& path) {
    if (!path.empty()) {
      file.open(path, std::ios::out | std::ios::trunc);
      if (!file) {
        throw std::runtime_error("cannot open phase CSV: " + path);
      }
      file << "phase,rep,host_start_ns,host_end_ns,clock_id\n";
    }
  }

  void write(const char* phase, int rep, uint64_t start_ns, uint64_t end_ns) {
    if (!file.is_open()) {
      return;
    }
    file << phase << ',' << rep << ',' << start_ns << ',' << end_ns
         << ",CLOCK_REALTIME\n";
  }

  std::ofstream file;
};

}  // namespace

WorkloadResult run_controlled_workload(const WorkloadConfig& config,
                                       const std::string& phase_csv_path) {
  if (config.reps <= 0) {
    throw std::invalid_argument("reps must be positive");
  }
  if (config.compute_iters <= 0 || config.mem_mb <= 0) {
    throw std::invalid_argument("compute_iters and mem_mb must be positive");
  }

  const size_t compute_threads_total =
      static_cast<size_t>(config.compute_blocks) * config.compute_threads;
  float* compute_out = nullptr;
  CUDA_CHECK(cudaMalloc(&compute_out, compute_threads_total * sizeof(float)));

  const size_t mem_bytes = static_cast<size_t>(config.mem_mb) * 1024 * 1024;
  const size_t n4 = mem_bytes / sizeof(float4);
  float4* mem_in = nullptr;
  float4* mem_out = nullptr;
  CUDA_CHECK(cudaMalloc(&mem_in, n4 * sizeof(float4)));
  CUDA_CHECK(cudaMalloc(&mem_out, sizeof(float4)));
  CUDA_CHECK(cudaMemsetAsync(mem_in, 0, n4 * sizeof(float4)));
  CUDA_CHECK(cudaStreamSynchronize(0));

  PhaseWriter phases(phase_csv_path);
  WorkloadResult result;
  double compute_total_ns = 0.0;
  double memory_total_ns = 0.0;
  double gap_total_ns = 0.0;

  const int mem_grid =
      config.mem_blocks < static_cast<int>((n4 + config.mem_threads - 1) /
                                           config.mem_threads)
          ? config.mem_blocks
          : static_cast<int>((n4 + config.mem_threads - 1) / config.mem_threads);

  for (int rep = 0; rep < config.reps; ++rep) {
    {
      const uint64_t start = now_ns();
      phase0_compute_kernel<<<config.compute_blocks, config.compute_threads>>>(
          compute_out, config.compute_iters, 1.0000001f, 1.0e-7f);
      CUDA_CHECK(cudaGetLastError());
      CUDA_CHECK(cudaStreamSynchronize(0));
      const uint64_t end = now_ns();
      phases.write("compute", rep, start, end);
      compute_total_ns += static_cast<double>(end - start);
      ++result.compute_launches;
    }
    {
      const uint64_t start = now_ns();
      phase0_memory_kernel<<<mem_grid, config.mem_threads>>>(mem_in, mem_out,
                                                             n4);
      CUDA_CHECK(cudaGetLastError());
      CUDA_CHECK(cudaStreamSynchronize(0));
      const uint64_t end = now_ns();
      phases.write("memory", rep, start, end);
      memory_total_ns += static_cast<double>(end - start);
      ++result.memory_launches;
    }
    {
      const uint64_t start = now_ns();
      std::this_thread::sleep_for(std::chrono::microseconds(config.gap_us));
      const uint64_t end = now_ns();
      phases.write("gap", rep, start, end);
      gap_total_ns += static_cast<double>(end - start);
    }
  }

  CUDA_CHECK(cudaFree(compute_out));
  CUDA_CHECK(cudaFree(mem_in));
  CUDA_CHECK(cudaFree(mem_out));

  result.compute_host_ns_mean = compute_total_ns / config.reps;
  result.memory_host_ns_mean = memory_total_ns / config.reps;
  result.gap_host_ns_mean = gap_total_ns / config.reps;
  return result;
}

}  // namespace phase0
}  // namespace bubblescope
