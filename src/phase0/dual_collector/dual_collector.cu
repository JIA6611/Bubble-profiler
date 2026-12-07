// BubbleScope Phase 0 - dual CUPTI Activity + PM Sampling collector.
//
// Runs Activity tracing and PM Sampling in one process around the controlled
// workload. Activity records are always collected. The PM side attempts the
// full documented sequence; on this host it stops at the counter-availability
// fill with CUPTI_ERROR_INSUFFICIENT_PRIVILEGES, so the run is reported as
// PARTIAL (PM blocked) rather than failed, and no PM samples are invented.
//
// This is the only place where both APIs are used together. PM samples are
// device-level; the summary records attribution_scope=device_level.
//
// Usage: dual_collector --out DIR [--metrics-file FILE] [--reps N]
//        [--gap-us US] [--interval-ns NS] [--trigger auto|time|sysclk]
//        [--max-samples N] [--hw-buffer-mb N]

#include <cupti.h>
#include <cupti_activity.h>
#include <cupti_target.h>
#include <cupti_profiler_target.h>
#include <cupti_profiler_host.h>
#include <cupti_pmsampling.h>
#include <cuda.h>
#include <cuda_runtime.h>

#include "controlled_workload.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <mutex>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

using bubblescope::phase0::WorkloadConfig;
using bubblescope::phase0::run_controlled_workload;

std::string result_string(CUptiResult result) {
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  return text != nullptr ? text : "unknown";
}

struct CuptiCallError : std::runtime_error {
  CuptiCallError(std::string call_name, CUptiResult result)
      : std::runtime_error(call_name), call(std::move(call_name)),
        code(result) {}
  std::string call;
  CUptiResult code;
};

void check(CUptiResult result, const char* call) {
  if (result != CUPTI_SUCCESS) throw CuptiCallError(call, result);
}

#define CUDA_CHECK(call)                                                     \
  do {                                                                       \
    cudaError_t err__ = (call);                                              \
    if (err__ != cudaSuccess) {                                              \
      std::fprintf(stderr, "CUDA error at %s:%d: %s -> %s\n", __FILE__,      \
                   __LINE__, #call, cudaGetErrorString(err__));              \
      throw std::runtime_error("CUDA call failed: " #call);                  \
    }                                                                        \
  } while (0)

constexpr size_t kActivityBufferBytes = 8 * 1024 * 1024;

std::string iso8601_now() {
  const std::time_t now = std::time(nullptr);
  std::tm tm{};
  gmtime_r(&now, &tm);
  char buf[32];
  std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buf;
}

std::string json_escape(const std::string& value) {
  std::string out;
  for (char c : value) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default: out += c;
    }
  }
  return out;
}

std::string csv_escape(const std::string& value) {
  if (value.find_first_of(",\"\n") == std::string::npos) return value;
  std::string out = "\"";
  for (char c : value) {
    if (c == '"') out += '"';
    out += c;
  }
  out += '"';
  return out;
}

