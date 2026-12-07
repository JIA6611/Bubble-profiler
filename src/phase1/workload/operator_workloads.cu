// BubbleScope Phase 1 - P1-M1 real operator workloads.
//
// Identities:
//   GEMM      : cuBLASLt row-major BF16 input, FP32 compute/accumulation,
//               BF16 output.
//   Attention : QK^T (batched GEMM, alpha=1/sqrt(D)) -> custom row-wise
//               softmax (FP32 max/sum) -> PV (batched GEMM). This is an
//               unfused attention module, not FlashAttention.
//   MLP       : up GEMM -> SiLU -> down GEMM. The module is never one GEMM.
//
// The operator classes expose deterministic test-buffer load/copy helpers used
// only by run_operator_correctness(); the measured enqueue path does not
// allocate, synchronize, or perform I/O.

#include "workload.h"

#include <cublasLt.h>
#include <cublas_v2.h>
#include <cuda.h>
#include <cuda_bf16.h>
#include <cuda_runtime.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <limits>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace bubblescope {
namespace phase1 {
namespace {

constexpr int kMaxHeuristicResults = 8;
constexpr size_t kLtWorkspaceLimit = 256ULL * 1024 * 1024;

void check_cuda(cudaError_t status, const char* call) {
  if (status != cudaSuccess) {
    throw std::runtime_error(std::string(call) + " failed: " +
                             cudaGetErrorString(status));
  }
}

void check_cublas(cublasStatus_t status, const char* call) {
  if (status != CUBLAS_STATUS_SUCCESS) {
    throw std::runtime_error(std::string(call) + " failed: cublas status " +
                             std::to_string(static_cast<int>(status)));
  }
}

void check_cublaslt(cublasStatus_t status, const char* call) {
  if (status != CUBLAS_STATUS_SUCCESS) {
    throw std::runtime_error(std::string(call) + " failed: cublasLt status " +
                             std::to_string(static_cast<int>(status)));
  }
}

std::string cublas_version_string() {
  return std::to_string(CUBLAS_VER_MAJOR) + "." +
         std::to_string(CUBLAS_VER_MINOR) + "." +
         std::to_string(CUBLAS_VER_PATCH);
}

std::string float_hex_string(float value) {
  uint32_t bits = 0;
  std::memcpy(&bits, &value, sizeof(bits));
  char buffer[16];
  std::snprintf(buffer, sizeof(buffer), "0x%08x", bits);
  return buffer;
}

std::string algo_id_string(int id) {
  char buffer[32];
  std::snprintf(buffer, sizeof(buffer), "0x%x",
                static_cast<unsigned int>(id));
  return buffer;
}

uint16_t float_to_bf16_bits(float value) {
  uint32_t bits = 0;
  std::memcpy(&bits, &value, sizeof(bits));
  if (std::isnan(value)) return static_cast<uint16_t>((bits >> 16) | 0x0040u);
  const uint32_t lsb = (bits >> 16) & 1u;
  bits += 0x7fffu + lsb;
  return static_cast<uint16_t>(bits >> 16);
}

float bf16_bits_to_float(uint16_t bits) {
  const uint32_t wide = static_cast<uint32_t>(bits) << 16;
  float value = 0.0f;
  std::memcpy(&value, &wide, sizeof(value));
  return value;
}

__device__ __forceinline__ float bf16_to_float_dev(__nv_bfloat16 value) {
  return __bfloat162float(value);
}

__device__ __forceinline__ __nv_bfloat16 float_to_bf16_dev(float value) {
  return __float2bfloat16_rn(value);
}

// Deterministic device fill. This is initialization, never measured. The
// exact per-operand range is recorded in metadata; correctness tests load
// their own host-generated inputs and do not depend on this kernel.
extern "C" __global__ void bubblescope_bf16_fill_kernel(
    __nv_bfloat16* data, size_t n, uint64_t seed, float low, float high) {
  const size_t index =
      static_cast<size_t>(blockIdx.x) * blockDim.x + threadIdx.x;
  if (index >= n) return;
  uint32_t state = static_cast<uint32_t>(seed) ^
                   static_cast<uint32_t>(index * 2654435761u);
  state = state * 1664525u + 1013904223u;
  state = state * 1664525u + 1013904223u;
  const float u =
      static_cast<float>(state >> 8) * (1.0f / 16777216.0f);
  data[index] = float_to_bf16_dev(low + (high - low) * u);
}

extern "C" __global__ void bubblescope_attention_softmax_kernel(
    __nv_bfloat16* scores, __nv_bfloat16* probabilities, int rows, int q_seq,
    int kv_seq, int causal) {
  const int row = blockIdx.x;
  if (row >= rows) return;
  const int query = row % q_seq;
  const int limit = causal != 0 ? query + (kv_seq - q_seq) : kv_seq - 1;
  const int offset = row * kv_seq;

  __shared__ float reduction[256];
  const int tid = threadIdx.x;
  float maximum = -INFINITY;
  for (int key = tid; key < kv_seq; key += blockDim.x) {
    if (key <= limit) {
      maximum = fmaxf(maximum,
                      bf16_to_float_dev(scores[offset + key]));
    }
  }
  reduction[tid] = maximum;
  __syncthreads();
  for (int stride = blockDim.x / 2; stride > 0; stride >>= 1) {
    if (tid < stride) {
      reduction[tid] = fmaxf(reduction[tid], reduction[tid + stride]);
    }
    __syncthreads();
  }
  maximum = reduction[0];

  float sum = 0.0f;
  for (int key = tid; key < kv_seq; key += blockDim.x) {
    if (key <= limit) {
      sum += expf(bf16_to_float_dev(scores[offset + key]) - maximum);
    }
  }
  reduction[tid] = sum;
  __syncthreads();
  for (int stride = blockDim.x / 2; stride > 0; stride >>= 1) {
    if (tid < stride) reduction[tid] += reduction[tid + stride];
    __syncthreads();
  }
  sum = reduction[0];

  __nv_bfloat16* destination =
      probabilities != nullptr ? probabilities : scores;
  for (int key = tid; key < kv_seq; key += blockDim.x) {
    float probability = 0.0f;
    if (key <= limit) {
      probability =
          expf(bf16_to_float_dev(scores[offset + key]) - maximum) / sum;
    }
    destination[offset + key] = float_to_bf16_dev(probability);
  }
}

extern "C" __global__ void bubblescope_silu_kernel(
    const __nv_bfloat16* input, __nv_bfloat16* output, size_t n) {
  const size_t index =
      static_cast<size_t>(blockIdx.x) * blockDim.x + threadIdx.x;
  if (index >= n) return;
  const float x = bf16_to_float_dev(input[index]);
  output[index] = float_to_bf16_dev(x / (1.0f + expf(-x)));
}

void fill_bf16(__nv_bfloat16* data, size_t n, uint64_t seed, float low,
               float high, cudaStream_t stream) {
  if (n == 0) return;
  const int threads = 256;
  const size_t blocks = (n + threads - 1) / threads;
  bubblescope_bf16_fill_kernel<<<static_cast<unsigned int>(blocks), threads, 0,
                                   stream>>>(data, n, seed, low, high);
  check_cuda(cudaGetLastError(), "bf16 fill launch");
}

// ---------------------------------------------------------------------------
// cuBLASLt row-major GEMM helper
// ---------------------------------------------------------------------------

class LtGemm {
 public:
  LtGemm() = default;
  ~LtGemm() { destroy(); }

  LtGemm(const LtGemm&) = delete;
  LtGemm& operator=(const LtGemm&) = delete;

