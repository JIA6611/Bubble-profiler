// BubbleScope Phase 1 - configuration-driven benchmark runner.
//
// Flow:
//   parse config -> CUDA init -> allocate -> initialize -> warmup
//   -> enable Activity -> post-enable warmup -> calibrate -> initialize PM
//   -> flush warmup Activity -> measurement (PM start, enqueue loop, sync)
//   -> PM stop/decode -> flush/disable Activity -> write outputs -> cleanup
//
// The measured enqueue loop contains no allocation, synchronization, or I/O.
// Phase boundaries use CLOCK_REALTIME; Activity timestamps are raw CUPTI.
// PM samples are device-level and classified against the measurement phase
// only; they are never attributed to a single kernel.

#include <cuda.h>
#include <cuda_runtime.h>
#include <cupti.h>
#include <sys/utsname.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <limits>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "activity_recorder.h"
#include "json_parser.h"
#include "pm_sampler.h"
#include "sha256.h"
#include "workload.h"

namespace {

using bubblescope::phase1::ActivityRecorder;
using bubblescope::phase1::ActivityRecorderStats;
using bubblescope::phase1::PmError;
using bubblescope::phase1::PmSample;
using bubblescope::phase1::PmSampler;
using bubblescope::phase1::PmSamplingConfig;
using bubblescope::phase1::PmStats;
using bubblescope::phase1::Workload;
using bubblescope::phase1::WorkloadInfo;
using bubblescope::phase1::WorkloadParams;
namespace json = bubblescope::phase1::json;

constexpr const char* kConfigSchemaV1 = "bubblescope.benchmark_config.v1";
constexpr const char* kConfigSchemaV2 = "bubblescope.benchmark_config.v2";
constexpr int kMaxStreams = 8;

struct Config {
  std::string schema;
  std::string benchmark;
  std::string run_id;
  std::string config_path;
  std::string config_sha256;
  bool v2 = false;
  WorkloadParams workload;
  int streams = 1;
  std::string mode = "serial";
  int warmup_iterations = 10;
  int repetitions = 10;
  double phase_target_ms = 15.0;
  bool activity = false;
  bool pm_sampling = false;
  uint64_t sampling_interval_ns = 100000;
  uint32_t max_samples = 10000;
  uint32_t hardware_buffer_mb = 16;
  std::string metric_set;
  std::string metrics_file;
  std::string metrics_file_sha256;
  std::string sampling_trigger = "auto";
  std::vector<std::string> metric_names;
};

struct PhaseRow {
  int id = 0;
  std::string name;
  uint64_t start_ns = 0;
  uint64_t end_ns = 0;
  int stream_id = -1;
};

struct RunState {
  Config config;
  std::string out_dir;
  std::string log_dir;
  std::string activity_csv_path;
  std::string pm_csv_path;
  int resolved_repetitions = 0;
  int active_streams = 1;
  std::string profiling_mode;
  std::vector<PhaseRow> phases;
  uint64_t activity_flush_ns = 0;
  uint64_t activity_close_ns = 0;
  ActivityRecorderStats activity_stats;
  std::vector<int> stream_cupti_ids;
  std::vector<std::string> stream_handles;
  std::string stream_mapping_error;
  std::string operator_metadata_path;
  // PM Sampling state. "disabled" when not requested; "ok", "blocked"
  // (insufficient privileges), or "failed" after an attempt.
  std::string pm_status = "disabled";
  std::string pm_error_call;
  std::string pm_error_message;
  int pm_error_code = 0;
  bool pm_attempted = false;
  bool pm_started = false;
  bool pm_decoded = false;
  PmStats pm_stats;
  std::vector<PmSample> pm_samples;
  std::vector<std::string> pm_sample_status;
  uint64_t pm_valid_samples = 0;
  uint64_t pm_boundary_samples = 0;
  uint64_t pm_outside_samples = 0;
  uint64_t pm_startup_samples = 0;
  uint64_t pm_init_ns = 0;
  uint64_t pm_start_cost_ns = 0;
  uint64_t pm_stop_ns = 0;
  uint64_t pm_decode_ns = 0;
  uint64_t pm_csv_write_ns = 0;
  uint64_t pm_teardown_ns = 0;
  uint64_t total_wall_ns = 0;
};

uint64_t realtime_ns() {
  timespec ts{};
  clock_gettime(CLOCK_REALTIME, &ts);
  return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
         static_cast<uint64_t>(ts.tv_nsec);
}

uint64_t monotonic_ns() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(
          std::chrono::steady_clock::now().time_since_epoch())
          .count());
}

std::string utc_timestamp() {
  const std::time_t now = std::time(nullptr);
  std::tm tm{};
  gmtime_r(&now, &tm);
  char buffer[32];
  std::strftime(buffer, sizeof(buffer), "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buffer;
}

std::string json_escape(const std::string& text) {
  std::string out;
  for (char c : text) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default: out += c; break;
    }
  }
  return out;
}

std::string jstr(const std::string& text) {
  return "\"" + json_escape(text) + "\"";
}

std::string env_or(const char* name, const std::string& fallback) {
  const char* value = std::getenv(name);
  return value != nullptr ? std::string(value) : fallback;
}

bool env_bool(const char* name, bool fallback) {
  const std::string value = env_or(name, fallback ? "true" : "false");
  return value == "true" || value == "1";
}

std::string privilege_mode_value() {
  if (geteuid() != 0) return "nonroot";
  return env_or("BUBBLESCOPE_PRIVILEGE_MODE", "root_host");
}

bool ends_with(const std::string& text, const std::string& suffix) {
  return text.size() >= suffix.size() &&
         text.compare(text.size() - suffix.size(), suffix.size(), suffix) == 0;
}

// Canonical metric-list identity: names joined by '\n' with a trailing '\n'.
std::string metric_list_digest(const std::vector<std::string>& names) {
  std::string joined;
  for (const std::string& name : names) {
    joined += name;
    joined += '\n';
  }
  return bubblescope::phase1::sha256_hex(joined);
}

std::string metric_unit(const std::string& name) {
  const bool percent = ends_with(name, ".pct") ||
                       name.find(".pct_of_peak_sustained_elapsed") !=
                           std::string::npos;
  return percent ? "pct" : "value";
}

std::string fourcc(int value) {
  char buffer[32];
  std::snprintf(buffer, sizeof(buffer), "%d.%d", value / 1000, (value % 1000) / 10);
  return buffer;
}

std::string read_driver_version() {
  std::ifstream input("/proc/driver/nvidia/version");
  std::string line;
  if (!std::getline(input, line)) return "unknown";
  std::istringstream tokens(line);
  std::string token;
  while (tokens >> token) {
    int dots = 0;
    bool digits_only = true;
    for (char c : token) {
      if (c == '.') {
        ++dots;
      } else if (c < '0' || c > '9') {
        digits_only = false;
      }
    }
    if (digits_only && dots == 2) return token;
  }
  return "unknown";
}

void check_cuda(cudaError_t status, const char* call);

std::string cupti_result_string(CUptiResult result) {
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  return text != nullptr ? text : "unknown";
}

// Maps an application stream handle to the CUPTI stream ID used in Activity
// records. The ID is not assumed to be 0: M0 observed explicitly created
// non-default streams at IDs 13 and 14.
bool map_cupti_stream_id(cudaStream_t stream, uint32_t* stream_id,
                         std::string* error) {
  CUcontext context = nullptr;
  CUresult context_result = cuCtxGetCurrent(&context);
  if (context_result != CUDA_SUCCESS || context == nullptr) {
    check_cuda(cudaFree(nullptr), "cudaFree(nullptr, context init)");
    context_result = cuCtxGetCurrent(&context);
  }
  if (context_result != CUDA_SUCCESS || context == nullptr) {
    *error = "cuCtxGetCurrent failed before cuptiGetStreamId";
    return false;
  }
  const CUptiResult result =
      cuptiGetStreamId(context, reinterpret_cast<CUstream>(stream), stream_id);
  if (result != CUPTI_SUCCESS) {
    *error = "cuptiGetStreamId failed: " + cupti_result_string(result);
    return false;
  }
  return true;
}

bool valid_run_id(const std::string& run_id) {
  if (run_id.empty() || run_id.size() > 128) return false;
  for (char c : run_id) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.';
    if (!ok) return false;
  }
  return run_id != "." && run_id != "..";
}