std::string quote_csv(const char* text) {
  std::string out = "\"";
  if (text != nullptr) {
    for (const char* p = text; *p != '\0'; ++p) {
      if (*p == '"') {
        out += "\"\"";
      } else if (*p != '\n' && *p != '\r') {
        out += *p;
      }
    }
  }
  out += '"';
  return out;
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

const char* memcpy_kind_name(uint8_t kind) {
  switch (kind) {
    case CUPTI_ACTIVITY_MEMCPY_KIND_UNKNOWN: return "unknown";
    case CUPTI_ACTIVITY_MEMCPY_KIND_HTOH: return "host_to_host";
    case CUPTI_ACTIVITY_MEMCPY_KIND_HTOD: return "host_to_device";
    case CUPTI_ACTIVITY_MEMCPY_KIND_DTOH: return "device_to_host";
    case CUPTI_ACTIVITY_MEMCPY_KIND_HTOA: return "host_to_array";
    case CUPTI_ACTIVITY_MEMCPY_KIND_ATOH: return "array_to_host";
    case CUPTI_ACTIVITY_MEMCPY_KIND_ATOA: return "array_to_array";
    case CUPTI_ACTIVITY_MEMCPY_KIND_ATOD: return "array_to_device";
    case CUPTI_ACTIVITY_MEMCPY_KIND_DTOA: return "device_to_array";
    case CUPTI_ACTIVITY_MEMCPY_KIND_DTOD: return "device_to_device";
    case CUPTI_ACTIVITY_MEMCPY_KIND_PTOP: return "peer_to_peer";
    default: return "other";
  }
}

const char* memory_kind_name(uint16_t kind) {
  switch (kind) {
    case CUPTI_ACTIVITY_MEMORY_KIND_UNKNOWN: return "unknown";
    case CUPTI_ACTIVITY_MEMORY_KIND_PAGEABLE: return "pageable";
    case CUPTI_ACTIVITY_MEMORY_KIND_PINNED: return "pinned";
    case CUPTI_ACTIVITY_MEMORY_KIND_DEVICE: return "device";
    case CUPTI_ACTIVITY_MEMORY_KIND_ARRAY: return "array";
    case CUPTI_ACTIVITY_MEMORY_KIND_MANAGED: return "managed";
    case CUPTI_ACTIVITY_MEMORY_KIND_DEVICE_STATIC: return "device_static";
    case CUPTI_ACTIVITY_MEMORY_KIND_MANAGED_STATIC: return "managed_static";
    default: return "other";
  }
}

struct ActivityState {
  std::mutex mutex;
  std::ofstream csv;
  uint64_t buffers_completed = 0;
  uint64_t kernel_records = 0;
  uint64_t memcpy_records = 0;
  uint64_t memset_records = 0;
  uint64_t dropped_records = 0;
  uint64_t csv_rows = 0;
  uint64_t min_start_ns = UINT64_MAX;
  uint64_t max_end_ns = 0;
  uint64_t kernel_busy_ns = 0;
  std::set<uint32_t> streams;

  void note_span(uint64_t start, uint64_t end) {
    if (start != 0 && start < min_start_ns) min_start_ns = start;
    if (end > max_end_ns) max_end_ns = end;
  }

  void write_kernel(const CUpti_ActivityKernel10& k) {
    const uint64_t duration = k.end >= k.start ? k.end - k.start : 0;
    csv << "kernel," << quote_csv(k.name) << ',' << k.start << ',' << k.end
        << ',' << duration << ',' << k.deviceId << ',' << k.contextId << ','
        << k.streamId << ',' << k.correlationId << ',' << k.gridX << ','
        << k.gridY << ',' << k.gridZ << ',' << k.blockX << ',' << k.blockY << ','
        << k.blockZ << ',' << k.registersPerThread << ','
        << k.staticSharedMemory << ',' << k.dynamicSharedMemory << ",0,,,\n";
    ++kernel_records;
    ++csv_rows;
    kernel_busy_ns += duration;
    streams.insert(k.streamId);
    note_span(k.start, k.end);
  }

  void write_memcpy(const CUpti_ActivityMemcpy6& m) {
    const uint64_t duration = m.end >= m.start ? m.end - m.start : 0;
    csv << "memcpy," << quote_csv(memcpy_kind_name(m.copyKind)) << ','
        << m.start << ',' << m.end << ',' << duration << ',' << m.deviceId
        << ',' << m.contextId << ',' << m.streamId << ',' << m.correlationId
        << ",0,0,0,0,0,0,0,0,0," << m.bytes << ','
        << quote_csv(memcpy_kind_name(m.copyKind)) << ','
        << quote_csv((std::string(memory_kind_name(m.srcKind)) + "->" +
                      memory_kind_name(m.dstKind))
                         .c_str())
        << ",\n";
    ++memcpy_records;
    ++csv_rows;
    streams.insert(m.streamId);
    note_span(m.start, m.end);
  }

  void write_memset(const CUpti_ActivityMemset4& m) {
    const uint64_t duration = m.end >= m.start ? m.end - m.start : 0;
    csv << "memset," << quote_csv("memset") << ',' << m.start << ',' << m.end
        << ',' << duration << ',' << m.deviceId << ',' << m.contextId << ','
        << m.streamId << ',' << m.correlationId
        << ",0,0,0,0,0,0,0,0,0," << m.bytes << ','
        << quote_csv("memset") << ','
        << quote_csv(memory_kind_name(m.memoryKind)) << ",\n";
    ++memset_records;
    ++csv_rows;
    streams.insert(m.streamId);
    note_span(m.start, m.end);
  }
};

ActivityState* g_activity = nullptr;

void CUPTIAPI on_buffer_requested(uint8_t** buffer, size_t* size,
                                  size_t* max_num_records) {
  *size = kActivityBufferBytes;
  *buffer = static_cast<uint8_t*>(std::malloc(*size));
  if (*buffer == nullptr) {
    *size = 0;
    std::fprintf(stderr, "activity buffer allocation failed\n");
  }
  *max_num_records = 0;
}

void CUPTIAPI on_buffer_completed(CUcontext context, uint32_t stream_id,
                                  uint8_t* buffer, size_t size,
                                  size_t valid_size) {
  (void)size;
  if (g_activity == nullptr || buffer == nullptr) {
    std::free(buffer);
    return;
  }
  std::lock_guard<std::mutex> lock(g_activity->mutex);
  ++g_activity->buffers_completed;
  CUpti_Activity* record = nullptr;
  while (true) {
    const CUptiResult res =
        cuptiActivityGetNextRecord(buffer, valid_size, &record);
    if (res == CUPTI_ERROR_MAX_LIMIT_REACHED) break;
    if (res != CUPTI_SUCCESS) {
      std::fprintf(stderr, "cuptiActivityGetNextRecord failed: %s\n",
                   result_string(res).c_str());
      break;
    }
    switch (record->kind) {
      case CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL:
      case CUPTI_ACTIVITY_KIND_KERNEL:
        g_activity->write_kernel(
            *reinterpret_cast<const CUpti_ActivityKernel10*>(record));
        break;
      case CUPTI_ACTIVITY_KIND_MEMCPY:
        g_activity->write_memcpy(
            *reinterpret_cast<const CUpti_ActivityMemcpy6*>(record));
        break;
      case CUPTI_ACTIVITY_KIND_MEMSET:
        g_activity->write_memset(
            *reinterpret_cast<const CUpti_ActivityMemset4*>(record));
        break;
      default:
        break;
    }
  }
  size_t dropped = 0;
  if (cuptiActivityGetNumDroppedRecords(context, stream_id, &dropped) ==
      CUPTI_SUCCESS) {
    g_activity->dropped_records += dropped;
  }
  std::free(buffer);
}

std::vector<std::string> read_metric_names(const std::string& path) {
  std::ifstream in(path);
  if (!in) throw std::runtime_error("cannot open metrics file: " + path);
  std::vector<std::string> names;
  std::string line;
  while (std::getline(in, line)) {
    while (!line.empty() &&
           (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) {
      line.pop_back();
    }
    if (line.empty() || line[0] == '#') continue;
    names.push_back(line);
  }
  if (names.empty()) throw std::runtime_error("metrics file is empty: " + path);
  return names;
}

// Best-effort PM session. setup() stops at the first failure and records the
// stage; the destructor releases whatever was successfully created.
class PmSession {
 public:
  ~PmSession() {
    if (sampler_ != nullptr) {
      CUpti_PmSampling_Disable_Params disable = {
          CUpti_PmSampling_Disable_Params_STRUCT_SIZE};
      disable.pPmSamplingObject = sampler_;
      cuptiPmSamplingDisable(&disable);
    }
    if (host_ != nullptr) {
      CUpti_Profiler_Host_Deinitialize_Params deinit = {
          CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
      deinit.pHostObject = host_;
      cuptiProfilerHostDeinitialize(&deinit);
    }
    if (profiler_initialized_) {
      CUpti_Profiler_DeInitialize_Params deinit = {
          CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
      cuptiProfilerDeInitialize(&deinit);
    }
  }

  void setup(const std::string& metrics_file, const std::string& trigger,
             uint64_t interval_ns, uint64_t max_samples, size_t hw_buffer_mb) {
    metric_names_ = read_metric_names(metrics_file);
    metric_ptrs_.clear();
    for (const auto& name : metric_names_) metric_ptrs_.push_back(name.c_str());
    max_samples_ = max_samples;
    hw_buffer_bytes_ = hw_buffer_mb * 1024 * 1024;

    CUpti_Profiler_Initialize_Params init = {
        CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
    check(cuptiProfilerInitialize(&init), "cuptiProfilerInitialize");
    profiler_initialized_ = true;

    stage_ = "chip_name";
    CUpti_Device_GetChipName_Params chip = {
        CUpti_Device_GetChipName_Params_STRUCT_SIZE};
    chip.deviceIndex = 0;
    check(cuptiDeviceGetChipName(&chip), "cuptiDeviceGetChipName");
    if (chip.pChipName == nullptr) {
      throw std::runtime_error("cuptiDeviceGetChipName returned null");
    }
    chip_name_ = chip.pChipName;

    stage_ = "counter_availability";
    CUpti_PmSampling_GetCounterAvailability_Params avail = {
        CUpti_PmSampling_GetCounterAvailability_Params_STRUCT_SIZE};
    avail.deviceIndex = 0;
    check(cuptiPmSamplingGetCounterAvailability(&avail),
          "cuptiPmSamplingGetCounterAvailability(size)");
    availability_.assign(avail.counterAvailabilityImageSize, 0);
    avail.pCounterAvailabilityImage = availability_.data();
    check(cuptiPmSamplingGetCounterAvailability(&avail),
          "cuptiPmSamplingGetCounterAvailability(fill)");

    stage_ = "host_initialize";
    CUpti_Profiler_Host_Initialize_Params host_init = {
        CUpti_Profiler_Host_Initialize_Params_STRUCT_SIZE};
    host_init.profilerType = CUPTI_PROFILER_TYPE_PM_SAMPLING;
    host_init.pChipName = chip_name_.c_str();
    host_init.pCounterAvailabilityImage = availability_.data();
    check(cuptiProfilerHostInitialize(&host_init),
          "cuptiProfilerHostInitialize");
    host_ = host_init.pHostObject;

    stage_ = "config_image";
    CUpti_Profiler_Host_ConfigAddMetrics_Params add = {
        CUpti_Profiler_Host_ConfigAddMetrics_Params_STRUCT_SIZE};
    add.pHostObject = host_;
    add.ppMetricNames = metric_ptrs_.data();
    add.numMetrics = metric_ptrs_.size();
    check(cuptiProfilerHostConfigAddMetrics(&add),
          "cuptiProfilerHostConfigAddMetrics");

    CUpti_Profiler_Host_GetConfigImageSize_Params image_size = {
        CUpti_Profiler_Host_GetConfigImageSize_Params_STRUCT_SIZE};
    image_size.pHostObject = host_;
    check(cuptiProfilerHostGetConfigImageSize(&image_size),
          "cuptiProfilerHostGetConfigImageSize");
    config_image_.resize(image_size.configImageSize);
    CUpti_Profiler_Host_GetConfigImage_Params image = {
        CUpti_Profiler_Host_GetConfigImage_Params_STRUCT_SIZE};
    image.pHostObject = host_;
    image.pConfigImage = config_image_.data();
    image.configImageSize = config_image_.size();
    check(cuptiProfilerHostGetConfigImage(&image),
          "cuptiProfilerHostGetConfigImage");

    CUpti_Profiler_Host_GetNumOfPasses_Params passes = {
        CUpti_Profiler_Host_GetNumOfPasses_Params_STRUCT_SIZE};
    passes.pConfigImage = config_image_.data();
    passes.configImageSize = config_image_.size();
    check(cuptiProfilerHostGetNumOfPasses(&passes),
          "cuptiProfilerHostGetNumOfPasses");
    config_passes_ = passes.numOfPasses;
    if (config_passes_ != 1) {
      throw std::runtime_error(
          "config requires " + std::to_string(config_passes_) +
          " passes; PM Sampling accepts only 1");
    }

    stage_ = "enable";
    CUpti_PmSampling_Enable_Params enable = {
        CUpti_PmSampling_Enable_Params_STRUCT_SIZE};
    enable.deviceIndex = 0;
    check(cuptiPmSamplingEnable(&enable), "cuptiPmSamplingEnable");
    sampler_ = enable.pPmSamplingObject;

    auto configure = [&](CUpti_PmSampling_TriggerMode mode) {
      CUpti_PmSampling_SetConfig_Params set = {
          CUpti_PmSampling_SetConfig_Params_STRUCT_SIZE};
      set.pPmSamplingObject = sampler_;
      set.configSize = config_image_.size();
      set.pConfig = config_image_.data();
      set.hardwareBufferSize = hw_buffer_bytes_;
      set.samplingInterval = interval_ns;
      set.triggerMode = mode;
      set.hwBufferAppendMode =
          CUPTI_PM_SAMPLING_HARDWARE_BUFFER_APPEND_MODE_KEEP_OLDEST;
      return cuptiPmSamplingSetConfig(&set);
    };

    stage_ = "set_config";
    CUptiResult config_result = CUPTI_ERROR_NOT_SUPPORTED;
    if (trigger == "sysclk") {
      config_result =
          configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL);
      trigger_used_ = "sysclk";
    } else {
      config_result =
          configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_TIME_INTERVAL);
      trigger_used_ = "time";
      if (config_result != CUPTI_SUCCESS && trigger == "auto") {
        config_result =
            configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL);
        trigger_used_ = "sysclk";
      }
    }
    check(config_result, "cuptiPmSamplingSetConfig");
    sampling_interval_ = interval_ns;

    stage_ = "counter_data_image";
    CUpti_PmSampling_GetCounterDataSize_Params data_size = {
        CUpti_PmSampling_GetCounterDataSize_Params_STRUCT_SIZE};
    data_size.pPmSamplingObject = sampler_;
    data_size.pMetricNames = metric_ptrs_.data();
    data_size.numMetrics = metric_ptrs_.size();
    data_size.maxSamples = static_cast<uint32_t>(max_samples_);
    check(cuptiPmSamplingGetCounterDataSize(&data_size),
          "cuptiPmSamplingGetCounterDataSize");
    counter_data_.assign(data_size.counterDataSize, 0);
    CUpti_PmSampling_CounterDataImage_Initialize_Params data_init = {
        CUpti_PmSampling_CounterDataImage_Initialize_Params_STRUCT_SIZE};
    data_init.pPmSamplingObject = sampler_;
    data_init.counterDataSize = counter_data_.size();
    data_init.pCounterData = counter_data_.data();
    check(cuptiPmSamplingCounterDataImageInitialize(&data_init),
          "cuptiPmSamplingCounterDataImageInitialize");
    ready_ = true;
  }

  void start() {
    stage_ = "start";
    CUpti_PmSampling_Start_Params start = {
        CUpti_PmSampling_Start_Params_STRUCT_SIZE};
    start.pPmSamplingObject = sampler_;
    check(cuptiPmSamplingStart(&start), "cuptiPmSamplingStart");
    started_ = true;
  }

  void stop() {
    stage_ = "stop";
    CUpti_PmSampling_Stop_Params stop = {
        CUpti_PmSampling_Stop_Params_STRUCT_SIZE};
    stop.pPmSamplingObject = sampler_;
    check(cuptiPmSamplingStop(&stop), "cuptiPmSamplingStop");
    started_ = false;
    stage_ = "decode";
    CUpti_PmSampling_DecodeData_Params decode = {
        CUpti_PmSampling_DecodeData_Params_STRUCT_SIZE};
    decode.pPmSamplingObject = sampler_;
    decode.pCounterDataImage = counter_data_.data();
    decode.counterDataImageSize = counter_data_.size();
    check(cuptiPmSamplingDecodeData(&decode), "cuptiPmSamplingDecodeData");
    overflow_ = decode.overflow;
    decode_stop_reason_ = static_cast<int>(decode.decodeStopReason);

    CUpti_PmSampling_GetCounterDataInfo_Params info = {
        CUpti_PmSampling_GetCounterDataInfo_Params_STRUCT_SIZE};
    info.pCounterDataImage = counter_data_.data();
    info.counterDataImageSize = counter_data_.size();
    check(cuptiPmSamplingGetCounterDataInfo(&info),
          "cuptiPmSamplingGetCounterDataInfo");
    total_samples_ = info.numTotalSamples;
    populated_samples_ = info.numPopulatedSamples;
    completed_samples_ = info.numCompletedSamples;
  }

  size_t write_csv(const std::string& path) {
    std::ofstream csv(path, std::ios::out | std::ios::trunc);
    if (!csv) throw std::runtime_error("cannot open " + path);
    csv << "sample_index,start_ns,end_ns,duration_ns";
    for (const auto& name : metric_names_) csv << ',' << csv_escape(name);
    csv << '\n';
    size_t rows = 0;
    for (size_t i = 0; i < populated_samples_; ++i) {
      CUpti_PmSampling_CounterData_GetSampleInfo_Params sample = {
          CUpti_PmSampling_CounterData_GetSampleInfo_Params_STRUCT_SIZE};
      sample.pPmSamplingObject = sampler_;
      sample.pCounterDataImage = counter_data_.data();
      sample.counterDataImageSize = counter_data_.size();
      sample.sampleIndex = i;
      check(cuptiPmSamplingCounterDataGetSampleInfo(&sample),
            "cuptiPmSamplingCounterDataGetSampleInfo");
      std::vector<double> values(metric_names_.size());
      CUpti_Profiler_Host_EvaluateToGpuValues_Params eval = {
          CUpti_Profiler_Host_EvaluateToGpuValues_Params_STRUCT_SIZE};
      eval.pHostObject = host_;
      eval.pCounterDataImage = counter_data_.data();
      eval.counterDataImageSize = counter_data_.size();
      eval.ppMetricNames = metric_ptrs_.data();
      eval.numMetrics = metric_ptrs_.size();
      eval.rangeIndex = i;
      eval.pMetricValues = values.data();
      check(cuptiProfilerHostEvaluateToGpuValues(&eval),
            "cuptiProfilerHostEvaluateToGpuValues");
      csv << i << ',' << sample.startTimestamp << ',' << sample.endTimestamp
          << ',' << (sample.endTimestamp - sample.startTimestamp);
      for (double value : values) csv << ',' << std::setprecision(10) << value;
      csv << '\n';
      ++rows;
    }
    csv.flush();
    if (!csv) throw std::runtime_error("failed to flush " + path);
    return rows;
  }

  bool ready() const { return ready_; }
  bool overflow() const { return overflow_ != 0; }
  size_t populated_samples() const { return populated_samples_; }
  size_t total_samples() const { return total_samples_; }
  size_t completed_samples() const { return completed_samples_; }
  size_t config_passes() const { return config_passes_; }
  int decode_stop_reason() const { return decode_stop_reason_; }
  const std::string& trigger_used() const { return trigger_used_; }
  uint64_t sampling_interval() const { return sampling_interval_; }
  const std::string& chip_name() const { return chip_name_; }
  const std::string& stage() const { return stage_; }

 private:
  bool profiler_initialized_ = false;
  bool ready_ = false;
  bool started_ = false;
  CUpti_Profiler_Host_Object* host_ = nullptr;
  CUpti_PmSampling_Object* sampler_ = nullptr;
  std::string chip_name_;
  std::string stage_ = "init";
  std::string trigger_used_;
  std::vector<uint8_t> availability_;
  std::vector<uint8_t> config_image_;
  std::vector<uint8_t> counter_data_;
  std::vector<std::string> metric_names_;
  std::vector<const char*> metric_ptrs_;
  size_t config_passes_ = 0;
  uint64_t sampling_interval_ = 0;
  uint64_t max_samples_ = 0;
  size_t hw_buffer_bytes_ = 0;
  size_t total_samples_ = 0;
  size_t populated_samples_ = 0;
  size_t completed_samples_ = 0;
  uint8_t overflow_ = 0;
  int decode_stop_reason_ = -1;
};

struct Options {
  std::string out_dir;
  std::string metrics_file =
      "data/phase0/processed/pm_sampling_metric_set_v1.txt";
  std::string trigger = "auto";
  WorkloadConfig workload;
  uint64_t interval_ns = 100000;
  uint64_t max_samples = 10000;
  size_t hw_buffer_mb = 16;
};

Options parse_args(int argc, char** argv) {
  Options options;
  auto value = [&](int& i, const char* name) -> const char* {
    if (i + 1 >= argc) {
      throw std::invalid_argument(std::string("missing value for ") + name);
    }
    return argv[++i];
  };
  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    if (arg == "--out") {
      options.out_dir = value(i, "--out");
    } else if (arg == "--metrics-file") {
      options.metrics_file = value(i, "--metrics-file");
    } else if (arg == "--reps") {
      options.workload.reps = std::atoi(value(i, "--reps"));
    } else if (arg == "--gap-us") {
      options.workload.gap_us = std::atoi(value(i, "--gap-us"));
    } else if (arg == "--interval-ns") {
      options.interval_ns = std::strtoull(value(i, "--interval-ns"), nullptr, 10);
    } else if (arg == "--trigger") {
      options.trigger = value(i, "--trigger");
    } else if (arg == "--max-samples") {
      options.max_samples = std::strtoull(value(i, "--max-samples"), nullptr, 10);
    } else if (arg == "--hw-buffer-mb") {
      options.hw_buffer_mb =
          static_cast<size_t>(std::atoi(value(i, "--hw-buffer-mb")));
    } else if (arg == "--help" || arg == "-h") {
      std::cout
          << "usage: dual_collector --out DIR [--metrics-file FILE] [--reps N]\n"
             "       [--gap-us US] [--interval-ns NS] [--trigger auto|time|sysclk]\n"
             "       [--max-samples N] [--hw-buffer-mb N]\n";
      std::exit(0);
    } else {
      throw std::invalid_argument("unknown argument: " + arg);
    }
  }
  if (options.out_dir.empty()) throw std::invalid_argument("--out DIR required");
  if (options.trigger != "auto" && options.trigger != "time" &&
      options.trigger != "sysclk") {
    throw std::invalid_argument("--trigger must be auto, time, or sysclk");
  }
  return options;
}

}  // namespace