  void configure(int m, int n, int k, const std::string& expected_algo_id) {
    m_ = m;
    n_ = n;
    k_ = k;
    expected_algo_id_ = expected_algo_id;
    check_cublaslt(cublasLtCreate(&handle_), "cublasLtCreate");
    check_cublaslt(cublasLtMatmulDescCreate(&operation_, CUBLAS_COMPUTE_32F,
                                            CUDA_R_32F),
                   "cublasLtMatmulDescCreate");
    const cublasLtOrder_t order = CUBLASLT_ORDER_ROW;
    check_cublaslt(cublasLtMatrixLayoutCreate(&a_desc_, CUDA_R_16BF, m, k, k),
                   "cublasLtMatrixLayoutCreate(A)");
    check_cublaslt(cublasLtMatrixLayoutCreate(&b_desc_, CUDA_R_16BF, k, n, n),
                   "cublasLtMatrixLayoutCreate(B)");
    check_cublaslt(cublasLtMatrixLayoutCreate(&c_desc_, CUDA_R_16BF, m, n, n),
                   "cublasLtMatrixLayoutCreate(C)");
    check_cublaslt(cublasLtMatrixLayoutSetAttribute(
                       a_desc_, CUBLASLT_MATRIX_LAYOUT_ORDER, &order,
                       sizeof(order)),
                   "layout order A");
    check_cublaslt(cublasLtMatrixLayoutSetAttribute(
                       b_desc_, CUBLASLT_MATRIX_LAYOUT_ORDER, &order,
                       sizeof(order)),
                   "layout order B");
    check_cublaslt(cublasLtMatrixLayoutSetAttribute(
                       c_desc_, CUBLASLT_MATRIX_LAYOUT_ORDER, &order,
                       sizeof(order)),
                   "layout order C");
    check_cublaslt(cublasLtMatmulPreferenceCreate(&preference_),
                   "cublasLtMatmulPreferenceCreate");
    check_cublaslt(cublasLtMatmulPreferenceSetAttribute(
                       preference_, CUBLASLT_MATMUL_PREF_MAX_WORKSPACE_BYTES,
                       &kLtWorkspaceLimit, sizeof(kLtWorkspaceLimit)),
                   "workspace preference");

    cublasLtMatmulHeuristicResult_t results[kMaxHeuristicResults]{};
    int returned = 0;
    check_cublaslt(cublasLtMatmulAlgoGetHeuristic(
                       handle_, operation_, a_desc_, b_desc_, c_desc_, c_desc_,
                       preference_, kMaxHeuristicResults, results, &returned),
                   "cublasLtMatmulAlgoGetHeuristic");
    if (returned <= 0) {
      throw std::runtime_error("cuBLASLt heuristic returned no algorithm");
    }
    heuristic_count_ = returned;
    int chosen = -1;
    for (int i = 0; i < returned; ++i) {
      int id = 0;
      size_t written = 0;
      check_cublaslt(cublasLtMatmulAlgoConfigGetAttribute(
                         &results[i].algo, CUBLASLT_ALGO_CONFIG_ID, &id,
                         sizeof(id), &written),
                     "algorithm id query");
      if (expected_algo_id_.empty() || algo_id_string(id) == expected_algo_id_) {
        chosen = i;
        break;
      }
    }
    if (chosen < 0) {
      throw std::runtime_error("pinned cuBLASLt algorithm not returned: " +
                               expected_algo_id_);
    }
    algo_ = results[chosen].algo;
    algo_id_ = 0;
    size_t written = 0;
    check_cublaslt(cublasLtMatmulAlgoConfigGetAttribute(
                       &algo_, CUBLASLT_ALGO_CONFIG_ID, &algo_id_,
                       sizeof(algo_id_), &written),
                   "selected algorithm id query");
    workspace_bytes_ = results[chosen].workspaceSize;
    if (workspace_bytes_ > kLtWorkspaceLimit) {
      throw std::runtime_error("cuBLASLt workspace exceeds preference limit");
    }
    if (workspace_bytes_ > 0) {
      check_cuda(cudaMalloc(&workspace_, workspace_bytes_),
                 "cudaMalloc(cuBLASLt workspace)");
    }
  }

  void run(const void* a, const void* b, void* c, float alpha, float beta,
           cudaStream_t stream) const {
    check_cublaslt(cublasLtMatmul(handle_, operation_, &alpha, a, a_desc_, b,
                                  b_desc_, &beta, c, c_desc_, c, c_desc_,
                                  &algo_, workspace_, workspace_bytes_,
                                  stream),
                   "cublasLtMatmul");
  }

  int algo_id() const { return algo_id_; }
  std::string algo_id_text() const { return algo_id_string(algo_id_); }
  size_t workspace_bytes() const { return workspace_bytes_; }
  int heuristic_count() const { return heuristic_count_; }

  void destroy() {
    if (workspace_ != nullptr) {
      cudaFree(workspace_);
      workspace_ = nullptr;
    }
    if (preference_ != nullptr) {
      cublasLtMatmulPreferenceDestroy(preference_);
      preference_ = nullptr;
    }
    if (a_desc_ != nullptr) {
      cublasLtMatrixLayoutDestroy(a_desc_);
      a_desc_ = nullptr;
    }
    if (b_desc_ != nullptr) {
      cublasLtMatrixLayoutDestroy(b_desc_);
      b_desc_ = nullptr;
    }
    if (c_desc_ != nullptr) {
      cublasLtMatrixLayoutDestroy(c_desc_);
      c_desc_ = nullptr;
    }
    if (operation_ != nullptr) {
      cublasLtMatmulDescDestroy(operation_);
      operation_ = nullptr;
    }
    if (handle_ != nullptr) {
      cublasLtDestroy(handle_);
      handle_ = nullptr;
    }
  }

 private:
  cublasLtHandle_t handle_ = nullptr;
  cublasLtMatmulDesc_t operation_ = nullptr;
  cublasLtMatrixLayout_t a_desc_ = nullptr;
  cublasLtMatrixLayout_t b_desc_ = nullptr;
  cublasLtMatrixLayout_t c_desc_ = nullptr;
  cublasLtMatmulPreference_t preference_ = nullptr;
  cublasLtMatmulAlgo_t algo_{};
  void* workspace_ = nullptr;
  size_t workspace_bytes_ = 0;
  int algo_id_ = 0;
  int heuristic_count_ = 0;
  int m_ = 0;
  int n_ = 0;
  int k_ = 0;
  std::string expected_algo_id_;
};

// ---------------------------------------------------------------------------
// GEMM
// ---------------------------------------------------------------------------

class GemmWorkload final : public Workload {
 public:
  explicit GemmWorkload(const WorkloadParams& params) : params_(params) {}
  ~GemmWorkload() override { cleanup(); }