// ---------------------------------------------------------------------------
// Config loading and validation
// ---------------------------------------------------------------------------

bool get_required_string(const json::Value& object, const char* key,
                         std::string* out, std::string* error) {
  if (!object.contains(key) || !object.at(key).is_string()) {
    *error = std::string("missing or non-string field: ") + key;
    return false;
  }
  *out = object.at(key).as_string();
  return true;
}

bool get_optional_int(const json::Value& object, const char* key,
                      int64_t fallback, int64_t minimum, int64_t maximum,
                      int64_t* out, std::string* error) {
  if (!object.contains(key)) {
    *out = fallback;
    return true;
  }
  const json::Value& value = object.at(key);
  if (!value.is_number()) {
    *error = std::string(key) + " must be a number";
    return false;
  }
  const double number = value.as_number();
  if (number != std::floor(number)) {
    *error = std::string(key) + " must be an integer";
    return false;
  }
  if (number < static_cast<double>(minimum) ||
      number > static_cast<double>(maximum)) {
    *error = std::string(key) + " is out of range";
    return false;
  }
  *out = static_cast<int64_t>(number);
  return true;
}

bool get_optional_bool(const json::Value& object, const char* key,
                       bool fallback, bool* out, std::string* error) {
  if (!object.contains(key)) {
    *out = fallback;
    return true;
  }
  if (!object.at(key).is_bool()) {
    *error = std::string(key) + " must be a boolean";
    return false;
  }
  *out = object.at(key).as_bool();
  return true;
}

bool get_required_int(const json::Value& object, const char* key,
                      int64_t minimum, int64_t maximum, int64_t* out,
                      std::string* error) {
  if (!object.contains(key) || !object.at(key).is_number()) {
    *error = std::string("missing or non-number field: ") + key;
    return false;
  }
  const double number = object.at(key).as_number();
  if (number != std::floor(number)) {
    *error = std::string(key) + " must be an integer";
    return false;
  }
  if (number < static_cast<double>(minimum) ||
      number > static_cast<double>(maximum)) {
    *error = std::string(key) + " is out of range";
    return false;
  }
  *out = static_cast<int64_t>(number);
  return true;
}

bool get_required_bool(const json::Value& object, const char* key, bool* out,
                       std::string* error) {
  if (!object.contains(key) || !object.at(key).is_bool()) {
    *error = std::string("missing or non-boolean field: ") + key;
    return false;
  }
  *out = object.at(key).as_bool();
  return true;
}

bool get_required_number(const json::Value& object, const char* key, double* out,
                         std::string* error) {
  if (!object.contains(key) || !object.at(key).is_number()) {
    *error = std::string("missing or non-number field: ") + key;
    return false;
  }
  *out = object.at(key).as_number();
  return true;
}

bool get_optional_string(const json::Value& object, const char* key,
                         const std::string& fallback, std::string* out,
                         std::string* error) {
  if (!object.contains(key)) {
    *out = fallback;
    return true;
  }
  if (!object.at(key).is_string()) {
    *error = std::string(key) + " must be a string";
    return false;
  }
  *out = object.at(key).as_string();
  return true;
}

bool valid_algo_id(const std::string& text) {
  if (text.size() < 3 || text.size() > 12) return false;
  if (text[0] != '0' || (text[1] != 'x' && text[1] != 'X')) return false;
  for (size_t i = 2; i < text.size(); ++i) {
    const char c = text[i];
    const bool hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
                     (c >= 'A' && c <= 'F');
    if (!hex) return false;
  }
  return true;
}

