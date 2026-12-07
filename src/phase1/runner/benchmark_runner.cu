// BubbleScope Phase 1 - configuration-driven benchmark runner.
//
// Flow:
//   parse config -> CUDA init -> allocate -> initialize -> warmup
//   -> calibrate (if repetitions == 0) -> enable Activity -> post-enable
//   warmup (phase-labelled) -> measurement enqueue loop -> synchronize
//   -> flush/disable Activity -> write outputs -> cleanup
//
// The measured enqueue loop contains no allocation, synchronization, or I/O.
// Phase boundaries use CLOCK_REALTIME; Activity timestamps are raw CUPTI.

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
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "activity_recorder.h"
#include "json_parser.h"
#include "workload.h"

namespace {

using bubblescope::phase1::ActivityRecorder;
using bubblescope::phase1::ActivityRecorderStats;
using bubblescope::phase1::Workload;
using bubblescope::phase1::WorkloadInfo;
using bubblescope::phase1::WorkloadParams;
namespace json = bubblescope::phase1::json;

constexpr const char* kConfigSchema = "bubblescope.benchmark_config.v1";
constexpr int kMaxStreams = 8;

struct Config {
  std::string schema;
  std::string benchmark;
  std::string run_id;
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
  int resolved_repetitions = 0;
  int active_streams = 1;
  std::string profiling_mode;
  std::vector<PhaseRow> phases;
  uint64_t activity_flush_ns = 0;
  uint64_t activity_close_ns = 0;
  ActivityRecorderStats activity_stats;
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

  const json::Value root = json::Value::parse(buffer.str(), error);
  if (!error->empty()) return false;
  if (!root.is_object()) {
    *error = "config root must be an object";
    return false;
  }

  if (!get_required_string(root, "schema", &config->schema, error)) return false;
  if (config->schema != kConfigSchema) {
    *error = "unsupported config schema: " + config->schema;
    return false;
  }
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
  if (config->workload.type != "compute" && config->workload.type != "memory" &&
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

  int64_t value = 0;
  if (!get_optional_int(workload, "blocks", default_blocks, 1, 65535, &value,
                        error)) return false;
  config->workload.blocks = static_cast<int>(value);
  if (!get_optional_int(workload, "threads", default_threads, 1, 1024, &value,
                        error)) return false;
  config->workload.threads = static_cast<int>(value);
  const int64_t max_iters = config->workload.type == "memory" ? 1024 : 100000;
  if (!get_optional_int(workload, "iters", default_iters, 1, max_iters, &value,
                        error)) return false;
  config->workload.iters = static_cast<int>(value);
  if (!get_optional_int(workload, "mem_mb", default_mem_mb, 1, 8192, &value,
                        error)) return false;
  config->workload.mem_mb = static_cast<int>(value);
  if (!get_optional_int(workload, "seed", 1234, 0, (1LL << 31) - 1, &value,
                        error)) return false;
  config->workload.seed = static_cast<uint64_t>(value);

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

  if (!get_optional_int(root, "warmup_iterations", 10, 0, 10000, &value, error)) {
    return false;
  }
  config->warmup_iterations = static_cast<int>(value);
  if (!get_optional_int(root, "repetitions", 10, 0, 1000000, &value, error)) {
    return false;
  }
  config->repetitions = static_cast<int>(value);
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
  if (config->pm_sampling) {
    *error =
        "PM Sampling integration is delivered in P1-M0.4; set "
        "instrumentation.pm_sampling=false for M0.3 runs";
    return false;
  }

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
    state_.profiling_mode = config.activity ? "activity" : "none";
    state_.active_streams = config.streams;
  }

  int run();

 private:
  void log(const std::string& message);
  void begin_phase(const std::string& name);
  void end_phase();
  void calibrate();
  void run_measurement();
  void write_phases_csv();
  void write_metadata();
  void write_summary(const std::string& status);
  uint64_t phase_duration(const std::string& name) const;