  void allocate() override {
    if (params_.m <= 0 || params_.n <= 0 || params_.k <= 0) {
      throw std::runtime_error("GEMM requires positive m,n,k");
    }
    const size_t a_elements = static_cast<size_t>(params_.m) * params_.k;
    const size_t b_elements = static_cast<size_t>(params_.k) * params_.n;
    const size_t c_elements = static_cast<size_t>(params_.m) * params_.n;
    check_cuda(cudaMalloc(&a_, a_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(A)");
    check_cuda(cudaMalloc(&b_, b_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(B)");
    check_cuda(cudaMalloc(&c_, c_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(C)");
    a_elements_ = a_elements;
    b_elements_ = b_elements;
    c_elements_ = c_elements;
    gemm_.configure(params_.m, params_.n, params_.k,
                    params_.expected_algo_id);
  }

  void initialize(cudaStream_t stream) override {
    fill_bf16(a_, a_elements_, params_.seed + 1, -0.5f, 0.5f, stream);
    fill_bf16(b_, b_elements_, params_.seed + 2, -0.5f, 0.5f, stream);
    check_cuda(cudaMemsetAsync(c_, 0, c_elements_ * sizeof(__nv_bfloat16),
                               stream),
               "cudaMemsetAsync(C)");
    check_cuda(cudaStreamSynchronize(stream), "cudaStreamSynchronize(gemm init)");
  }

  void warmup(cudaStream_t stream, int iterations) override {
    for (int i = 0; i < iterations; ++i) enqueue(stream);
  }

  void enqueue(cudaStream_t stream) override {
    gemm_.run(a_, b_, c_, 1.0f, 0.0f, stream);
  }

  void cleanup() override {
    if (a_ != nullptr) {
      cudaFree(a_);
      a_ = nullptr;
    }
    if (b_ != nullptr) {
      cudaFree(b_);
      b_ = nullptr;
    }
    if (c_ != nullptr) {
      cudaFree(c_);
      c_ = nullptr;
    }
    gemm_.destroy();
  }

  WorkloadInfo info() const override {
    WorkloadInfo out;
    out.type = "gemm";
    out.operator_class = "gemm";
    out.variant = params_.variant;
    out.description = "cuBLASLt row-major BF16 GEMM (FP32 compute)";
    out.bytes_allocated =
        (a_elements_ + b_elements_ + c_elements_) * sizeof(__nv_bfloat16) +
        gemm_.workspace_bytes();
    out.elements = c_elements_;
    std::ostringstream json;
    json << "{\n"
         << "  \"class\": \"gemm\",\n"
         << "  \"variant\": \"" << params_.variant << "\",\n"
         << "  \"implementation\": \"cublasLt\",\n"
         << "  \"library_version\": \"" << cublas_version_string()
         << "\",\n"
         << "  \"api\": \"cublasLtMatmul\",\n"
         << "  \"data_type\": \"bf16\",\n"
         << "  \"compute_type\": \"fp32\",\n"
         << "  \"layout\": \"row_major\",\n"
         << "  \"shape\": {\"m\": " << params_.m << ", \"n\": " << params_.n
         << ", \"k\": " << params_.k << "},\n"
         << "  \"algorithm\": {\"selection\": \"heuristic\", \"algo_id\": \""
         << gemm_.algo_id_text() << "\", \"heuristic_candidates\": "
         << gemm_.heuristic_count() << ", \"workspace_bytes\": "
         << gemm_.workspace_bytes() << "},\n"
         << "  \"analytical_flops\": "
         << (2.0 * params_.m * params_.n * params_.k) << ",\n"
         << "  \"allocation_bytes\": " << out.bytes_allocated << ",\n"
         << "  \"expected_kernel_stages\": [\"gemm\"]\n"
         << "}";
    out.operator_json = json.str();
    return out;
  }

  bool load_buffer(const std::string& name, const void* data, size_t bytes,
                   std::string* error) {
    void* destination = nullptr;
    size_t capacity = 0;
    if (name == "A") {
      destination = a_;
      capacity = a_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "B") {
      destination = b_;
      capacity = b_elements_ * sizeof(__nv_bfloat16);
    } else {
      *error = "unknown GEMM buffer: " + name;
      return false;
    }
    if (bytes != capacity) {
      *error = "GEMM buffer size mismatch for " + name;
      return false;
    }
    check_cuda(cudaMemcpy(destination, data, bytes, cudaMemcpyHostToDevice),
               "cudaMemcpy(GEMM input)");
    return true;
  }

  bool copy_buffer(const std::string& name, void* data, size_t bytes,
                   std::string* error) const {
    const void* source = nullptr;
    size_t available = 0;
    if (name == "C") {
      source = c_;
      available = c_elements_ * sizeof(__nv_bfloat16);
    } else {
      *error = "unknown GEMM output buffer: " + name;
      return false;
    }
    if (bytes != available) {
      *error = "GEMM copy size mismatch for " + name;
      return false;
    }
    check_cuda(cudaMemcpy(data, source, bytes, cudaMemcpyDeviceToHost),
               "cudaMemcpy(GEMM output)");
    return true;
  }

 private:
  WorkloadParams params_;
  __nv_bfloat16* a_ = nullptr;
  __nv_bfloat16* b_ = nullptr;
  __nv_bfloat16* c_ = nullptr;
  size_t a_elements_ = 0;
  size_t b_elements_ = 0;
  size_t c_elements_ = 0;
  LtGemm gemm_;
};

// ---------------------------------------------------------------------------
// Attention (unfused QK -> softmax -> PV)
// ---------------------------------------------------------------------------

class AttentionWorkload final : public Workload {
 public:
  explicit AttentionWorkload(const WorkloadParams& params) : params_(params) {}
  ~AttentionWorkload() override { cleanup(); }

  void allocate() override {
    if (params_.batch <= 0 || params_.heads <= 0 || params_.q_seq <= 0 ||
        params_.kv_seq <= 0 || params_.head_dim <= 0) {
      throw std::runtime_error("attention requires positive shape fields");
    }
    const size_t q_elements =
        static_cast<size_t>(params_.batch) * params_.heads * params_.q_seq *
        params_.head_dim;
    const size_t kv_elements =
        static_cast<size_t>(params_.batch) * params_.heads * params_.kv_seq *
        params_.head_dim;
    const size_t score_elements =
        static_cast<size_t>(params_.batch) * params_.heads * params_.q_seq *
        params_.kv_seq;
    q_elements_ = q_elements;
    kv_elements_ = kv_elements;
    score_elements_ = score_elements;
    check_cuda(cudaMalloc(&q_, q_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(Q)");
    check_cuda(cudaMalloc(&k_, kv_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(K)");
    check_cuda(cudaMalloc(&v_, kv_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(V)");
    check_cuda(cudaMalloc(&scores_, score_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(scores)");
    check_cuda(cudaMalloc(&out_, q_elements * sizeof(__nv_bfloat16)),
               "cudaMalloc(out)");
    if (params_.preserve_scores) {
      check_cuda(
          cudaMalloc(&probabilities_, score_elements * sizeof(__nv_bfloat16)),
          "cudaMalloc(probabilities)");
    }
    check_cublas(cublasCreate(&handle_), "cublasCreate");
    const float scale =
        1.0f / std::sqrt(static_cast<float>(params_.head_dim));
    params_.score_scale = static_cast<double>(scale);
  }

  void initialize(cudaStream_t stream) override {
    fill_bf16(q_, q_elements_, params_.seed + 1, -1.0f, 1.0f, stream);
    fill_bf16(k_, kv_elements_, params_.seed + 2, -1.0f, 1.0f, stream);
    fill_bf16(v_, kv_elements_, params_.seed + 3, -0.5f, 0.5f, stream);
    check_cuda(cudaStreamSynchronize(stream),
               "cudaStreamSynchronize(attention init)");
  }

  void warmup(cudaStream_t stream, int iterations) override {
    for (int i = 0; i < iterations; ++i) enqueue(stream);
  }

  void enqueue(cudaStream_t stream) override {
    // cublasGemmStridedBatchedEx has no per-call stream argument; the handle
    // stream must be bound explicitly. Cache it so the measured loop avoids a
    // per-iteration host call after the first warm-up launch.
    if (stream != bound_stream_) {
      check_cublas(cublasSetStream(handle_, stream), "cublasSetStream");
      bound_stream_ = stream;
    }
    const int batch_count = params_.batch * params_.heads;
    const float scale =
        1.0f / std::sqrt(static_cast<float>(params_.head_dim));
    const float one = 1.0f;
    const float zero = 0.0f;
    const long long q_stride =
        static_cast<long long>(params_.q_seq) * params_.head_dim;
    const long long kv_stride =
        static_cast<long long>(params_.kv_seq) * params_.head_dim;
    const long long score_stride =
        static_cast<long long>(params_.q_seq) * params_.kv_seq;

    // Row-major S[Sq,Sk] = Q[Sq,D] * K[Sk,D]^T is computed as column-major
    // S^T[Sk,Sq] = K[Sk,D] * Q^T[D,Sq].
    check_cublas(cublasGemmStridedBatchedEx(
                     handle_, CUBLAS_OP_T, CUBLAS_OP_N, params_.kv_seq,
                     params_.q_seq, params_.head_dim, &scale, k_,
                     CUDA_R_16BF, params_.head_dim, kv_stride, q_,
                     CUDA_R_16BF, params_.head_dim, q_stride, &zero,
                     scores_, CUDA_R_16BF, params_.kv_seq, score_stride,
                     batch_count, CUBLAS_COMPUTE_32F, CUBLAS_GEMM_DEFAULT),
                 "cublasGemmStridedBatchedEx(QK)");

    const int rows = batch_count * params_.q_seq;
    bubblescope_attention_softmax_kernel<<<rows, 256, 0, stream>>>(
        scores_, params_.preserve_scores ? probabilities_ : nullptr, rows,
        params_.q_seq, params_.kv_seq, params_.causal ? 1 : 0);
    check_cuda(cudaGetLastError(), "attention softmax launch");

    // Row-major O[Sq,D] = P[Sq,Sk] * V[Sk,D] is computed as column-major
    // O^T[D,Sq] = V^T[D,Sk] * P^T[Sk,Sq].
    const __nv_bfloat16* p =
        params_.preserve_scores ? probabilities_ : scores_;
    check_cublas(cublasGemmStridedBatchedEx(
                     handle_, CUBLAS_OP_N, CUBLAS_OP_N, params_.head_dim,
                     params_.q_seq, params_.kv_seq, &one, v_, CUDA_R_16BF,
                     params_.head_dim, kv_stride, p, CUDA_R_16BF,
                     params_.kv_seq, score_stride, &zero, out_,
                     CUDA_R_16BF, params_.head_dim, q_stride, batch_count,
                     CUBLAS_COMPUTE_32F, CUBLAS_GEMM_DEFAULT),
                 "cublasGemmStridedBatchedEx(PV)");
  }

  void cleanup() override {
    for (void** pointer : {reinterpret_cast<void**>(&q_),
                           reinterpret_cast<void**>(&k_),
                           reinterpret_cast<void**>(&v_),
                           reinterpret_cast<void**>(&scores_),
                           reinterpret_cast<void**>(&probabilities_),
                           reinterpret_cast<void**>(&out_)}) {
      if (*pointer != nullptr) {
        cudaFree(*pointer);
        *pointer = nullptr;
      }
    }
    if (handle_ != nullptr) {
      cublasDestroy(handle_);
      handle_ = nullptr;
      bound_stream_ = nullptr;
    }
  }

  WorkloadInfo info() const override {
    WorkloadInfo out;
    out.type = "attention";
    out.operator_class = "attention";
    out.variant = params_.variant;
    out.description =
        "unfused cuBLAS attention: QK^T/sqrt(D), custom FP32 softmax, PV";
    out.blocks = 1;
    out.threads = 256;
    out.bytes_allocated =
        (2 * q_elements_ + 2 * kv_elements_ + score_elements_ +
         (params_.preserve_scores ? score_elements_ : 0)) *
        sizeof(__nv_bfloat16);
    out.elements = q_elements_;
    const double flops =
        2.0 * params_.batch * params_.heads *
        (static_cast<double>(params_.q_seq) * params_.kv_seq *
             params_.head_dim +
         static_cast<double>(params_.q_seq) * params_.kv_seq *
             params_.head_dim);
    std::ostringstream json;
    json << "{\n"
         << "  \"class\": \"attention\",\n"
         << "  \"variant\": \"" << params_.variant << "\",\n"
         << "  \"implementation\": \"cublas_batched_unfused\",\n"
         << "  \"library_version\": \"" << cublas_version_string()
         << "\",\n"
         << "  \"api\": \"cublasGemmStridedBatchedEx\",\n"
         << "  \"data_type\": \"bf16\",\n"
         << "  \"compute_type\": \"fp32\",\n"
         << "  \"layout\": \"row_major\",\n"
         << "  \"shape\": {\"batch\": " << params_.batch
         << ", \"heads\": " << params_.heads
         << ", \"q_seq\": " << params_.q_seq
         << ", \"kv_seq\": " << params_.kv_seq
         << ", \"head_dim\": " << params_.head_dim << "},\n"
         << "  \"identity\": {\"formula\": \"softmax(Q*K^T/sqrt(D))*V\", "
         << "\"score_scale\": " << std::setprecision(17)
         << params_.score_scale
         << ", \"score_scale_hex\": \""
         << float_hex_string(static_cast<float>(params_.score_scale))
         << "\", \"scale_stage\": \"qk_gemm_alpha\", "
         << "\"scale_dtype\": \"fp32\", "
         << "\"causal\": " << (params_.causal ? "true" : "false") << "},\n"
         << "  \"softmax\": \"custom_cuda_rowwise_fp32\",\n"
         << "  \"analytical_flops\": " << flops << ",\n"
         << "  \"allocation_bytes\": " << out.bytes_allocated << ",\n"
         << "  \"expected_kernel_stages\": [\"qk_gemm\", \"softmax\", "
            "\"pv_gemm\"]\n"
         << "}";
    out.operator_json = json.str();
    return out;
  }

  bool load_buffer(const std::string& name, const void* data, size_t bytes,
                   std::string* error) {
    void* destination = nullptr;
    size_t capacity = 0;
    if (name == "Q") {
      destination = q_;
      capacity = q_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "K") {
      destination = k_;
      capacity = kv_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "V") {
      destination = v_;
      capacity = kv_elements_ * sizeof(__nv_bfloat16);
    } else {
      *error = "unknown attention input buffer: " + name;
      return false;
    }
    if (bytes != capacity) {
      *error = "attention buffer size mismatch for " + name;
      return false;
    }
    check_cuda(cudaMemcpy(destination, data, bytes, cudaMemcpyHostToDevice),
               "cudaMemcpy(attention input)");
    return true;
  }

  bool copy_buffer(const std::string& name, void* data, size_t bytes,
                   std::string* error) const {
    const void* source = nullptr;
    size_t available = 0;
    if (name == "O") {
      source = out_;
      available = q_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "S") {
      source = scores_;
      available = score_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "P") {
      source = params_.preserve_scores ? probabilities_ : scores_;
      available = score_elements_ * sizeof(__nv_bfloat16);
    } else {
      *error = "unknown attention output buffer: " + name;
      return false;
    }
    if (bytes != available) {
      *error = "attention copy size mismatch for " + name;
      return false;
    }
    check_cuda(cudaMemcpy(data, source, bytes, cudaMemcpyDeviceToHost),
               "cudaMemcpy(attention output)");
    return true;
  }

 private:
  WorkloadParams params_;
  cublasHandle_t handle_ = nullptr;
  cudaStream_t bound_stream_ = nullptr;
  __nv_bfloat16* q_ = nullptr;
  __nv_bfloat16* k_ = nullptr;
  __nv_bfloat16* v_ = nullptr;
  __nv_bfloat16* scores_ = nullptr;
  __nv_bfloat16* probabilities_ = nullptr;
  __nv_bfloat16* out_ = nullptr;
  size_t q_elements_ = 0;
  size_t kv_elements_ = 0;
  size_t score_elements_ = 0;
};

// ---------------------------------------------------------------------------
// MLP (up GEMM -> SiLU -> down GEMM)
// ---------------------------------------------------------------------------

class MlpWorkload final : public Workload {
 public:
  explicit MlpWorkload(const WorkloadParams& params) : params_(params) {}
  ~MlpWorkload() override { cleanup(); }

  void allocate() override {
    if (params_.tokens <= 0 || params_.hidden <= 0 ||
        params_.intermediate <= 0) {
      throw std::runtime_error("MLP requires positive tokens,hidden,intermediate");
    }
    input_elements_ =
        static_cast<size_t>(params_.tokens) * params_.hidden;
    up_weight_elements_ =
        static_cast<size_t>(params_.hidden) * params_.intermediate;
    activation_elements_ =
        static_cast<size_t>(params_.tokens) * params_.intermediate;
    down_weight_elements_ =
        static_cast<size_t>(params_.intermediate) * params_.hidden;
    output_elements_ =
        static_cast<size_t>(params_.tokens) * params_.hidden;
    check_cuda(cudaMalloc(&input_, input_elements_ * sizeof(__nv_bfloat16)),
               "cudaMalloc(MLP input)");
    check_cuda(cudaMalloc(&up_weight_,
                          up_weight_elements_ * sizeof(__nv_bfloat16)),
               "cudaMalloc(MLP up weight)");
    check_cuda(cudaMalloc(&activation_,
                          activation_elements_ * sizeof(__nv_bfloat16)),
               "cudaMalloc(MLP activation)");
    check_cuda(cudaMalloc(&down_weight_,
                          down_weight_elements_ * sizeof(__nv_bfloat16)),
               "cudaMalloc(MLP down weight)");
    check_cuda(cudaMalloc(&output_, output_elements_ * sizeof(__nv_bfloat16)),
               "cudaMalloc(MLP output)");
    up_.configure(params_.tokens, params_.intermediate, params_.hidden,
                  params_.expected_algo_id);
    down_.configure(params_.tokens, params_.hidden, params_.intermediate,
                    params_.expected_algo_id);
  }

  void initialize(cudaStream_t stream) override {
    fill_bf16(input_, input_elements_, params_.seed + 1, -0.5f, 0.5f, stream);
    fill_bf16(up_weight_, up_weight_elements_, params_.seed + 2, -0.5f, 0.5f,
              stream);
    fill_bf16(down_weight_, down_weight_elements_, params_.seed + 3, -0.5f,
              0.5f, stream);
    check_cuda(cudaStreamSynchronize(stream), "cudaStreamSynchronize(MLP init)");
  }

  void warmup(cudaStream_t stream, int iterations) override {
    for (int i = 0; i < iterations; ++i) enqueue(stream);
  }

  void enqueue(cudaStream_t stream) override {
    up_.run(input_, up_weight_, activation_, 1.0f, 0.0f, stream);
    const int threads = 256;
    const size_t blocks = (activation_elements_ + threads - 1) / threads;
    bubblescope_silu_kernel<<<static_cast<unsigned int>(blocks), threads, 0,
                                stream>>>(activation_, activation_,
                                          activation_elements_);
    check_cuda(cudaGetLastError(), "SiLU launch");
    down_.run(activation_, down_weight_, output_, 1.0f, 0.0f, stream);
  }

  void cleanup() override {
    for (void** pointer : {reinterpret_cast<void**>(&input_),
                           reinterpret_cast<void**>(&up_weight_),
                           reinterpret_cast<void**>(&activation_),
                           reinterpret_cast<void**>(&down_weight_),
                           reinterpret_cast<void**>(&output_)}) {
      if (*pointer != nullptr) {
        cudaFree(*pointer);
        *pointer = nullptr;
      }
    }
    up_.destroy();
    down_.destroy();
  }

  WorkloadInfo info() const override {
    WorkloadInfo out;
    out.type = "mlp";
    out.operator_class = "mlp";
    out.variant = params_.variant;
    out.description = "two-GEMM MLP module with custom FP32 SiLU";
    out.blocks = 1;
    out.threads = 256;
    out.bytes_allocated =
        (input_elements_ + up_weight_elements_ + activation_elements_ +
         down_weight_elements_ + output_elements_) *
            sizeof(__nv_bfloat16) +
        up_.workspace_bytes() + down_.workspace_bytes();
    out.elements = output_elements_;
    const double flops =
        2.0 * params_.tokens *
        (static_cast<double>(params_.hidden) * params_.intermediate +
         static_cast<double>(params_.intermediate) * params_.hidden);
    std::ostringstream json;
    json << "{\n"
         << "  \"class\": \"mlp\",\n"
         << "  \"variant\": \"" << params_.variant << "\",\n"
         << "  \"implementation\": \"cublasLt+elementwise\",\n"
         << "  \"library_version\": \"" << cublas_version_string()
         << "\",\n"
         << "  \"api\": \"cublasLtMatmul+custom_silu\",\n"
         << "  \"data_type\": \"bf16\",\n"
         << "  \"compute_type\": \"fp32\",\n"
         << "  \"layout\": \"row_major\",\n"
         << "  \"shape\": {\"tokens\": " << params_.tokens
         << ", \"hidden\": " << params_.hidden
         << ", \"intermediate\": " << params_.intermediate << "},\n"
         << "  \"activation\": \"silu\",\n"
         << "  \"bias\": false,\n"
         << "  \"algorithm\": {\"up_algo_id\": \"" << up_.algo_id_text()
         << "\", \"down_algo_id\": \"" << down_.algo_id_text()
         << "\", \"up_workspace_bytes\": " << up_.workspace_bytes()
         << ", \"down_workspace_bytes\": " << down_.workspace_bytes()
         << "},\n"
         << "  \"analytical_flops\": " << flops << ",\n"
         << "  \"allocation_bytes\": " << out.bytes_allocated << ",\n"
         << "  \"expected_kernel_stages\": [\"up_gemm\", \"silu\", "
            "\"down_gemm\"]\n"
         << "}";
    out.operator_json = json.str();
    return out;
  }

  bool load_buffer(const std::string& name, const void* data, size_t bytes,
                   std::string* error) {
    void* destination = nullptr;
    size_t capacity = 0;
    if (name == "input") {
      destination = input_;
      capacity = input_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "W_up") {
      destination = up_weight_;
      capacity = up_weight_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "W_down") {
      destination = down_weight_;
      capacity = down_weight_elements_ * sizeof(__nv_bfloat16);
    } else {
      *error = "unknown MLP input buffer: " + name;
      return false;
    }
    if (bytes != capacity) {
      *error = "MLP buffer size mismatch for " + name;
      return false;
    }
    check_cuda(cudaMemcpy(destination, data, bytes, cudaMemcpyHostToDevice),
               "cudaMemcpy(MLP input)");
    return true;
  }

  bool copy_buffer(const std::string& name, void* data, size_t bytes,
                   std::string* error) const {
    const void* source = nullptr;
    size_t available = 0;
    if (name == "out") {
      source = output_;
      available = output_elements_ * sizeof(__nv_bfloat16);
    } else if (name == "act") {
      source = activation_;
      available = activation_elements_ * sizeof(__nv_bfloat16);
    } else {
      *error = "unknown MLP output buffer: " + name;
      return false;
    }
    if (bytes != available) {
      *error = "MLP copy size mismatch for " + name;
      return false;
    }
    check_cuda(cudaMemcpy(data, source, bytes, cudaMemcpyDeviceToHost),
               "cudaMemcpy(MLP output)");
    return true;
  }

 private:
  WorkloadParams params_;
  __nv_bfloat16* input_ = nullptr;
  __nv_bfloat16* up_weight_ = nullptr;
  __nv_bfloat16* activation_ = nullptr;
  __nv_bfloat16* down_weight_ = nullptr;
  __nv_bfloat16* output_ = nullptr;
  size_t input_elements_ = 0;
  size_t up_weight_elements_ = 0;
  size_t activation_elements_ = 0;
  size_t down_weight_elements_ = 0;
  size_t output_elements_ = 0;
  LtGemm up_;
  LtGemm down_;
};

// ---------------------------------------------------------------------------
// Deterministic correctness contract (design section 5.5)
// ---------------------------------------------------------------------------

struct Tolerance {
  double atol;
  double rtol;
};

struct ErrorStats {
  double max_abs = 0.0;
  double max_rel = 0.0;
  double max_normalized = 0.0;
  uint64_t violations = 0;
  uint64_t nonfinite = 0;
  uint64_t elements = 0;
};

ErrorStats compare_bf16(const std::vector<uint16_t>& actual,
                        const std::vector<uint16_t>& reference,
                        Tolerance tolerance, const char* label) {
  ErrorStats stats;
  stats.elements = std::min(actual.size(), reference.size());
  if (actual.size() != reference.size()) {
    stats.violations = 1;
    std::fprintf(stderr, "%s: size mismatch %zu vs %zu\n", label,
                 actual.size(), reference.size());
    return stats;
  }
  int printed = 0;
  for (size_t i = 0; i < actual.size(); ++i) {
    const float a = bf16_bits_to_float(actual[i]);
    const float r = bf16_bits_to_float(reference[i]);
    if (!std::isfinite(a) || !std::isfinite(r)) {
      ++stats.nonfinite;
      ++stats.violations;
      if (printed++ < 10) {
        std::fprintf(stderr, "%s[%zu]: nonfinite actual=%g ref=%g\n", label,
                     i, a, r);
      }
      continue;
    }
    const double absolute = std::fabs(static_cast<double>(a) - r);
    const double relative =
        r == 0.0f ? absolute
                  : absolute / std::fabs(static_cast<double>(r));
    const double denominator =
        tolerance.atol + tolerance.rtol * std::fabs(static_cast<double>(r));
    const double normalized = denominator > 0.0 ? absolute / denominator : 0.0;
    stats.max_abs = std::max(stats.max_abs, absolute);
    stats.max_rel = std::max(stats.max_rel, relative);
    stats.max_normalized = std::max(stats.max_normalized, normalized);
    if (absolute > denominator) {
      ++stats.violations;
      if (printed++ < 10) {
        std::fprintf(stderr,
                     "%s[%zu]: |a-r|=%g > atol+rtol*|r|=%g (a=%g r=%g)\n",
                     label, i, absolute, denominator, a, r);
      }
    }
  }
  return stats;
}

uint32_t lcg_next(uint32_t* state) {
  *state = 1664525u * (*state) + 1013904223u;
  return *state;
}

std::vector<float> lcg_values(size_t count, uint32_t seed, float low,
                              float high) {
  std::vector<float> values(count);
  uint32_t state = seed;
  for (size_t i = 0; i < count; ++i) {
    const float u =
        static_cast<float>(lcg_next(&state) >> 8) * (1.0f / 16777216.0f);
    values[i] = low + (high - low) * u;
  }
  return values;
}

std::vector<uint16_t> round_bf16(const std::vector<float>& values) {
  std::vector<uint16_t> out(values.size());
  for (size_t i = 0; i < values.size(); ++i) {
    out[i] = float_to_bf16_bits(values[i]);
  }
  return out;
}

struct CaseMeasurement {
  std::string id;
  bool passed = false;
  bool deterministic = false;
  std::string reason;
  std::vector<std::pair<std::string, ErrorStats>> checks;
  std::vector<double> row_sum_errors;
};

template <typename WorkloadT>
std::vector<uint16_t> copy_bf16_buffer(const std::string& name,
                                       const WorkloadT& workload,
                                       size_t elements) {
  std::vector<uint16_t> data(elements);
  std::string error;
  if (!workload.copy_buffer(name, data.data(),
                            elements * sizeof(uint16_t), &error)) {
    throw std::runtime_error(error);
  }
  return data;
}

template <typename WorkloadT>
void load_bf16_buffer(const std::string& name, WorkloadT* workload,
                      const std::vector<uint16_t>& data) {
  std::string error;
  if (!workload->load_buffer(name, data.data(),
                             data.size() * sizeof(uint16_t), &error)) {
    throw std::runtime_error(error);
  }
}

CaseMeasurement run_gemm_case(const std::string& id, int m, int n, int k) {
  CaseMeasurement result;
  result.id = id;
  WorkloadParams params;
  params.type = "gemm";
  params.data_type = "bf16";
  params.m = m;
  params.n = n;
  params.k = k;
  params.variant = id;
  GemmWorkload workload(params);
  workload.allocate();

  const auto a_f = lcg_values(static_cast<size_t>(m) * k, 1234 + 7919 * 0,
                              -0.5f, 0.5f);
  const auto b_f = lcg_values(static_cast<size_t>(k) * n, 1234 + 7919 * 1,
                              -0.5f, 0.5f);
  const auto a = round_bf16(a_f);
  const auto b = round_bf16(b_f);
  load_bf16_buffer("A", &workload, a);
  load_bf16_buffer("B", &workload, b);

  std::vector<uint16_t> previous;
  bool first = true;
  for (int repeat = 0; repeat < 3; ++repeat) {
    workload.enqueue(nullptr);
    check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(gemm test)");
    auto actual = copy_bf16_buffer("C", workload,
                                   static_cast<size_t>(m) * n);
    if (first) {
      previous = actual;
      first = false;
    } else if (actual != previous) {
      result.deterministic = false;
      result.reason = "nondeterministic_reduction";
    }
  }
  if (!result.reason.empty()) return result;
  result.deterministic = true;

  std::vector<uint16_t> actual = previous;
  std::vector<uint16_t> reference(static_cast<size_t>(m) * n);
  for (int i = 0; i < m; ++i) {
    for (int j = 0; j < n; ++j) {
      float sum = 0.0f;
      for (int kk = 0; kk < k; ++kk) {
        sum += bf16_bits_to_float(a[static_cast<size_t>(i) * k + kk]) *
               bf16_bits_to_float(b[static_cast<size_t>(kk) * n + j]);
      }
      reference[static_cast<size_t>(i) * n + j] = float_to_bf16_bits(sum);
    }
  }
  const ErrorStats stats =
      compare_bf16(actual, reference, Tolerance{1.0e-2, 2.0e-2}, id.c_str());
  result.checks.emplace_back("output", stats);
  result.passed = stats.violations == 0;
  if (!result.passed) result.reason = "tolerance_or_finite_failure";
  return result;
}

CaseMeasurement run_attention_case(const std::string& id, int batch, int heads,
                                   int q_seq, int kv_seq, int head_dim,
                                   bool causal) {
  CaseMeasurement result;
  result.id = id;
  WorkloadParams params;
  params.type = "attention";
  params.data_type = "bf16";
  params.variant = id;
  params.batch = batch;
  params.heads = heads;
  params.q_seq = q_seq;
  params.kv_seq = kv_seq;
  params.head_dim = head_dim;
  params.causal = causal;
  params.preserve_scores = true;
  AttentionWorkload workload(params);
  workload.allocate();

  const size_t q_elements =
      static_cast<size_t>(batch) * heads * q_seq * head_dim;
  const size_t kv_elements =
      static_cast<size_t>(batch) * heads * kv_seq * head_dim;
  const size_t score_elements =
      static_cast<size_t>(batch) * heads * q_seq * kv_seq;
  const auto q = round_bf16(lcg_values(q_elements, 1234 + 7919 * 0,
                                       -1.0f, 1.0f));
  const auto k = round_bf16(lcg_values(kv_elements, 1234 + 7919 * 1,
                                       -1.0f, 1.0f));
  const auto v = round_bf16(lcg_values(kv_elements, 1234 + 7919 * 2,
                                       -0.5f, 0.5f));
  load_bf16_buffer("Q", &workload, q);
  load_bf16_buffer("K", &workload, k);
  load_bf16_buffer("V", &workload, v);

  std::vector<uint16_t> previous_output;
  std::vector<uint16_t> previous_scores;
  std::vector<uint16_t> previous_probabilities;
  bool first = true;
  for (int repeat = 0; repeat < 3; ++repeat) {
    workload.enqueue(nullptr);
    check_cuda(cudaDeviceSynchronize(),
               "cudaDeviceSynchronize(attention test)");
    auto output = copy_bf16_buffer("O", workload, q_elements);
    auto scores = copy_bf16_buffer("S", workload, score_elements);
    auto probabilities = copy_bf16_buffer("P", workload, score_elements);
    if (first) {
      previous_output = output;
      previous_scores = scores;
      previous_probabilities = probabilities;
      first = false;
    } else if (output != previous_output || scores != previous_scores ||
               probabilities != previous_probabilities) {
      result.deterministic = false;
      result.reason = "nondeterministic_reduction";
    }
  }
  if (!result.reason.empty()) return result;
  result.deterministic = true;

  std::vector<uint16_t> reference_scores(score_elements);
  std::vector<uint16_t> reference_probabilities(score_elements);
  std::vector<uint16_t> reference_output(q_elements);
  const float scale = 1.0f / std::sqrt(static_cast<float>(head_dim));
  double worst_row_sum = 0.0;
  for (int b = 0; b < batch; ++b) {
    for (int h = 0; h < heads; ++h) {
      const size_t q_base =
          (static_cast<size_t>(b) * heads + h) * q_seq * head_dim;
      const size_t k_base =
          (static_cast<size_t>(b) * heads + h) * kv_seq * head_dim;
      const size_t s_base =
          (static_cast<size_t>(b) * heads + h) * q_seq * kv_seq;
      for (int i = 0; i < q_seq; ++i) {
        std::vector<float> row(kv_seq);
        float maximum = -INFINITY;
        for (int j = 0; j < kv_seq; ++j) {
          float sum = 0.0f;
          for (int d = 0; d < head_dim; ++d) {
            sum += bf16_bits_to_float(
                       q[q_base + static_cast<size_t>(i) * head_dim + d]) *
                   bf16_bits_to_float(
                       k[k_base + static_cast<size_t>(j) * head_dim + d]);
          }
          const float scaled = sum * scale;
          const uint16_t rounded = float_to_bf16_bits(scaled);
          reference_scores[s_base + static_cast<size_t>(i) * kv_seq + j] =
              rounded;
          row[j] = bf16_bits_to_float(rounded);
          const bool masked =
              causal && j > i + (kv_seq - q_seq);
          if (masked) row[j] = -INFINITY;
          maximum = std::max(maximum, row[j]);
        }
        float denominator = 0.0f;
        for (int j = 0; j < kv_seq; ++j) {
          denominator += row[j] == -INFINITY ? 0.0f : std::exp(row[j] - maximum);
        }
        double row_sum = 0.0;
        for (int j = 0; j < kv_seq; ++j) {
          float probability =
              row[j] == -INFINITY ? 0.0f : std::exp(row[j] - maximum) / denominator;
          const uint16_t rounded = float_to_bf16_bits(probability);
          reference_probabilities[s_base +
                                  static_cast<size_t>(i) * kv_seq + j] =
              rounded;
          row_sum += bf16_bits_to_float(rounded);
        }
        worst_row_sum = std::max(worst_row_sum, std::fabs(row_sum - 1.0));
        for (int d = 0; d < head_dim; ++d) {
          float sum = 0.0f;
          for (int j = 0; j < kv_seq; ++j) {
            sum += bf16_bits_to_float(
                       reference_probabilities[s_base +
                                               static_cast<size_t>(i) * kv_seq +
                                               j]) *
                   bf16_bits_to_float(
                       v[k_base + static_cast<size_t>(j) * head_dim + d]);
          }
          reference_output[q_base + static_cast<size_t>(i) * head_dim + d] =
              float_to_bf16_bits(sum);
        }
      }
    }
  }

  const auto actual_scores = previous_scores;
  const auto actual_probabilities = previous_probabilities;
  const auto actual_output = previous_output;
  result.checks.emplace_back(
      "scores", compare_bf16(actual_scores, reference_scores,
                             Tolerance{1.0e-2, 2.0e-2}, "scores"));
  result.checks.emplace_back(
      "probabilities",
      compare_bf16(actual_probabilities, reference_probabilities,
                   Tolerance{1.0e-3, 1.0e-2}, "probabilities"));
  result.checks.emplace_back(
      "output", compare_bf16(actual_output, reference_output,
                             Tolerance{5.0e-3, 2.0e-2}, "output"));
  result.row_sum_errors.push_back(worst_row_sum);
  bool passed = worst_row_sum <= 2.0e-2;
  for (const auto& check : result.checks) {
    if (check.second.violations != 0) passed = false;
  }
  result.passed = passed;
  if (!result.passed) result.reason = "tolerance_or_row_sum_failure";
  return result;
}

CaseMeasurement run_mlp_case(const std::string& id, int tokens, int hidden,
                             int intermediate) {
  CaseMeasurement result;
  result.id = id;
  WorkloadParams params;
  params.type = "mlp";
  params.data_type = "bf16";
  params.variant = id;
  params.tokens = tokens;
  params.hidden = hidden;
  params.intermediate = intermediate;
  MlpWorkload workload(params);
  workload.allocate();

  const size_t input_elements = static_cast<size_t>(tokens) * hidden;
  const size_t up_elements = static_cast<size_t>(hidden) * intermediate;
  const size_t activation_elements =
      static_cast<size_t>(tokens) * intermediate;
  const size_t down_elements = static_cast<size_t>(intermediate) * hidden;
  const size_t output_elements = static_cast<size_t>(tokens) * hidden;
  const auto input = round_bf16(
      lcg_values(input_elements, 1234 + 7919 * 0, -0.5f, 0.5f));
  const auto up = round_bf16(
      lcg_values(up_elements, 1234 + 7919 * 1, -0.5f, 0.5f));
  const auto down = round_bf16(
      lcg_values(down_elements, 1234 + 7919 * 2, -0.5f, 0.5f));
  load_bf16_buffer("input", &workload, input);
  load_bf16_buffer("W_up", &workload, up);
  load_bf16_buffer("W_down", &workload, down);

  std::vector<uint16_t> previous_output;
  std::vector<uint16_t> previous_activation;
  bool first = true;
  for (int repeat = 0; repeat < 3; ++repeat) {
    workload.enqueue(nullptr);
    check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(MLP test)");
    auto output = copy_bf16_buffer("out", workload, output_elements);
    auto activation = copy_bf16_buffer("act", workload, activation_elements);
    if (first) {
      previous_output = output;
      previous_activation = activation;
      first = false;
    } else if (output != previous_output ||
               activation != previous_activation) {
      result.deterministic = false;
      result.reason = "nondeterministic_reduction";
    }
  }
  if (!result.reason.empty()) return result;
  result.deterministic = true;

  std::vector<uint16_t> reference_activation(activation_elements);
  std::vector<uint16_t> reference_output(output_elements);
  for (int i = 0; i < tokens; ++i) {
    for (int j = 0; j < intermediate; ++j) {
      float sum = 0.0f;
      for (int h = 0; h < hidden; ++h) {
        sum += bf16_bits_to_float(
                   input[static_cast<size_t>(i) * hidden + h]) *
               bf16_bits_to_float(
                   up[static_cast<size_t>(h) * intermediate + j]);
      }
      const float rounded_up = bf16_bits_to_float(float_to_bf16_bits(sum));
      const float silu = rounded_up / (1.0f + std::exp(-rounded_up));
      reference_activation[static_cast<size_t>(i) * intermediate + j] =
          float_to_bf16_bits(silu);
    }
  }
  for (int i = 0; i < tokens; ++i) {
    for (int h = 0; h < hidden; ++h) {
      float sum = 0.0f;
      for (int j = 0; j < intermediate; ++j) {
        sum += bf16_bits_to_float(
                   reference_activation[static_cast<size_t>(i) *
                                            intermediate +
                                        j]) *
               bf16_bits_to_float(
                   down[static_cast<size_t>(j) * hidden + h]);
      }
      reference_output[static_cast<size_t>(i) * hidden + h] =
          float_to_bf16_bits(sum);
    }
  }

  result.checks.emplace_back(
      "activation",
      compare_bf16(previous_activation, reference_activation,
                   Tolerance{5.0e-3, 1.0e-2}, "activation"));
  result.checks.emplace_back(
      "output", compare_bf16(previous_output, reference_output,
                             Tolerance{2.0e-2, 2.0e-2}, "output"));
  result.passed = true;
  for (const auto& check : result.checks) {
    if (check.second.violations != 0) result.passed = false;
  }
  if (!result.passed) result.reason = "tolerance_or_finite_failure";
  return result;
}

std::string json_escape(const std::string& text) {
  std::string out;
  for (char c : text) {
    if (c == '"') out += "\\\"";
    else if (c == '\\') out += "\\\\";
    else if (c == '\n') out += "\\n";
    else out += c;
  }
  return out;
}

std::string timestamp_utc() {
  const std::time_t now = std::time(nullptr);
  std::tm tm{};
  gmtime_r(&now, &tm);
  char buffer[32];
  std::strftime(buffer, sizeof(buffer), "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buffer;
}

}  // namespace

std::unique_ptr<Workload> create_operator_workload(const WorkloadParams& params,
                                                   std::string* error) {
  if (params.data_type != "bf16") {
    if (error != nullptr) *error = "operator workload.data_type must be bf16";
    return nullptr;
  }
  if (!params.implementation.empty() && params.implementation != "cublasLt" &&
      params.implementation != "cublas_batched_unfused" &&
      params.implementation != "cublasLt+elementwise") {
    if (error != nullptr) {
      *error = "unsupported operator implementation: " + params.implementation;
    }
    return nullptr;
  }
  if (params.layout != "row_major") {
    if (error != nullptr) *error = "operator layout must be row_major";
    return nullptr;
  }
  if (!params.compute_type.empty() && params.compute_type != "fp32") {
    if (error != nullptr) *error = "operator compute_type must be fp32";
    return nullptr;
  }
  if (params.type == "gemm") {
    if (params.m <= 0 || params.n <= 0 || params.k <= 0) {
      if (error != nullptr) *error = "gemm requires positive m,n,k";
      return nullptr;
    }
    return std::make_unique<GemmWorkload>(params);
  }
  if (params.type == "attention") {
    if (params.batch <= 0 || params.heads <= 0 || params.q_seq <= 0 ||
        params.kv_seq <= 0 || params.head_dim <= 0) {
      if (error != nullptr) {
        *error = "attention requires positive batch,heads,q_seq,kv_seq,head_dim";
      }
      return nullptr;
    }
    if (params.softmax != "custom_cuda_rowwise_fp32") {
      if (error != nullptr) {
        *error = "attention requires custom_cuda_rowwise_fp32 softmax";
      }
      return nullptr;
    }
    return std::make_unique<AttentionWorkload>(params);
  }
  if (params.type == "mlp") {
    if (params.tokens <= 0 || params.hidden <= 0 ||
        params.intermediate <= 0) {
      if (error != nullptr) {
        *error = "mlp requires positive tokens,hidden,intermediate";
      }
      return nullptr;
    }
    if (params.activation != "silu") {
      if (error != nullptr) *error = "mlp activation must be silu";
      return nullptr;
    }
    return std::make_unique<MlpWorkload>(params);
  }
  if (error != nullptr) *error = "unknown operator workload.type: " + params.type;
  return nullptr;
}

int run_operator_correctness(const std::string& json_path, std::string* error) {
  try {
    std::vector<CaseMeasurement> cases;
    cases.push_back(run_gemm_case("gemm_aligned", 128, 128, 128));
    cases.push_back(run_gemm_case("gemm_tail", 257, 129, 65));
    cases.push_back(run_attention_case("attn_prefill", 1, 2, 32, 32, 16,
                                       false));
    cases.push_back(run_attention_case("attn_decode", 3, 2, 1, 37, 16, false));
    cases.push_back(run_attention_case("attn_causal", 1, 2, 32, 32, 16, true));
    cases.push_back(run_mlp_case("mlp_prefill", 8, 32, 64));
    cases.push_back(run_mlp_case("mlp_decode", 1, 17, 33));

    bool all_passed = true;
    for (const CaseMeasurement& item : cases) {
      if (!item.passed) all_passed = false;
    }
    const std::filesystem::path path(json_path);
    if (path.has_parent_path()) {
      std::filesystem::create_directories(path.parent_path());
    }
    std::ofstream out(json_path, std::ios::out | std::ios::trunc);
    if (!out) throw std::runtime_error("cannot write " + json_path);
    out << "{\n";
    out << "  \"schema\": \"bubblescope.operator_correctness.v1\",\n";
    out << "  \"timestamp_utc\": \"" << timestamp_utc() << "\",\n";
    out << "  \"cublas_version\": \"" << cublas_version_string() << "\",\n";
    out << "  \"overall\": \"" << (all_passed ? "PASS" : "FAIL") << "\",\n";
    out << "  \"exit_code\": " << (all_passed ? 0 : 1) << ",\n";
    out << "  \"cases\": [\n";
    for (size_t i = 0; i < cases.size(); ++i) {
      const CaseMeasurement& item = cases[i];
      out << "    {\"id\": \"" << item.id << "\", \"status\": \""
          << (item.passed ? "PASS" : "FAIL")
          << "\", \"deterministic\": "
          << (item.deterministic ? "true" : "false")
          << ", \"reason\": \"" << json_escape(item.reason)
          << "\", \"checks\": {";
      for (size_t j = 0; j < item.checks.size(); ++j) {
        if (j != 0) out << ", ";
        const ErrorStats& stats = item.checks[j].second;
        out << "\"" << item.checks[j].first << "\": {\"max_abs\": "
            << stats.max_abs << ", \"max_rel\": " << stats.max_rel
            << ", \"max_normalized\": " << stats.max_normalized
            << ", \"violations\": " << stats.violations
            << ", \"nonfinite\": " << stats.nonfinite << "}";
      }
      out << "}, \"row_sum_max_error\": ";
      if (item.row_sum_errors.empty()) out << "null";
      else out << item.row_sum_errors.front();
      out << "}" << (i + 1 == cases.size() ? "\n" : ",\n");
    }
    out << "  ]\n";
    out << "}\n";
    out.flush();
    if (!out) throw std::runtime_error("failed to write correctness.json");
    return all_passed ? 0 : 1;
  } catch (const std::exception& exception) {
    if (error != nullptr) *error = exception.what();
    return 2;
  }
}

}  // namespace phase1
}  // namespace bubblescope