bool load_config(const std::string& path, Config* config, std::string* error) {
  std::ifstream input(path, std::ios::binary);
  if (!input) {
    *error = "cannot open config: " + path;
    return false;
  }
  std::ostringstream buffer;
  buffer << input.rdbuf();
  if (!input.good() && !input.eof()) {
    *error = "cannot read config: " + path;
    return false;
  }
  const std::string config_text = buffer.str();
  config->config_path = path;
  config->config_sha256 = bubblescope::phase1::sha256_hex(config_text);

  const json::Value root = json::Value::parse(config_text, error);
  if (!error->empty()) return false;
  if (!root.is_object()) {
    *error = "config root must be an object";
    return false;
  }

  if (!get_required_string(root, "schema", &config->schema, error)) return false;
  if (config->schema != kConfigSchemaV1 &&
      config->schema != kConfigSchemaV2) {
    *error = "unsupported config schema: " + config->schema;
    return false;
  }
  config->v2 = config->schema == kConfigSchemaV2;
  if (!get_required_string(root, "benchmark", &config->benchmark, error)) return false;
  if (!get_required_string(root, "run_id", &config->run_id, error)) return false;
  if (!valid_run_id(config->run_id)) {
    *error = "run_id must be 1..128 characters of [A-Za-z0-9._-]";
    return false;
  }

  if (!root.contains("workload") || !root.at("workload").is_object()) {
    *error = "missing or non-object field: workload";
    return false;
  }
  const json::Value& workload = root.at("workload");
  if (!get_required_string(workload, "type", &config->workload.type, error)) {
    return false;
  }
  int64_t value = 0;
  if (config->v2) {
    if (config->workload.type != "gemm" &&
        config->workload.type != "attention" &&
        config->workload.type != "mlp") {
      *error = "v2 workload.type must be gemm, attention, or mlp";
      return false;
    }
    if (!workload.contains("data_type") ||
        !workload.at("data_type").is_string()) {
      *error = "v2 workload.data_type is required and must be bf16";
      return false;
    }
    config->workload.data_type = workload.at("data_type").as_string();
    if (config->workload.data_type != "bf16") {
      *error = "v2 workload.data_type must be bf16";
      return false;
    }
    if (!get_required_string(workload, "implementation",
                             &config->workload.implementation, error)) {
      return false;
    }
    if (config->workload.type == "gemm" &&
        config->workload.implementation != "cublasLt") {
      *error = "gemm implementation must be cublasLt";
      return false;
    }
    if (config->workload.type == "attention" &&
        config->workload.implementation != "cublas_batched_unfused") {
      *error = "attention implementation must be cublas_batched_unfused";
      return false;
    }
    if (config->workload.type == "mlp" &&
        config->workload.implementation != "cublasLt+elementwise") {
      *error = "mlp implementation must be cublasLt+elementwise";
      return false;
    }
    if (!get_optional_string(workload, "layout", "row_major",
                             &config->workload.layout, error)) return false;
    if (config->workload.layout != "row_major") {
      *error = "v2 workload.layout must be row_major";
      return false;
    }
    if (!get_optional_string(workload, "compute_type", "fp32",
                             &config->workload.compute_type, error)) {
      return false;
    }
    if (config->workload.compute_type != "fp32") {
      *error = "v2 workload.compute_type must be fp32";
      return false;
    }
    if (!get_optional_string(workload, "variant", config->workload.type,
                             &config->workload.variant, error)) return false;
    if (!get_optional_string(workload, "expected_algo_id", "",
                             &config->workload.expected_algo_id, error)) {
      return false;
    }
    if (!config->workload.expected_algo_id.empty() &&
        !valid_algo_id(config->workload.expected_algo_id)) {
      *error = "expected_algo_id must be a 0x-prefixed hex string";
      return false;
    }
    if (!get_optional_int(workload, "seed", 1234, 0, (1LL << 31) - 1, &value,
                          error)) return false;
    config->workload.seed = static_cast<uint64_t>(value);

    if (config->workload.type == "gemm") {
      if (!get_required_int(workload, "m", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.m = static_cast<int>(value);
      if (!get_required_int(workload, "n", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.n = static_cast<int>(value);
      if (!get_required_int(workload, "k", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.k = static_cast<int>(value);
    } else if (config->workload.type == "attention") {
      if (!get_required_int(workload, "batch", 1, 256, &value, error)) {
        return false;
      }
      config->workload.batch = static_cast<int>(value);
      if (!get_required_int(workload, "heads", 1, 256, &value, error)) {
        return false;
      }
      config->workload.heads = static_cast<int>(value);
      if (!get_required_int(workload, "q_seq", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.q_seq = static_cast<int>(value);
      if (!get_required_int(workload, "kv_seq", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.kv_seq = static_cast<int>(value);
      if (!get_required_int(workload, "head_dim", 1, 1024, &value, error)) {
        return false;
      }
      config->workload.head_dim = static_cast<int>(value);
      if (!get_optional_bool(workload, "causal", false,
                             &config->workload.causal, error)) return false;
      if (!get_optional_string(workload, "softmax",
                               "custom_cuda_rowwise_fp32",
                               &config->workload.softmax, error)) {
        return false;
      }
      if (config->workload.softmax != "custom_cuda_rowwise_fp32") {
        *error = "attention softmax must be custom_cuda_rowwise_fp32";
        return false;
      }
      double score_scale = 0.0;
      if (!get_required_number(workload, "score_scale", &score_scale, error)) {
        return false;
      }
      const float expected =
          1.0f / std::sqrt(static_cast<float>(config->workload.head_dim));
      const double ulp =
          std::fabs(static_cast<double>(expected)) * std::ldexp(1.0, -23);
      if (!(std::fabs(score_scale - static_cast<double>(expected)) <= ulp)) {
        *error = "attention score_scale must equal the FP32 "
                 "1.0f/sqrtf(head_dim) within one FP32 ULP";
        return false;
      }
      config->workload.score_scale = score_scale;
    } else if (config->workload.type == "mlp") {
      if (!get_required_int(workload, "tokens", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.tokens = static_cast<int>(value);
      if (!get_required_int(workload, "hidden", 1, 131072, &value, error)) {
        return false;
      }
      config->workload.hidden = static_cast<int>(value);
      if (!get_required_int(workload, "intermediate", 1, 131072, &value,
                            error)) return false;
      config->workload.intermediate = static_cast<int>(value);
      if (!get_optional_string(workload, "activation", "silu",
                               &config->workload.activation, error)) {
        return false;
      }
      if (config->workload.activation != "silu") {
        *error = "mlp activation must be silu";
        return false;
      }
    }
  } else {
    if (config->workload.type != "compute" &&
        config->workload.type != "memory" &&
        config->workload.type != "tiny") {
      *error = "workload.type must be compute, memory, or tiny";
      return false;
    }
    if (workload.contains("data_type")) {
      if (!workload.at("data_type").is_string()) {
        *error = "workload.data_type must be a string";
        return false;
      }
      config->workload.data_type = workload.at("data_type").as_string();
    }
    if (config->workload.data_type != "fp32") {
      *error = "P1-M0 supports workload.data_type=fp32 only";
      return false;
    }

    int64_t default_blocks = 256;
    int64_t default_threads = 256;
    int64_t default_iters = 4096;
    int64_t default_mem_mb = 128;
    if (config->workload.type == "memory") {
      default_blocks = 512;
      default_iters = 1;
    } else if (config->workload.type == "tiny") {
      default_blocks = 8;
      default_threads = 32;
      default_iters = 64;
      default_mem_mb = 1;
    }

    if (!get_optional_int(workload, "blocks", default_blocks, 1, 65535, &value,
                          error)) return false;
    config->workload.blocks = static_cast<int>(value);
    if (!get_optional_int(workload, "threads", default_threads, 1, 1024, &value,
                          error)) return false;
    config->workload.threads = static_cast<int>(value);
    const int64_t max_iters = config->workload.type == "memory" ? 1024 : 100000;
    if (!get_optional_int(workload, "iters", default_iters, 1, max_iters,
                          &value, error)) return false;
    config->workload.iters = static_cast<int>(value);
    if (!get_optional_int(workload, "mem_mb", default_mem_mb, 1, 8192, &value,
                          error)) return false;
    config->workload.mem_mb = static_cast<int>(value);
    if (!get_optional_int(workload, "seed", 1234, 0, (1LL << 31) - 1, &value,
                          error)) return false;
    config->workload.seed = static_cast<uint64_t>(value);
  }

  if (!root.contains("execution") || !root.at("execution").is_object()) {
    *error = "missing or non-object field: execution";
    return false;
  }
  const json::Value& execution = root.at("execution");
  if (!get_optional_int(execution, "streams", 1, 1, kMaxStreams, &value, error)) {
    return false;
  }
  config->streams = static_cast<int>(value);
  if (!get_required_string(execution, "mode", &config->mode, error)) return false;
  if (config->mode != "serial" && config->mode != "concurrent") {
    *error = "execution.mode must be serial or concurrent";
    return false;
  }
  if (config->mode == "serial" && config->streams != 1) {
    *error = "serial mode requires execution.streams == 1";
    return false;
  }

  if (!get_optional_int(root, "warmup_iterations", 10, 0, 100000, &value, error)) {
    return false;
  }
  config->warmup_iterations = static_cast<int>(value);
  if (!get_optional_int(root, "repetitions", 10, 0, 1000000, &value, error)) {
    return false;
  }
  config->repetitions = static_cast<int>(value);
  if (config->v2 && config->repetitions <= 0) {
    *error = "v2 operator configs require explicit repetitions > 0";
    return false;
  }
  if (config->v2 && config->streams != 1) {
    *error = "v2 operator configs require exactly one stream";
    return false;
  }
  if (root.contains("phase_target_ms")) {
    if (!root.at("phase_target_ms").is_number()) {
      *error = "phase_target_ms must be a number";
      return false;
    }
    config->phase_target_ms = root.at("phase_target_ms").as_number();
    if (!(config->phase_target_ms >= 1.0 && config->phase_target_ms <= 1000.0)) {
      *error = "phase_target_ms must be in [1, 1000]";
      return false;
    }
  }

  if (!root.contains("instrumentation") ||
      !root.at("instrumentation").is_object()) {
    *error = "missing or non-object field: instrumentation";
    return false;
  }
  const json::Value& instrumentation = root.at("instrumentation");
  if (!get_optional_bool(instrumentation, "activity", false, &config->activity,
                         error)) return false;
  if (!get_optional_bool(instrumentation, "pm_sampling", false,
                         &config->pm_sampling, error)) return false;

  if (root.contains("sampling")) {
    if (!root.at("sampling").is_object()) {
      *error = "sampling must be an object";
      return false;
    }
    const json::Value& sampling = root.at("sampling");
    if (!get_optional_int(sampling, "interval_ns", 100000, 1000,
                          100000000, &value, error)) return false;
    config->sampling_interval_ns = static_cast<uint64_t>(value);
    if (!get_optional_int(sampling, "max_samples", 10000, 1, 1000000, &value,
                          error)) return false;
    config->max_samples = static_cast<uint32_t>(value);
    if (!get_optional_int(sampling, "hardware_buffer_mb", 16, 1, 256, &value,
                          error)) return false;
    config->hardware_buffer_mb = static_cast<uint32_t>(value);
    if (sampling.contains("metric_set")) {
      if (!sampling.at("metric_set").is_string()) {
        *error = "sampling.metric_set must be a string";
        return false;
      }
      config->metric_set = sampling.at("metric_set").as_string();
    }
    if (sampling.contains("metrics_file")) {
      if (!sampling.at("metrics_file").is_string()) {
        *error = "sampling.metrics_file must be a string";
        return false;
      }
      config->metrics_file = sampling.at("metrics_file").as_string();
    }
    if (sampling.contains("trigger")) {
      if (!sampling.at("trigger").is_string()) {
        *error = "sampling.trigger must be a string";
        return false;
      }
      config->sampling_trigger = sampling.at("trigger").as_string();
      if (config->sampling_trigger != "auto" &&
          config->sampling_trigger != "time" &&
          config->sampling_trigger != "sysclk") {
        *error = "sampling.trigger must be auto, time, or sysclk";
        return false;
      }
    }
  }

  if (config->pm_sampling) {
    if (config->metric_set.empty()) {
      config->metric_set = "gb10_phase0_single_pass_v1";
    }
    if (config->metrics_file.empty()) {
      *error = "sampling.metrics_file is required when pm_sampling is true";
      return false;
    }
    try {
      config->metric_names =
          bubblescope::phase1::read_pm_metric_file(config->metrics_file);
    } catch (const PmError& exception) {
      *error = std::string("cannot load metric list: ") + exception.what();
      return false;
    }
    std::ifstream metric_input(config->metrics_file, std::ios::binary);
    if (!metric_input) {
      *error = "cannot open metric file for hashing: " + config->metrics_file;
      return false;
    }
    std::ostringstream metric_text;
    metric_text << metric_input.rdbuf();
    config->metrics_file_sha256 =
        bubblescope::phase1::sha256_hex(metric_text.str());
  }

  return true;
}

// ---------------------------------------------------------------------------
// Runner
// ---------------------------------------------------------------------------

class Runner {
 public:
  Runner(const Config& config, const std::string& out_dir,
         const std::string& log_dir, std::vector<std::string> argv)
      : config_(config), argv_(std::move(argv)) {
    state_.config = config;
    state_.out_dir = out_dir;
    state_.log_dir = log_dir;
    state_.activity_csv_path = out_dir + "/activity_trace.csv";
    state_.pm_csv_path = out_dir + "/pm_sampling_trace.csv";
    if (config.activity && config.pm_sampling) {
      state_.profiling_mode = "both";
    } else if (config.pm_sampling) {
      state_.profiling_mode = "pm";
    } else if (config.activity) {
      state_.profiling_mode = "activity";
    } else {
      state_.profiling_mode = "none";
    }
    state_.active_streams = config.streams;
  }

  int run();

 private:
  void log(const std::string& message);
  void begin_phase(const std::string& name);
  void end_phase();
  void calibrate();
  uint64_t timed_batch(int launches);
  void run_measurement();
  void initialize_pm();
  void start_pm();
  void collect_pm();
  void classify_pm_samples();
  void write_pm_csv();
  void write_phases_csv();
  void write_metadata();
  void write_operator_metadata();
  void write_summary(const std::string& status);
  uint64_t phase_duration(const std::string& name) const;

  Config config_;
  std::vector<std::string> argv_;
  RunState state_;
  std::ofstream log_;
  cudaStream_t streams_[kMaxStreams] = {};
  std::unique_ptr<Workload> workload_;
  PmSampler pm_sampler_;
  cudaDeviceProp device_prop_{};
  uint64_t total_start_ns_ = 0;
  int current_phase_ = -1;
};

void Runner::log(const std::string& message) {
  if (log_) {
    log_ << message << "\n";
    log_.flush();
  }
  std::printf("%s\n", message.c_str());
}

void Runner::begin_phase(const std::string& name) {
  PhaseRow row;
  row.id = static_cast<int>(state_.phases.size());
  row.name = name;
  row.start_ns = realtime_ns();
  row.stream_id = -1;
  state_.phases.push_back(row);
  current_phase_ = row.id;
}

void Runner::end_phase() {
  if (current_phase_ < 0) return;
  state_.phases[static_cast<size_t>(current_phase_)].end_ns = realtime_ns();
  current_phase_ = -1;
}

uint64_t Runner::phase_duration(const std::string& name) const {
  for (const PhaseRow& phase : state_.phases) {
    if (phase.name == name && phase.end_ns >= phase.start_ns) {
      return phase.end_ns - phase.start_ns;
    }
  }
  return 0;
}

uint64_t Runner::timed_batch(int launches) {
  const uint64_t start = monotonic_ns();
  for (int i = 0; i < launches; ++i) {
    workload_->enqueue(streams_[i % state_.active_streams]);
  }
  check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(timed batch)");
  return monotonic_ns() - start;
}

void Runner::calibrate() {
  if (config_.repetitions != 0) {
    state_.resolved_repetitions = config_.repetitions;
    log("repetitions: explicit " + std::to_string(state_.resolved_repetitions));
    return;
  }

  // Probe sizing is unstable if only short pilot batches are used: GPU clock
  // ramp and wake-up transients made the observed per-launch time vary by up
  // to 4x between a pilot and the measurement loop, producing phases far
  // outside the 10-20 ms target. Calibrate with sustained batches at the
  // target duration and verify the last batch, so the estimate is taken at
  // the same sustained clock state as the measurement.
  const int probe_count = std::max(20, state_.active_streams * 4);
  const uint64_t target_ns =
      static_cast<uint64_t>(config_.phase_target_ms * 1e6);

  const uint64_t pilot_ns = timed_batch(probe_count);
  double per_launch = pilot_ns > 0
                          ? static_cast<double>(pilot_ns) / probe_count
                          : static_cast<double>(target_ns) / 100.0;
  int reps = static_cast<int>(std::min(
      1000000.0, std::max(10.0, std::round(target_ns / per_launch))));
  for (int attempt = 0; attempt < 2 && reps < 1000000; ++attempt) {
    const uint64_t elapsed = timed_batch(reps);
    per_launch = elapsed > 0 ? static_cast<double>(elapsed) / reps
                             : per_launch;
    const int adjusted = static_cast<int>(std::min(
        1000000.0, std::max(10.0, std::round(target_ns / per_launch))));
    log("calibration: attempt=" + std::to_string(attempt + 1) +
        " launches=" + std::to_string(reps) + " elapsed_ns=" +
        std::to_string(elapsed) + " per_launch_ns=" +
        std::to_string(static_cast<uint64_t>(per_launch)) +
        " adjusted=" + std::to_string(adjusted));
    if (elapsed >= target_ns * 3 / 4 && elapsed <= target_ns * 5 / 4) {
      break;
    }
    reps = adjusted;
  }
  state_.resolved_repetitions = reps;
  log("calibration: probe_launches=" + std::to_string(probe_count) +
      " per_launch_ns=" +
      std::to_string(static_cast<uint64_t>(per_launch)) +
      " reps=" + std::to_string(state_.resolved_repetitions));
}

void Runner::run_measurement() {
  const uint64_t start = realtime_ns();
  for (int i = 0; i < state_.resolved_repetitions; ++i) {
    const int stream_index =
        config_.mode == "serial" ? 0 : (i % state_.active_streams);
    workload_->enqueue(streams_[stream_index]);
  }
  check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(measurement)");
  const uint64_t end = realtime_ns();
  state_.phases[static_cast<size_t>(current_phase_)].end_ns = end;
}

void Runner::initialize_pm() {
  state_.pm_attempted = true;
  PmSamplingConfig pm;
  pm.metrics_file = config_.metrics_file;
  pm.metric_set_version = config_.metric_set;
  pm.interval_ns = config_.sampling_interval_ns;
  pm.max_samples = config_.max_samples;
  pm.hardware_buffer_mb = config_.hardware_buffer_mb;
  pm.trigger = config_.sampling_trigger;

  const uint64_t begin = monotonic_ns();
  try {
    pm_sampler_.initialize(pm);
    state_.pm_init_ns = monotonic_ns() - begin;
    state_.pm_stats = pm_sampler_.stats();
    state_.pm_status = "ok";
    log("pm: initialized chip=" + state_.pm_stats.chip_name +
        " trigger=" + state_.pm_stats.trigger_used +
        " passes=" + std::to_string(state_.pm_stats.config_passes) +
        " interval_ns=" + std::to_string(state_.pm_stats.sampling_interval));
  } catch (const PmError& exception) {
    state_.pm_init_ns = monotonic_ns() - begin;
    state_.pm_error_call = exception.call();
    state_.pm_error_message = exception.what();
    state_.pm_error_code = static_cast<int>(exception.code());
    state_.pm_status =
        exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES ? "blocked"
                                                                : "failed";
    try {
      pm_sampler_.cleanup();
    } catch (...) {
    }
    log("pm: " + state_.pm_status + ": " + exception.what());
  } catch (const std::exception& exception) {
    state_.pm_init_ns = monotonic_ns() - begin;
    state_.pm_error_call = "pm_initialize";
    state_.pm_error_message = exception.what();
    state_.pm_error_code = 0;
    state_.pm_status = "failed";
    try {
      pm_sampler_.cleanup();
    } catch (...) {
    }
    log("pm: failed: " + std::string(exception.what()));
  }
}

void Runner::start_pm() {
  if (state_.pm_status != "ok") return;
  const uint64_t begin = monotonic_ns();
  try {
    pm_sampler_.start();
    state_.pm_started = true;
  } catch (const PmError& exception) {
    state_.pm_error_call = exception.call();
    state_.pm_error_message = exception.what();
    state_.pm_error_code = static_cast<int>(exception.code());
    state_.pm_status =
        exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES ? "blocked"
                                                                : "failed";
    log("pm: start " + state_.pm_status + ": " + exception.what());
  }
  state_.pm_start_cost_ns = monotonic_ns() - begin;
}

void Runner::classify_pm_samples() {
  uint64_t measurement_start = 0;
  uint64_t measurement_end = 0;
  for (const PhaseRow& phase : state_.phases) {
    if (phase.name == "measurement") {
      measurement_start = phase.start_ns;
      measurement_end = phase.end_ns;
      break;
    }
  }
  const uint64_t expected_interval =
      state_.pm_stats.sampling_interval != 0
          ? state_.pm_stats.sampling_interval
          : config_.sampling_interval_ns;

  state_.pm_valid_samples = 0;
  state_.pm_boundary_samples = 0;
  state_.pm_outside_samples = 0;
  state_.pm_startup_samples = 0;
  state_.pm_sample_status.assign(state_.pm_samples.size(), "outside");
  for (size_t i = 0; i < state_.pm_samples.size(); ++i) {
    const PmSample& sample = state_.pm_samples[i];
    const bool invalid_duration = sample.end_ns <= sample.start_ns;
    const uint64_t duration =
        invalid_duration ? 0 : sample.end_ns - sample.start_ns;
    std::string status;
    if (sample.sample_index == 0 &&
        (invalid_duration || duration > 2 * expected_interval)) {
      status = "startup_anomaly";
      ++state_.pm_startup_samples;
    } else if (invalid_duration || sample.end_ns <= measurement_start ||
               sample.start_ns >= measurement_end) {
      status = "outside";
      ++state_.pm_outside_samples;
    } else if (sample.start_ns >= measurement_start &&
               sample.end_ns <= measurement_end) {
      status = "valid";
      ++state_.pm_valid_samples;
    } else {
      status = "boundary";
      ++state_.pm_boundary_samples;
    }
    state_.pm_sample_status[i] = status;
  }
}

void Runner::write_pm_csv() {
  std::ofstream out(state_.pm_csv_path, std::ios::out | std::ios::trunc);
  if (!out) throw std::runtime_error("cannot write pm_sampling_trace.csv");
  out << "run_id,sample_id,raw_timestamp,evaluation_window_start,"
         "evaluation_window_end,actual_interval,metric_name,metric_value,"
         "metric_unit,metric_set_version,privilege_mode,valid_status\n";

  const std::vector<std::string>& names =
      state_.pm_stats.metrics.empty() ? config_.metric_names
                                      : state_.pm_stats.metrics;
  const std::string privilege = privilege_mode_value();
  for (size_t i = 0; i < state_.pm_samples.size(); ++i) {
    const PmSample& sample = state_.pm_samples[i];
    const uint64_t duration = sample.end_ns > sample.start_ns
                                  ? sample.end_ns - sample.start_ns
                                  : 0;
    const std::string status =
        i < state_.pm_sample_status.size() ? state_.pm_sample_status[i]
                                           : "outside";
    for (size_t metric = 0; metric < names.size(); ++metric) {
      const double value =
          metric < sample.values.size()
              ? sample.values[metric]
              : std::numeric_limits<double>::quiet_NaN();
      out << jstr(config_.run_id) << ',' << sample.sample_index << ','
          << sample.start_ns << ',' << sample.start_ns << ',' << sample.end_ns
          << ',' << duration << ',' << jstr(names[metric]) << ','
          << std::setprecision(10) << value << ',' << metric_unit(names[metric])
          << ',' << jstr(config_.metric_set) << ',' << privilege << ','
          << status << '\n';
    }
  }
  out.flush();
  if (!out) throw std::runtime_error("failed to flush pm_sampling_trace.csv");
}

void Runner::collect_pm() {
  if (config_.pm_sampling && state_.pm_started) {
    const uint64_t begin = monotonic_ns();
    try {
      pm_sampler_.stop();
    } catch (const PmError& exception) {
      state_.pm_error_call = exception.call();
      state_.pm_error_message = exception.what();
      state_.pm_error_code = static_cast<int>(exception.code());
      if (state_.pm_status == "ok") {
        state_.pm_status =
            exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES
                ? "blocked"
                : "failed";
      }
      log("pm: stop failed: " + std::string(exception.what()));
    }
    state_.pm_stop_ns = monotonic_ns() - begin;
  }

  if (config_.pm_sampling && state_.pm_status == "ok" &&
      state_.pm_started) {
    const uint64_t begin = monotonic_ns();
    try {
      pm_sampler_.decode(&state_.pm_samples);
      state_.pm_stats = pm_sampler_.stats();
      state_.pm_decoded = true;
    } catch (const PmError& exception) {
      state_.pm_error_call = exception.call();
      state_.pm_error_message = exception.what();
      state_.pm_error_code = static_cast<int>(exception.code());
      state_.pm_status =
          exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES ? "blocked"
                                                                  : "failed";
      log("pm: decode failed: " + std::string(exception.what()));
    }
    state_.pm_decode_ns = monotonic_ns() - begin;

    if (state_.pm_decoded) {
      classify_pm_samples();
      const uint64_t csv_begin = monotonic_ns();
      try {
        write_pm_csv();
      } catch (const std::exception& exception) {
        state_.pm_status = "failed";
        state_.pm_error_call = "pm_csv_write";
        state_.pm_error_message = exception.what();
        log("pm: csv write failed: " + std::string(exception.what()));
      }
      state_.pm_csv_write_ns = monotonic_ns() - csv_begin;
    }
  }

  if (config_.pm_sampling && !state_.pm_decoded) {
    // Honest empty artifact: header only, no fabricated samples.
    try {
      write_pm_csv();
    } catch (const std::exception& exception) {
      log("pm: header write failed: " + std::string(exception.what()));
    }
  }

  if (state_.pm_attempted) {
    const uint64_t begin = monotonic_ns();
    try {
      pm_sampler_.cleanup();
    } catch (...) {
    }
    state_.pm_teardown_ns = monotonic_ns() - begin;
    state_.pm_started = false;
  }
}

int Runner::run() {
  total_start_ns_ = realtime_ns();
  state_.total_wall_ns = 0;

  std::filesystem::create_directories(state_.out_dir);
  std::filesystem::create_directories(state_.log_dir);
  log_.open(state_.log_dir + "/runner.log", std::ios::out | std::ios::trunc);
  if (!log_) {
    std::fprintf(stderr, "cannot open runner log in %s\n",
                 state_.log_dir.c_str());
    return 1;
  }
  log("BubbleScope Phase 1 runner");
  log("run_id=" + config_.run_id + " benchmark=" + config_.benchmark +
      " workload=" + config_.workload.type + " mode=" + config_.mode +
      " streams=" + std::to_string(config_.streams) +
      " instrumentation=" + state_.profiling_mode);

  begin_phase("setup");
  check_cuda(cudaSetDevice(0), "cudaSetDevice");
  check_cuda(cudaGetDeviceProperties(&device_prop_, 0), "cudaGetDeviceProperties");

  std::string workload_error;
  workload_ = bubblescope::phase1::create_workload(config_.workload,
                                                   &workload_error);
  if (!workload_) {
    log("workload creation failed: " + workload_error);
    return 5;
  }
  for (int i = 0; i < config_.streams; ++i) {
    check_cuda(cudaStreamCreateWithFlags(&streams_[i], cudaStreamNonBlocking),
               "cudaStreamCreate");
  }
  state_.stream_cupti_ids.assign(config_.streams, -1);
  state_.stream_handles.clear();
  for (int i = 0; i < config_.streams; ++i) {
    char handle[32];
    std::snprintf(handle, sizeof(handle), "0x%llx",
                  static_cast<unsigned long long>(
                      reinterpret_cast<uintptr_t>(streams_[i])));
    state_.stream_handles.emplace_back(handle);
  }
  for (int i = 0; i < config_.streams; ++i) {
    uint32_t id = 0;
    std::string mapping_error;
    if (map_cupti_stream_id(streams_[i], &id, &mapping_error)) {
      state_.stream_cupti_ids[i] = static_cast<int>(id);
      log("stream[" + std::to_string(i) + "]: cupti_stream_id=" +
          std::to_string(id));
    } else {
      state_.stream_mapping_error = mapping_error;
      log("stream[" + std::to_string(i) + "]: mapping failed: " +
          mapping_error);
    }
  }
  end_phase();

  begin_phase("allocation");
  workload_->allocate();
  end_phase();
  log("allocation: " + std::to_string(workload_->info().bytes_allocated) +
      " bytes");

  begin_phase("initialization");
  workload_->initialize(streams_[0]);
  end_phase();

  begin_phase("warmup");
  for (int i = 0; i < config_.warmup_iterations; ++i) {
    workload_->enqueue(streams_[i % state_.active_streams]);
  }
  check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(warmup)");

  ActivityRecorder recorder;
  const int warmup_phase_id = state_.phases.back().id;
  if (config_.activity) {
    recorder.enable(state_.activity_csv_path, config_.run_id, warmup_phase_id);
    // Absorb the one-time CUPTI activation cost in labelled warm-up launches
    // (finding F1-0007). These rows carry the warmup phase_id.
    for (int iteration = 0; iteration < 3; ++iteration) {
      for (int i = 0; i < state_.active_streams; ++i) {
        workload_->enqueue(streams_[i]);
      }
    }
    check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(post-enable)");
  }
  // Calibrate with the recorder in its final state so the repetition count
  // includes instrumentation overhead; calibration kernels stay in the
  // warm-up phase.
  // PM profiler setup (including cudaFree(nullptr)) runs before calibration so
  // any CUDA call it makes is labelled as warm-up, not measurement.
  if (config_.pm_sampling) {
    initialize_pm();
  }
  // Calibrate with PM Sampling active when available: PM sampling itself
  // slows kernel execution (observed ~2.5x on compute), so a calibration
  // without it would overshoot the 10-20 ms measurement target. Calibration
  // samples are discarded by reinitializing the counter data image.
  bool pm_calibration_started = false;
  if (config_.pm_sampling && state_.pm_status == "ok" &&
      config_.repetitions == 0) {
    try {
      pm_sampler_.start();
      pm_calibration_started = true;
    } catch (const PmError& exception) {
      state_.pm_error_call = exception.call();
      state_.pm_error_message = exception.what();
      state_.pm_error_code = static_cast<int>(exception.code());
      state_.pm_status =
          exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES ? "blocked"
                                                                  : "failed";
      log("pm: calibration start " + state_.pm_status + ": " +
          std::string(exception.what()));
    }
  }
  calibrate();
  if (pm_calibration_started) {
    try {
      pm_sampler_.stop();
      pm_sampler_.cleanup();
      log("pm: calibration sampler torn down");
    } catch (const PmError& exception) {
      state_.pm_error_call = exception.call();
      state_.pm_error_message = exception.what();
      state_.pm_error_code = static_cast<int>(exception.code());
      if (state_.pm_status == "ok") {
        state_.pm_status =
            exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES ? "blocked"
                                                                    : "failed";
      }
      log("pm: calibration teardown failed: " +
          std::string(exception.what()));
    }
    // CUPTI does not permit Start again on a used object
    // (CUPTI_ERROR_UNKNOWN). Reinitialize a fresh sampler to verify the
    // repetition count under the same fresh-sampler conditions as the
    // measurement, then reinitialize once more so PM Start coincides with the
    // measurement boundary.
    if (state_.pm_status == "ok") {
      initialize_pm();  // verification sampler
      if (state_.pm_status == "ok") {
        try {
          pm_sampler_.start();
          const int verification_launches = state_.resolved_repetitions;
          const uint64_t elapsed = timed_batch(verification_launches);
          pm_sampler_.stop();
          const uint64_t target_ns =
              static_cast<uint64_t>(config_.phase_target_ms * 1e6);
          const double per_launch =
              elapsed > 0
                  ? static_cast<double>(elapsed) / verification_launches
                  : 0.0;
          if (per_launch > 0) {
            state_.resolved_repetitions = static_cast<int>(std::min(
                1000000.0,
                std::max(10.0, std::round(target_ns / per_launch))));
          }
          log("pm: verification launches=" +
              std::to_string(verification_launches) + " elapsed_ns=" +
              std::to_string(elapsed) + " reps=" +
              std::to_string(state_.resolved_repetitions));
        } catch (const PmError& exception) {
          state_.pm_error_call = exception.call();
          state_.pm_error_message = exception.what();
          state_.pm_error_code = static_cast<int>(exception.code());
          state_.pm_status =
              exception.code() == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES
                  ? "blocked"
                  : "failed";
          log("pm: verification failed: " + std::string(exception.what()));
        }
        try {
          pm_sampler_.cleanup();
        } catch (...) {
        }
      }
    }
    if (state_.pm_status == "ok") {
      initialize_pm();  // measurement sampler
      if (state_.pm_status == "ok") {
        log("pm: reinitialized for measurement");
      }
    }
  }
  if (config_.activity) {
    // Activity buffers are decoded when delivered, not when the kernel runs.
    // Force a flush so all warm-up rows are written with the warm-up phase_id
    // before the phase is switched for the measurement loop.
    const uint64_t warmup_flush_ns = recorder.flush();
    log("post-enable warmup flush: " + std::to_string(warmup_flush_ns) + " ns");
  }
  end_phase();
  log("warmup complete: iterations=" +
      std::to_string(config_.warmup_iterations));

  // Start PM immediately before the measurement boundary. The start call
  // costs milliseconds; placing it outside the marker keeps the measurement
  // phase a kernel-time interval. Samples produced before the marker are
  // outside the phase and are never attributed to the workload.
  start_pm();
  begin_phase("measurement");
  if (config_.activity) {
    recorder.set_phase_id(state_.phases.back().id);
  }
  run_measurement();
  log("measurement: reps=" + std::to_string(state_.resolved_repetitions) +
      " duration_ns=" + std::to_string(phase_duration("measurement")));

  begin_phase("collection");
  if (config_.pm_sampling) {
    collect_pm();
    log("pm: status=" + state_.pm_status + " samples=" +
        std::to_string(state_.pm_samples.size()) + " valid=" +
        std::to_string(state_.pm_valid_samples) + " boundary=" +
        std::to_string(state_.pm_boundary_samples) + " outside=" +
        std::to_string(state_.pm_outside_samples) + " startup=" +
        std::to_string(state_.pm_startup_samples) + " overflow=" +
        (state_.pm_stats.overflow != 0 ? "true" : "false"));
  }
  if (config_.activity) {
    state_.activity_flush_ns = recorder.flush();
    recorder.disable();
    state_.activity_close_ns = recorder.close_csv();
    state_.activity_stats = recorder.stats();
  }
  end_phase();

  begin_phase("cleanup");
  workload_->cleanup();
  for (int i = 0; i < config_.streams; ++i) {
    if (streams_[i] != nullptr) {
      check_cuda(cudaStreamDestroy(streams_[i]), "cudaStreamDestroy");
      streams_[i] = nullptr;
    }
  }
  end_phase();

  state_.total_wall_ns = realtime_ns() - total_start_ns_;

  const bool dropped = config_.activity &&
                       state_.activity_stats.dropped_records > 0;
  const bool decode_error = config_.activity &&
                            state_.activity_stats.decode_errors > 0;
  const bool overflow = state_.pm_stats.overflow != 0;
  std::string status = "OK";
  int exit_code = 0;
  if (dropped || decode_error) {
    status = "FAILED";
    exit_code = 2;
  } else if (overflow) {
    status = "FAILED";
    exit_code = 4;
  } else if (state_.pm_status == "blocked") {
    status = "BLOCKED";
    exit_code = 3;
  } else if (state_.pm_status == "failed") {
    status = "FAILED";
    exit_code = 1;
  }
  write_phases_csv();
  write_metadata();
  write_operator_metadata();
  write_summary(status);
  log("status=" + status + " total_wall_ns=" +
      std::to_string(state_.total_wall_ns));
  return exit_code;
}

void Runner::write_phases_csv() {
  std::ofstream out(state_.out_dir + "/workload_phases.csv",
                    std::ios::out | std::ios::trunc);
  if (!out) throw std::runtime_error("cannot write workload_phases.csv");
  out << "run_id,phase_id,workload_name,start_timestamp_ns,end_timestamp_ns,"
         "execution_mode,stream_id,phase_type\n";
  for (const PhaseRow& phase : state_.phases) {
    out << jstr(config_.run_id) << ',' << phase.id << ','
        << jstr(config_.workload.type) << ',' << phase.start_ns << ','
        << phase.end_ns << ',' << jstr(config_.mode) << ',' << phase.stream_id
        << ',' << jstr(phase.name) << '\n';
  }
  out.flush();
  if (!out) throw std::runtime_error("failed to flush workload_phases.csv");
}

void Runner::write_metadata() {
  const WorkloadInfo info = workload_->info();
  int runtime_version = 0;
  uint32_t cupti_version = 0;
  cudaRuntimeGetVersion(&runtime_version);
  cuptiGetVersion(&cupti_version);

  const std::string branch = env_or("BUBBLESCOPE_GIT_BRANCH", "unknown");
  const std::string commit = env_or("BUBBLESCOPE_GIT_COMMIT", "unknown");
  const bool dirty = env_bool("BUBBLESCOPE_GIT_DIRTY", false);
  const bool root = geteuid() == 0;
  const std::string privilege_mode = privilege_mode_value();

  utsname host_info{};
  uname(&host_info);
  char hostname[256] = {0};
  gethostname(hostname, sizeof(hostname));

  std::ofstream out(state_.out_dir + "/run_metadata.json",
                    std::ios::out | std::ios::trunc);
  if (!out) throw std::runtime_error("cannot write run_metadata.json");

  out << "{\n";
  out << "  \"schema\": \""
      << (config_.v2 ? "bubblescope.run_metadata.v2"
                     : "bubblescope.run_metadata.v1")
      << "\",\n";
  out << "  \"run_id\": " << jstr(config_.run_id) << ",\n";
  out << "  \"benchmark\": " << jstr(config_.benchmark) << ",\n";
  out << "  \"config\": {\"path\": " << jstr(config_.config_path)
      << ", \"sha256\": " << jstr(config_.config_sha256)
      << ", \"schema\": " << jstr(config_.schema) << "},\n";
  out << "  \"workload\": " << jstr(config_.workload.type) << ",\n";
  if (config_.v2) {
    out << "  \"parameters\": {\"seed\": " << config_.workload.seed
        << "},\n";
  } else {
    out << "  \"parameters\": {\"blocks\": " << config_.workload.blocks
        << ", \"threads\": " << config_.workload.threads
        << ", \"iters\": " << config_.workload.iters
        << ", \"mem_mb\": " << config_.workload.mem_mb
        << ", \"seed\": " << config_.workload.seed << "},\n";
  }
  out << "  \"timestamp_utc\": " << jstr(utc_timestamp()) << ",\n";
  out << "  \"host\": " << jstr(std::string(host_info.sysname) + " " +
                                host_info.release) << ",\n";
  out << "  \"hostname\": " << jstr(hostname) << ",\n";
  out << "  \"gpu_name\": " << jstr(device_prop_.name) << ",\n";
  out << "  \"gpu_architecture\": \"Blackwell (GB10)\",\n";
  out << "  \"compute_capability\": \"" << device_prop_.major << "."
      << device_prop_.minor << "\",\n";
  out << "  \"driver_version\": " << jstr(read_driver_version()) << ",\n";
  out << "  \"cuda_runtime_version\": " << jstr(fourcc(runtime_version))
      << ",\n";
  out << "  \"cupti_api_version\": " << cupti_version << ",\n";
  out << "  \"branch\": " << jstr(branch) << ",\n";
  out << "  \"commit_hash\": " << jstr(commit) << ",\n";
  out << "  \"git_dirty\": " << (dirty ? "true" : "false") << ",\n";
  out << "  \"data_type\": " << jstr(config_.workload.data_type) << ",\n";
  if (config_.v2) {
    // An operator module has several kernels with different launch geometry.
    // A single grid/block pair would misrepresent it; real values are in the
    // Activity trace per kernel.
    out << "  \"grid\": null,\n";
    out << "  \"block\": null,\n";
  } else {
    out << "  \"grid\": [" << config_.workload.blocks << ", 1, 1],\n";
    out << "  \"block\": [" << config_.workload.threads << ", 1, 1],\n";
  }
  out << "  \"stream_count\": " << config_.streams << ",\n";
  out << "  \"streams\": [";
  for (int i = 0; i < config_.streams; ++i) {
    if (i != 0) out << ", ";
    int cupti_id = -1;
    if (i < static_cast<int>(state_.stream_cupti_ids.size())) {
      cupti_id = state_.stream_cupti_ids[static_cast<size_t>(i)];
    }
    const std::string handle =
        i < static_cast<int>(state_.stream_handles.size())
            ? state_.stream_handles[static_cast<size_t>(i)]
            : std::string("destroyed");
    out << "{\"index\": " << i << ", \"handle\": " << jstr(handle)
        << ", \"cupti_stream_id\": " << cupti_id
        << ", \"api\": \"cuptiGetStreamId\", \"mapping_error\": "
        << jstr(state_.stream_mapping_error) << "}";
  }
  out << "],\n";
  out << "  \"execution_mode\": " << jstr(config_.mode) << ",\n";
  out << "  \"workload_description\": " << jstr(info.description) << ",\n";
  out << "  \"operator\": ";
  if (info.operator_json.empty()) {
    out << "null,\n";
  } else {
    out << info.operator_json << ",\n";
  }
  out << "  \"warmup_count\": " << config_.warmup_iterations << ",\n";
  out << "  \"repetitions\": " << state_.resolved_repetitions << ",\n";
  out << "  \"phase_target_ms\": " << config_.phase_target_ms << ",\n";
  out << "  \"profiling_mode\": " << jstr(state_.profiling_mode) << ",\n";
  out << "  \"activity_enabled\": " << (config_.activity ? "true" : "false")
      << ",\n";
  out << "  \"pm_sampling_enabled\": "
      << (config_.pm_sampling ? "true" : "false") << ",\n";
  out << "  \"root_execution\": " << (root ? "true" : "false") << ",\n";
  out << "  \"privilege_mode\": " << jstr(privilege_mode) << ",\n";
  out << "  \"metric_set_version\": " << jstr(config_.metric_set) << ",\n";
  out << "  \"metric_list\": [";
  for (size_t i = 0; i < config_.metric_names.size(); ++i) {
    if (i != 0) out << ", ";
    out << jstr(config_.metric_names[i]);
  }
  out << "],\n";
  out << "  \"metric_list_sha256\": "
      << jstr(config_.metric_names.empty()
                  ? std::string()
                  : metric_list_digest(config_.metric_names))
      << ",\n";
  out << "  \"metrics_file\": " << jstr(config_.metrics_file) << ",\n";
  out << "  \"metrics_file_sha256\": " << jstr(config_.metrics_file_sha256)
      << ",\n";
  out << "  \"config_passes\": " << state_.pm_stats.config_passes << ",\n";
  const uint64_t interval = state_.pm_stats.sampling_interval != 0
                                ? state_.pm_stats.sampling_interval
                                : config_.sampling_interval_ns;
  out << "  \"sampling_interval_ns\": " << interval << ",\n";
  out << "  \"sampling_trigger\": "
      << jstr(state_.pm_stats.trigger_used.empty() ? config_.sampling_trigger
                                                   : state_.pm_stats.trigger_used)
      << ",\n";
  out << "  \"pm_status\": " << jstr(state_.pm_status) << ",\n";
  out << "  \"known_limitations\": [\n";
  out << "    \"PM Sampling is device-level; no per-kernel attribution.\",\n";
  out << "    \"No dram__* metrics exist on GB10; L1TEX/LTS are cache traffic only.\",\n";
  out << "    \"Activity timestamps are raw CUPTI ns; phase boundaries use CLOCK_REALTIME (Phase 0 offset median 0 ns).\",\n";
  out << "    \"Wall times include collection overhead and are upper bounds.\"\n";
  out << "  ],\n";
  out << "  \"command_line\": [";
  for (size_t i = 0; i < argv_.size(); ++i) {
    if (i != 0) out << ", ";
    out << jstr(argv_[i]);
  }
  out << "]\n";
  out << "}\n";
  out.flush();
  if (!out) throw std::runtime_error("failed to write run_metadata.json");
}

void Runner::write_operator_metadata() {
  if (!config_.v2) return;
  const WorkloadInfo info = workload_->info();
  if (info.operator_json.empty()) {
    throw std::runtime_error(
        "operator metadata requested but workload has no operator identity");
  }
  state_.operator_metadata_path =
      state_.out_dir + "/operator_metadata.json";
  std::ofstream out(state_.operator_metadata_path,
                    std::ios::out | std::ios::trunc);
  if (!out) throw std::runtime_error("cannot write operator_metadata.json");
  out << "{\n";
  out << "  \"schema\": \"bubblescope.operator_metadata.v1\",\n";
  out << "  \"run_id\": " << jstr(config_.run_id) << ",\n";
  out << "  \"config_sha256\": " << jstr(config_.config_sha256) << ",\n";
  out << "  \"workload_type\": " << jstr(config_.workload.type) << ",\n";
  out << "  \"operator\": " << info.operator_json << "\n";
  out << "}\n";
  out.flush();
  if (!out) throw std::runtime_error("failed to write operator_metadata.json");
}

void Runner::write_summary(const std::string& status) {
  const WorkloadInfo info = workload_->info();
  uint64_t measurement_ns = 0;
  uint64_t measurement_start = 0;
  uint64_t measurement_end = 0;
  for (const PhaseRow& phase : state_.phases) {
    if (phase.name == "measurement") {
      measurement_start = phase.start_ns;
      measurement_end = phase.end_ns;
      measurement_ns = phase.end_ns - phase.start_ns;
      break;
    }
  }
  const double per_launch_ns =
      state_.resolved_repetitions > 0
          ? static_cast<double>(measurement_ns) / state_.resolved_repetitions
          : 0.0;
  const ActivityRecorderStats& stats = state_.activity_stats;
  const uint64_t activity_span =
      stats.max_end_ns >= stats.min_start_ns && stats.min_start_ns != UINT64_MAX
          ? stats.max_end_ns - stats.min_start_ns
          : 0;

  std::ofstream out(state_.out_dir + "/run_summary.json",
                    std::ios::out | std::ios::trunc);
  if (!out) throw std::runtime_error("cannot write run_summary.json");

  out << "{\n";
  out << "  \"schema\": \"bubblescope.run_summary.v1\",\n";
  out << "  \"status\": " << jstr(status) << ",\n";
  out << "  \"run_id\": " << jstr(config_.run_id) << ",\n";
  out << "  \"config_sha256\": " << jstr(config_.config_sha256) << ",\n";
  out << "  \"metrics_file_sha256\": " << jstr(config_.metrics_file_sha256)
      << ",\n";
  out << "  \"profiling_mode\": " << jstr(state_.profiling_mode) << ",\n";
  out << "  \"timings_ns\": {\"setup\": " << phase_duration("setup")
      << ", \"allocation\": " << phase_duration("allocation")
      << ", \"initialization\": " << phase_duration("initialization")
      << ", \"warmup\": " << phase_duration("warmup")
      << ", \"measurement\": " << measurement_ns
      << ", \"pm_init\": " << state_.pm_init_ns
      << ", \"pm_start\": " << state_.pm_start_cost_ns
      << ", \"pm_stop\": " << state_.pm_stop_ns
      << ", \"pm_decode\": " << state_.pm_decode_ns
      << ", \"pm_csv_write\": " << state_.pm_csv_write_ns
      << ", \"pm_teardown\": " << state_.pm_teardown_ns
      << ", \"activity_flush\": " << state_.activity_flush_ns
      << ", \"activity_csv_write\": " << state_.activity_close_ns
      << ", \"total_wall\": " << state_.total_wall_ns << "},\n";
  out << "  \"measurement_phase\": {\"start_ns\": " << measurement_start
      << ", \"end_ns\": " << measurement_end << ", \"duration_ns\": "
      << measurement_ns << "},\n";
  out << "  \"activity\": {\"enabled\": "
      << (config_.activity ? "true" : "false")
      << ", \"buffers_completed\": " << stats.buffers_completed
      << ", \"records\": " << stats.csv_rows
      << ", \"csv_rows\": " << stats.csv_rows
      << ", \"dropped_records\": " << stats.dropped_records
      << ", \"decode_errors\": " << stats.decode_errors
      << ", \"distinct_streams\": " << stats.streams.size()
      << ", \"span\": " << activity_span << "},\n";
  const std::string pm_trigger =
      state_.pm_stats.trigger_used.empty()
          ? (config_.pm_sampling ? config_.sampling_trigger : std::string("none"))
          : state_.pm_stats.trigger_used;
  const uint64_t pm_interval = state_.pm_stats.sampling_interval != 0
                                   ? state_.pm_stats.sampling_interval
                                   : config_.sampling_interval_ns;
  out << "  \"pm\": {\"enabled\": "
      << (config_.pm_sampling ? "true" : "false")
      << ", \"status\": " << jstr(state_.pm_status)
      << ", \"samples\": " << state_.pm_samples.size()
      << ", \"populated_samples\": " << state_.pm_stats.populated_samples
      << ", \"total_samples\": " << state_.pm_stats.total_samples
      << ", \"overflow\": "
      << (state_.pm_stats.overflow != 0 ? "true" : "false")
      << ", \"config_passes\": " << state_.pm_stats.config_passes
      << ", \"trigger\": " << jstr(pm_trigger)
      << ", \"interval_ns\": " << pm_interval
      << ", \"valid_samples\": " << state_.pm_valid_samples
      << ", \"boundary_samples\": " << state_.pm_boundary_samples
      << ", \"outside_samples\": " << state_.pm_outside_samples
      << ", \"startup_anomaly_samples\": " << state_.pm_startup_samples
      << "},\n";
  out << "  \"workload\": {\"type\": " << jstr(info.type)
      << ", \"blocks\": " << info.blocks << ", \"threads\": "
      << info.threads << ", \"bytes_allocated\": " << info.bytes_allocated
      << ", \"elements\": " << info.elements
      << ", \"repetitions\": " << state_.resolved_repetitions
      << ", \"per_launch_ns_estimate\": " << per_launch_ns << "},\n";
  out << "  \"error\": ";
  if ((state_.pm_status == "blocked" || state_.pm_status == "failed") &&
      !state_.pm_error_call.empty()) {
    out << "{\"call\": " << jstr(state_.pm_error_call) << ", \"code\": "
        << state_.pm_error_code << ", \"string\": "
        << jstr(state_.pm_error_message) << "}\n";
  } else {
    out << "null\n";
  }
  out << "}\n";
  out.flush();
  if (!out) throw std::runtime_error("failed to write run_summary.json");
}

void check_cuda(cudaError_t status, const char* call) {
  if (status != cudaSuccess) {
    throw std::runtime_error(std::string(call) + " failed: " +
                             cudaGetErrorString(status));
  }
}

void usage(const char* argv0) {
  std::fprintf(stderr,
               "usage: %s --config CONFIG.json --out RUN_DIR [--log-dir DIR] "
               "[--force]\n",
               argv0);
}

}  // namespace

int main(int argc, char** argv) {
  std::string config_path;
  std::string out_dir;
  std::string log_dir;
  std::string run_id_override;
  bool force = false;
  bool check_config = false;
  std::vector<std::string> argv_copy;

  for (int i = 0; i < argc; ++i) argv_copy.emplace_back(argv[i]);

  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    if (arg == "--config" && i + 1 < argc) {
      config_path = argv[++i];
    } else if (arg == "--out" && i + 1 < argc) {
      out_dir = argv[++i];
    } else if (arg == "--log-dir" && i + 1 < argc) {
      log_dir = argv[++i];
    } else if (arg == "--run-id" && i + 1 < argc) {
      run_id_override = argv[++i];
    } else if (arg == "--force") {
      force = true;
    } else if (arg == "--check-config") {
      check_config = true;
    } else {
      usage(argv[0]);
      return 5;
    }
  }
  if (config_path.empty() || (!check_config && out_dir.empty())) {
    usage(argv[0]);
    return 5;
  }
  if (log_dir.empty() && !out_dir.empty()) log_dir = out_dir + "/logs";

  try {
    Config config;
    std::string error;
    if (!load_config(config_path, &config, &error)) {
      std::fprintf(stderr, "config error: %s\n", error.c_str());
      return 5;
    }
    if (!run_id_override.empty()) {
      if (!valid_run_id(run_id_override)) {
        std::fprintf(stderr,
                     "config error: --run-id must be 1..128 characters of "
                     "[A-Za-z0-9._-]\n");
        return 5;
      }
      config.run_id = run_id_override;
    }
    if (check_config) {
      std::printf("config OK: schema=%s benchmark=%s workload=%s "
                  "repetitions=%d\n",
                  config.schema.c_str(), config.benchmark.c_str(),
                  config.workload.type.c_str(), config.repetitions);
      return 0;
    }

    if (std::filesystem::exists(out_dir) &&
        !std::filesystem::is_empty(out_dir) && !force) {
      std::fprintf(stderr,
                   "output directory is non-empty: %s (use --force to "
                   "overwrite)\n",
                   out_dir.c_str());
      return 5;
    }

    Runner runner(config, out_dir, log_dir, argv_copy);
    return runner.run();
  } catch (const std::exception& exception) {
    std::fprintf(stderr, "benchmark_runner: %s\n", exception.what());
    return 1;
  }
}
