// BubbleScope Phase 1 - workload interface used by the benchmark harness.
//
// Lifecycle: allocate -> initialize -> (warmup) -> enqueue repeated times ->
// cleanup. `enqueue` must not allocate, synchronize, or perform I/O so the
// measured enqueue loop contains GPU work only.

#ifndef BUBBLESCOPE_PHASE1_WORKLOAD_H_
#define BUBBLESCOPE_PHASE1_WORKLOAD_H_

#include <cuda_runtime.h>

#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>

namespace bubblescope {
namespace phase1 {

struct WorkloadParams {
  std::string type = "compute";
  std::string data_type = "fp32";
  int blocks = 256;
  int threads = 256;
  int iters = 4096;
  int mem_mb = 128;
  uint64_t seed = 1234;
};

struct WorkloadInfo {
  std::string type;
  std::string description;
  int blocks = 0;
  int threads = 0;
  size_t bytes_allocated = 0;
  size_t elements = 0;
};

class Workload {
 public:
  virtual ~Workload() = default;
  virtual void allocate() = 0;
  virtual void initialize(cudaStream_t stream) = 0;
  virtual void warmup(cudaStream_t stream, int iterations) = 0;
  virtual void enqueue(cudaStream_t stream) = 0;
  virtual void cleanup() = 0;
  virtual WorkloadInfo info() const = 0;
};

// Returns nullptr and sets *error on invalid type or parameters.
std::unique_ptr<Workload> create_workload(const WorkloadParams& params,
                                          std::string* error);

}  // namespace phase1
}  // namespace bubblescope

#endif  // BUBBLESCOPE_PHASE1_WORKLOAD_H_
