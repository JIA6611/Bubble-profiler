// BubbleScope Phase 1 - synthetic microbenchmark workloads.
//
// Three families cover the P1-M0 workload space:
//   compute  - dependent FP32 FMA chain, large grid
//   memory   - grid-stride streaming read-modify-write over a buffer
//   tiny     - small grid, short loop (low-grid / launch-bound case)
//
// Kernels use extern "C" linkage so CUPTI Activity reports stable names.

#include "workload.h"

#include <algorithm>
#include <cstdio>
#include <stdexcept>
#include <string>

namespace bubblescope {
namespace phase1 {
namespace {

constexpr size_t kMiB = 1024 * 1024;

extern "C" __global__ void bubblescope_compute_kernel(float* out, size_t n,
                                                      int iters, float seed) {
  const size_t gid =
      static_cast<size_t>(blockIdx.x) * blockDim.x + threadIdx.x;
  float x = seed + static_cast<float>(gid % 1024) * 1e-6f;
  for (int i = 0; i < iters; ++i) {
    x = fmaf(x, 1.0000001f, 1e-7f);
  }
  if (gid < n) out[gid] = x;
}

extern "C" __global__ void bubblescope_memory_kernel(float* data, size_t n,
                                                      int iters) {
  const size_t stride = static_cast<size_t>(gridDim.x) * blockDim.x;
  for (int iteration = 0; iteration < iters; ++iteration) {
    for (size_t index =
             static_cast<size_t>(blockIdx.x) * blockDim.x + threadIdx.x;
         index < n; index += stride) {
      const float value = data[index];
      data[index] = fmaf(value, 1.000001f, 0.5f);
    }
  }
}

extern "C" __global__ void bubblescope_tiny_kernel(float* out, int iters) {
  const size_t gid =
      static_cast<size_t>(blockIdx.x) * blockDim.x + threadIdx.x;
  float x = 1.0f + static_cast<float>(gid % 7);
  for (int i = 0; i < iters; ++i) {
    x = fmaf(x, 0.9999999f, 1e-8f);
  }
  out[gid] = x;
}

void check_cuda(cudaError_t status, const char* call) {
  if (status != cudaSuccess) {
    throw std::runtime_error(std::string(call) + " failed: " +
                             cudaGetErrorString(status));
  }
}

class ComputeWorkload final : public Workload {
 public:
  explicit ComputeWorkload(const WorkloadParams& params) : params_(params) {}
  ~ComputeWorkload() override { cleanup(); }

  void allocate() override {
    const size_t grid_elements =
        static_cast<size_t>(params_.blocks) * params_.threads;
    const size_t output_elements = std::max<size_t>(
        grid_elements, static_cast<size_t>(params_.mem_mb) * kMiB / sizeof(float));
    elements_ = output_elements;
    check_cuda(cudaMalloc(reinterpret_cast<void**>(&device_out_),
                          elements_ * sizeof(float)),
               "cudaMalloc(compute)");
  }

  void initialize(cudaStream_t stream) override {
    check_cuda(cudaMemsetAsync(device_out_, 0, elements_ * sizeof(float),
                               stream),
               "cudaMemsetAsync(compute)");
    check_cuda(cudaStreamSynchronize(stream), "cudaStreamSynchronize(init)");
  }

  void warmup(cudaStream_t stream, int iterations) override {
    for (int i = 0; i < iterations; ++i) enqueue(stream);
  }

  void enqueue(cudaStream_t stream) override {
    bubblescope_compute_kernel<<<params_.blocks, params_.threads, 0, stream>>>(
        device_out_, elements_, params_.iters, static_cast<float>(params_.seed));
    check_cuda(cudaGetLastError(), "bubblescope_compute_kernel launch");
  }

  void cleanup() override {
    if (device_out_ != nullptr) {
      cudaFree(device_out_);
      device_out_ = nullptr;
    }
  }

  WorkloadInfo info() const override {
    WorkloadInfo out;
    out.type = "compute";
    out.description = "dependent fp32 FMA chain";
    out.blocks = params_.blocks;
    out.threads = params_.threads;
    out.bytes_allocated = elements_ * sizeof(float);
    out.elements = elements_;
    return out;
  }

 private:
  WorkloadParams params_;
  float* device_out_ = nullptr;
  size_t elements_ = 0;
};

class MemoryWorkload final : public Workload {
 public:
  explicit MemoryWorkload(const WorkloadParams& params) : params_(params) {}
  ~MemoryWorkload() override { cleanup(); }