int main(int argc, char** argv) {
  Options options;
  try {
    options = parse_args(argc, argv);
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "dual_collector: %s\n", ex.what());
    return 2;
  }

  std::filesystem::create_directories(options.out_dir);
  const std::string activity_path = options.out_dir + "/activity_trace.csv";
  const std::string pm_path = options.out_dir + "/pm_sampling_trace.csv";
  const std::string phase_path = options.out_dir + "/host_phases.csv";
  const std::string summary_path = options.out_dir + "/dual_summary.json";

  try {
    CUDA_CHECK(cudaFree(nullptr));
    cudaDeviceProp device_props{};
    CUDA_CHECK(cudaGetDeviceProperties(&device_props, 0));
    uint32_t cupti_version = 0;
    check(cuptiGetVersion(&cupti_version), "cuptiGetVersion");
    const std::string device_name = device_props.name;
    std::ostringstream cc;
    cc << device_props.major << '.' << device_props.minor;

    ActivityState activity;
    activity.csv.open(activity_path, std::ios::out | std::ios::trunc);
    if (!activity.csv) throw std::runtime_error("cannot open " + activity_path);
    activity.csv
        << "record_type,name,start_ns,end_ns,duration_ns,device_id,"
           "context_id,stream_id,correlation_id,grid_x,grid_y,grid_z,"
           "block_x,block_y,block_z,registers_per_thread,"
           "static_shared_mem_bytes,dynamic_shared_mem_bytes,bytes,"
           "copy_kind,memory_kind\n";

    g_activity = &activity;
    check(cuptiActivityRegisterCallbacks(on_buffer_requested,
                                         on_buffer_completed),
          "cuptiActivityRegisterCallbacks");
    check(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL),
          "cuptiActivityEnable(CONCURRENT_KERNEL)");
    check(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMCPY),
          "cuptiActivityEnable(MEMCPY)");
    check(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMSET),
          "cuptiActivityEnable(MEMSET)");

    PmSession pm;
    std::string pm_status = "OK";
    bool pm_blocked = false;
    std::string pm_error_call;
    std::string pm_error_string;
    int pm_error_code = 0;
    try {
      pm.setup(options.metrics_file, options.trigger, options.interval_ns,
               options.max_samples, options.hw_buffer_mb);
      pm.start();
    } catch (const CuptiCallError& ex) {
      pm_status = ex.code == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES
                      ? "PM_BLOCKED"
                      : "PM_FAILED";
      pm_blocked = ex.code == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES;
      pm_error_call = ex.call;
      pm_error_string = result_string(ex.code);
      pm_error_code = static_cast<int>(ex.code);
      std::fprintf(stderr,
                   "dual_collector: PM setup stopped at %s (%d, %s); "
                   "continuing Activity-only\n",
                   ex.call.c_str(), pm_error_code, pm_error_string.c_str());
    } catch (const std::exception& ex) {
      pm_status = "PM_FAILED";
      pm_error_call = pm.stage();
      pm_error_string = ex.what();
      std::fprintf(stderr,
                   "dual_collector: PM setup failed (%s); continuing "
                   "Activity-only\n",
                   ex.what());
    }

    const auto workload_wall_start = std::chrono::steady_clock::now();
    const auto workload_result =
        run_controlled_workload(options.workload, phase_path);
    CUDA_CHECK(cudaStreamSynchronize(0));

    size_t pm_rows = 0;
    if (pm.ready()) {
      pm.stop();
      if (pm.populated_samples() > 0) {
        pm_rows = pm.write_csv(pm_path);
      }
    }

    check(cuptiActivityFlushAll(CUPTI_ACTIVITY_FLAG_FLUSH_FORCED),
          "cuptiActivityFlushAll");
    const auto workload_wall_end = std::chrono::steady_clock::now();
    const auto collection_wall_ns =
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            workload_wall_end - workload_wall_start)
            .count();
    check(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL),
          "cuptiActivityDisable(CONCURRENT_KERNEL)");
    check(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMCPY),
          "cuptiActivityDisable(MEMCPY)");
    check(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMSET),
          "cuptiActivityDisable(MEMSET)");
    g_activity = nullptr;

    {
      std::lock_guard<std::mutex> lock(activity.mutex);
      activity.csv.flush();
      if (!activity.csv) throw std::runtime_error("failed to flush activity");
      activity.csv.close();
    }

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.dual_summary.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"host\": \"spark-76b8\",\n"
         << "  \"cupti_api_version\": " << cupti_version << ",\n"
         << "  \"device_name\": \"" << json_escape(device_name) << "\",\n"
         << "  \"compute_capability\": \"" << cc.str() << "\",\n"
         << "  \"status\": \"" << (pm.ready() ? "OK" : "PARTIAL_PM_BLOCKED")
         << "\",\n"
         << "  \"dropped_records\": " << activity.dropped_records << ",\n"
         << "  \"csv_rows\": " << activity.csv_rows << ",\n"
         << "  \"collection_wall_ns\": " << collection_wall_ns << ",\n"
         << "  \"records\": {\"kernel\": " << activity.kernel_records
         << ", \"memcpy\": " << activity.memcpy_records
         << ", \"memset\": " << activity.memset_records << "},\n"
         << "  \"activity\": {\"dropped\": " << activity.dropped_records
         << ", \"csv_rows\": " << activity.csv_rows
         << ", \"span\": {\"min_start_ns\": "
         << (activity.min_start_ns == UINT64_MAX ? 0 : activity.min_start_ns)
         << ", \"max_end_ns\": " << activity.max_end_ns << "}},\n"
         << "  \"host_phase_means_ns\": {\"compute\": "
         << workload_result.compute_host_ns_mean << ", \"memory\": "
         << workload_result.memory_host_ns_mean << ", \"gap\": "
         << workload_result.gap_host_ns_mean << "},\n"
         << "  \"span\": {\"min_start_ns\": "
         << (activity.min_start_ns == UINT64_MAX ? 0 : activity.min_start_ns)
         << ", \"max_end_ns\": " << activity.max_end_ns << "},\n"
         << "  \"pm\": {\"status\": \"" << pm_status << "\", \"chip_name\": \""
         << json_escape(pm.chip_name()) << "\", \"stage\": \""
         << json_escape(pm.stage()) << "\", \"blocked\": "
         << (pm_blocked ? "true" : "false") << ", \"error\": {\"call\": \""
         << json_escape(pm_error_call) << "\", \"code\": " << pm_error_code
         << ", \"string\": \"" << json_escape(pm_error_string) << "\"},\n"
         << "         \"trigger_used\": \"" << pm.trigger_used() << "\""
         << ", \"sampling_interval\": " << pm.sampling_interval()
         << ", \"config_passes\": " << pm.config_passes()
         << ", \"samples\": {\"total\": " << pm.total_samples()
         << ", \"populated\": " << pm.populated_samples()
         << ", \"completed\": " << pm.completed_samples() << "}"
         << ", \"overflow\": " << (pm.overflow() ? 1 : 0)
         << ", \"decode_stop_reason\": " << pm.decode_stop_reason()
         << ", \"csv_rows\": " << pm_rows << "},\n"
         << "  \"attribution_scope\": \"device_level\",\n"
         << "  \"timestamp_domain\": \"CUPTI Activity and PM Sampling raw "
            "nanoseconds; relation measured in M5\",\n"
         << "  \"workload\": {\"reps\": " << options.workload.reps
         << ", \"gap_us\": " << options.workload.gap_us
         << ", \"compute_host_ns_mean\": "
         << workload_result.compute_host_ns_mean
         << ", \"memory_host_ns_mean\": "
         << workload_result.memory_host_ns_mean
         << ", \"gap_host_ns_mean\": " << workload_result.gap_host_ns_mean
         << "}\n"
         << "}\n";
    write_atomic(summary_path, json.str());

    std::cout << "dual_collector: activity_kernels=" << activity.kernel_records
              << " dropped=" << activity.dropped_records
              << " pm_status=" << pm_status << " pm_samples="
              << pm.populated_samples() << "\n";
    std::cout << "dual_collector: wrote " << activity_path;
    if (pm_rows > 0) std::cout << ", " << pm_path;
    std::cout << ", " << summary_path << "\n";
    return activity.dropped_records == 0 ? 0 : 5;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "dual_collector: %s\n", ex.what());
    return 1;
  }
}