  Config config_;
  std::vector<std::string> argv_;
  RunState state_;
  std::ofstream log_;
  cudaStream_t streams_[kMaxStreams] = {};
  std::unique_ptr<Workload> workload_;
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

void Runner::calibrate() {
  if (config_.repetitions != 0) {
    state_.resolved_repetitions = config_.repetitions;
    log("repetitions: explicit " + std::to_string(state_.resolved_repetitions));
    return;
  }

  // Probe with enough launches to amortize the first-sync wake-up cost and
  // round-robin enqueue overhead. A single probe systematically underestimates
  // the repetition count.
  const int probe_count = std::max(10, state_.active_streams * 2);
  const uint64_t target_ns =
      static_cast<uint64_t>(config_.phase_target_ms * 1e6);
  const uint64_t start = monotonic_ns();
  for (int i = 0; i < probe_count; ++i) {
    workload_->enqueue(streams_[i % state_.active_streams]);
  }
  check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize(calibration)");
  const uint64_t elapsed = monotonic_ns() - start;
  if (elapsed == 0) {
    state_.resolved_repetitions = 10;
  } else {
    const double estimate = static_cast<double>(target_ns) *
                            static_cast<double>(probe_count) /
                            static_cast<double>(elapsed);
    state_.resolved_repetitions = static_cast<int>(
        std::min(1000000.0, std::max(10.0, std::round(estimate))));
  }
  log("calibration: probe_launches=" + std::to_string(probe_count) +
      " elapsed_ns=" + std::to_string(elapsed) + " per_launch_ns=" +
      std::to_string(elapsed / static_cast<uint64_t>(probe_count)) +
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
  calibrate();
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

  begin_phase("measurement");
  if (config_.activity) {
    recorder.set_phase_id(state_.phases.back().id);
  }
  run_measurement();
  log("measurement: reps=" + std::to_string(state_.resolved_repetitions) +
      " duration_ns=" + std::to_string(phase_duration("measurement")));

  begin_phase("collection");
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
  const std::string status = dropped ? "FAILED" : "OK";
  write_phases_csv();
  write_metadata();
  write_summary(status);
  log("status=" + status + " total_wall_ns=" +
      std::to_string(state_.total_wall_ns));
  return dropped ? 2 : 0;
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
  const std::string privilege_mode =
      root ? env_or("BUBBLESCOPE_PRIVILEGE_MODE", "root_host") : "nonroot";

  utsname host_info{};
  uname(&host_info);
  char hostname[256] = {0};
  gethostname(hostname, sizeof(hostname));

  std::ofstream out(state_.out_dir + "/run_metadata.json",
                    std::ios::out | std::ios::trunc);
  if (!out) throw std::runtime_error("cannot write run_metadata.json");

  out << "{\n";
  out << "  \"schema\": \"bubblescope.run_metadata.v1\",\n";
  out << "  \"run_id\": " << jstr(config_.run_id) << ",\n";
  out << "  \"benchmark\": " << jstr(config_.benchmark) << ",\n";
  out << "  \"workload\": " << jstr(config_.workload.type) << ",\n";
  out << "  \"parameters\": {\"blocks\": " << config_.workload.blocks
      << ", \"threads\": " << config_.workload.threads
      << ", \"iters\": " << config_.workload.iters
      << ", \"mem_mb\": " << config_.workload.mem_mb
      << ", \"seed\": " << config_.workload.seed << "},\n";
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
  out << "  \"grid\": [" << config_.workload.blocks << ", 1, 1],\n";
  out << "  \"block\": [" << config_.workload.threads << ", 1, 1],\n";
  out << "  \"stream_count\": " << config_.streams << ",\n";
  out << "  \"execution_mode\": " << jstr(config_.mode) << ",\n";
  out << "  \"workload_description\": " << jstr(info.description) << ",\n";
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
  out << "  \"metric_list\": [],\n";
  out << "  \"metric_list_sha256\": \"\",\n";
  out << "  \"config_passes\": 0,\n";
  out << "  \"sampling_interval_ns\": " << config_.sampling_interval_ns
      << ",\n";
  out << "  \"known_limitations\": [\n";
  out << "    \"PM Sampling is device-level; no per-kernel attribution.\",\n";
  out << "    \"No dram__* metrics exist on GB10; L1TEX/LTS are cache traffic only.\",\n";
  out << "    \"Activity timestamps are CUPTI GPU-domain; phase boundaries are CLOCK_REALTIME.\",\n";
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
  out << "  \"profiling_mode\": " << jstr(state_.profiling_mode) << ",\n";
  out << "  \"timings_ns\": {\"setup\": " << phase_duration("setup")
      << ", \"allocation\": " << phase_duration("allocation")
      << ", \"initialization\": " << phase_duration("initialization")
      << ", \"warmup\": " << phase_duration("warmup")
      << ", \"measurement\": " << measurement_ns
      << ", \"pm_start\": 0, \"pm_stop\": 0, \"pm_decode\": 0,"
         " \"pm_csv_write\": 0"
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
      << ", \"distinct_streams\": " << stats.streams.size()
      << ", \"span\": " << activity_span << "},\n";
  out << "  \"pm\": {\"enabled\": false, \"status\": \"disabled\","
         " \"samples\": 0, \"overflow\": false, \"config_passes\": 0,"
         " \"trigger\": \"none\", \"interval_ns\": 0, \"valid_samples\": 0,"
         " \"boundary_samples\": 0, \"outside_samples\": 0,"
         " \"startup_anomaly_samples\": 0},\n";
  out << "  \"workload\": {\"type\": " << jstr(info.type)
      << ", \"blocks\": " << info.blocks << ", \"threads\": "
      << info.threads << ", \"bytes_allocated\": " << info.bytes_allocated
      << ", \"elements\": " << info.elements
      << ", \"repetitions\": " << state_.resolved_repetitions
      << ", \"per_launch_ns_estimate\": " << per_launch_ns << "},\n";
  out << "  \"error\": null\n";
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
  bool force = false;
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
    } else if (arg == "--force") {
      force = true;
    } else {
      usage(argv[0]);
      return 5;
    }
  }
  if (config_path.empty() || out_dir.empty()) {
    usage(argv[0]);
    return 5;
  }
  if (log_dir.empty()) log_dir = out_dir + "/logs";

  try {
    Config config;
    std::string error;
    if (!load_config(config_path, &config, &error)) {
      std::fprintf(stderr, "config error: %s\n", error.c_str());
      return 5;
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