  void allocate() override {
    elements_ = static_cast<size_t>(params_.mem_mb) * kMiB / sizeof(float);
    if (elements_ == 0) elements_ = 1;
    check_cuda(cudaMalloc(reinterpret_cast<void**>(&device_data_),
                          elements_ * sizeof(float)),
               "cudaMalloc(memory)");
  }

  void initialize(cudaStream_t stream) override {
    check_cuda(cudaMemsetAsync(device_data_, 0, elements_ * sizeof(float),
                               stream),
               "cudaMemsetAsync(memory)");
    check_cuda(cudaStreamSynchronize(stream), "cudaStreamSynchronize(init)");
  }

  void warmup(cudaStream_t stream, int iterations) override {
    for (int i = 0; i < iterations; ++i) enqueue(stream);
  }

  void enqueue(cudaStream_t stream) override {
    bubblescope_memory_kernel<<<params_.blocks, params_.threads, 0, stream>>>(
        device_data_, elements_, params_.iters);
    check_cuda(cudaGetLastError(), "bubblescope_memory_kernel launch");
  }

  void cleanup() override {
    if (device_data_ != nullptr) {
      cudaFree(device_data_);
      device_data_ = nullptr;
    }
  }

  WorkloadInfo info() const override {
    WorkloadInfo out;
    out.type = "memory";
    out.description = "grid-stride streaming read-modify-write";
    out.blocks = params_.blocks;
    out.threads = params_.threads;
    out.bytes_allocated = elements_ * sizeof(float);
    out.elements = elements_;
    return out;
  }

 private:
  WorkloadParams params_;
  float* device_data_ = nullptr;
  size_t elements_ = 0;
};

class TinyWorkload final : public Workload {
 public:
  explicit TinyWorkload(const WorkloadParams& params) : params_(params) {}
  ~TinyWorkload() override { cleanup(); }

  void allocate() override {
    elements_ = static_cast<size_t>(params_.blocks) * params_.threads;
    if (elements_ == 0) elements_ = 1;
    check_cuda(cudaMalloc(reinterpret_cast<void**>(&device_out_),
                          elements_ * sizeof(float)),
               "cudaMalloc(tiny)");
  }

  void initialize(cudaStream_t stream) override {
    check_cuda(cudaMemsetAsync(device_out_, 0, elements_ * sizeof(float),
                               stream),
               "cudaMemsetAsync(tiny)");
    check_cuda(cudaStreamSynchronize(stream), "cudaStreamSynchronize(init)");
  }

  void warmup(cudaStream_t stream, int iterations) override {
    for (int i = 0; i < iterations; ++i) enqueue(stream);
  }

  void enqueue(cudaStream_t stream) override {
    bubblescope_tiny_kernel<<<params_.blocks, params_.threads, 0, stream>>>(
        device_out_, params_.iters);
    check_cuda(cudaGetLastError(), "bubblescope_tiny_kernel launch");
  }

  void cleanup() override {
    if (device_out_ != nullptr) {
      cudaFree(device_out_);
      device_out_ = nullptr;
    }
  }

  WorkloadInfo info() const override {
    WorkloadInfo out;
    out.type = "tiny";
    out.description = "short low-grid kernel";
    out.blocks = params_.blocks;
    out.threads = params_.threads;
    out.bytes_allocated = elements_ * sizeof(float);
    out.elements = elements_;
    return out;
  }

 private:
  WorkloadParams params_;
  float* device_out_ = nullptr;
  size_t elements_ = 0;
};

}  // namespace

std::unique_ptr<Workload> create_workload(const WorkloadParams& params,
                                          std::string* error) {
  if (params.type == "gemm" || params.type == "attention" ||
      params.type == "mlp") {
    if (params.data_type != "bf16") {
      if (error != nullptr) {
        *error = "operator workload.data_type must be bf16";
      }
      return nullptr;
    }
    return create_operator_workload(params, error);
  }
  if (params.data_type != "fp32") {
    if (error != nullptr) *error = "workload.data_type must be fp32";
    return nullptr;
  }
  if (params.type == "compute") {
    return std::make_unique<ComputeWorkload>(params);
  }
  if (params.type == "memory") {
    return std::make_unique<MemoryWorkload>(params);
  }
  if (params.type == "tiny") {
    return std::make_unique<TinyWorkload>(params);
  }
  if (error != nullptr) {
    *error = "unknown workload.type: " + params.type;
  }
  return nullptr;
}

}  // namespace phase1
}  // namespace bubblescope
