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

  // P1-M1 operator fields. Empty numeric shapes are invalid for v2 operator
  // workloads and are validated by the runner before factory creation.
  std::string implementation;
  std::string layout = "row_major";
  std::string compute_type = "fp32";
  std::string variant;
  std::string activation = "silu";
  std::string softmax = "custom_cuda_rowwise_fp32";
  int m = 0;
  int n = 0;
  int k = 0;
  int batch = 1;
  int heads = 1;
  int q_seq = 0;
  int kv_seq = 0;
  int head_dim = 0;
  int tokens = 0;
  int hidden = 0;
  int intermediate = 0;
  bool causal = false;
  bool preserve_scores = false;
  double score_scale = 0.0;
  std::string expected_algo_id;
};

struct WorkloadInfo {
  std::string type;
  std::string description;
  int blocks = 0;
  int threads = 0;
  size_t bytes_allocated = 0;
  size_t elements = 0;

  // JSON object (without a surrounding key) describing the exact operator
  // identity and the algorithm/library facts resolved during initialization.
  std::string operator_json;
  std::string operator_class;
  std::string variant;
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

// Dispatches gemm/attention/mlp and returns nullptr for other types. Kept
// separate so the v1 synthetic factory remains unchanged.
std::unique_ptr<Workload> create_operator_workload(const WorkloadParams& params,
                                                   std::string* error);

// Runs the deterministic P1-M1 correctness contract (design section 5.5) and
// writes correctness.json. Returns 0 pass, 1 numerical/determinism failure,
// 2 environment/setup failure, 3 unsupported case.
int run_operator_correctness(const std::string& json_path, std::string* error);

}  // namespace phase1
}  // namespace bubblescope

#endif  // BUBBLESCOPE_PHASE1_WORKLOAD_H_
