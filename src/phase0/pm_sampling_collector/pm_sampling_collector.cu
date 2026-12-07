// BubbleScope Phase 0 - CUPTI PM Sampling collector.
//
// Collects periodic device-level hardware metric samples for the controlled
// Phase 0 workload, using the CUPTI PM Sampling API. Samples are device-level:
// under concurrent kernels they cannot be attributed to a single kernel.
//
// The tool is structured to record its own blocker: on this host the
// counter-availability image fill fails with CUPTI_ERROR_INSUFFICIENT_PRIVILEGES
// (RmProfilingAdminOnly=1). In that case it writes pm_sampling_summary.json with
// status BLOCKED and exits with code 3. It never fabricates samples.
//
// Usage: pm_sampling_collector --out DIR [--metrics-file FILE] [--reps N]
//        [--gap-us US] [--interval-ns NS] [--trigger auto|time|sysclk]
//        [--max-samples N] [--hw-buffer-mb N]

#include <cupti.h>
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
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

using bubblescope::phase0::WorkloadConfig;
using bubblescope::phase0::run_controlled_workload;

struct CuptiCallError : std::runtime_error {
  CuptiCallError(std::string call_name, CUptiResult result)
      : std::runtime_error(call_name), call(std::move(call_name)),
        code(result) {}
  std::string call;
  CUptiResult code;
};

std::string result_string(CUptiResult result) {
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  return text != nullptr ? text : "unknown";
}

void check(CUptiResult result, const char* call) {
  if (result != CUPTI_SUCCESS) {
    throw CuptiCallError(call, result);
  }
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

struct Options {
  std::string out_dir;
  std::string metrics_file =
      "data/phase0/processed/pm_sampling_metric_set_v1.txt";
  std::string trigger = "auto";
  WorkloadConfig workload;
  uint64_t interval_ns = 100000;  // 100 us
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
          << "usage: pm_sampling_collector --out DIR [--metrics-file FILE]\n"
             "       [--reps N] [--gap-us US] [--interval-ns NS]\n"
             "       [--trigger auto|time|sysclk] [--max-samples N]\n"
             "       [--hw-buffer-mb N]\n";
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

struct RunState {
  std::string status = "IN_PROGRESS";
  std::string stage = "init";
  std::string chip_name;
  std::string error_call;
  std::string error_string;
  int error_code = 0;
  bool blocked = false;
  std::string trigger_used;
  uint64_t sampling_interval = 0;
  size_t config_passes = 0;
  size_t num_total_samples = 0;
  size_t num_populated_samples = 0;
  size_t num_completed_samples = 0;
  uint8_t overflow = 0;
  int decode_stop_reason = -1;
  size_t csv_rows = 0;
  uint64_t collection_wall_ns = 0;
  std::vector<std::string> metrics;
};

std::string build_summary_json(const Options& options, const RunState& state,
                               const std::string& workload_phase_path) {
  std::ostringstream json;
  json << "{\n"
       << "  \"schema\": \"bubblescope.pm_sampling_summary.v1\",\n"
       << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
       << "  \"host\": \"spark-76b8\",\n"
       << "  \"status\": \"" << state.status << "\",\n"
       << "  \"stage\": \"" << state.stage << "\",\n"
       << "  \"chip_name\": \"" << json_escape(state.chip_name) << "\",\n"
       << "  \"error\": {\"call\": \"" << json_escape(state.error_call)
       << "\", \"code\": " << state.error_code << ", \"string\": \""
       << json_escape(state.error_string) << "\"},\n"
       << "  \"blocked\": " << (state.blocked ? "true" : "false") << ",\n"
       << "  \"timestamp_domain\": \"CUPTI PM Sampling sample timestamps; "
          "relation to the CUPTI Activity domain is measured in M5\",\n"
       << "  \"attribution_scope\": \"device_level\",\n"
       << "  \"trigger_requested\": \"" << options.trigger << "\",\n"
       << "  \"trigger_used\": \"" << state.trigger_used << "\",\n"
       << "  \"sampling_interval\": " << state.sampling_interval << ",\n"
       << "  \"interval_unit\": \""
       << (state.trigger_used == "sysclk" ? "sysclk_cycles" : "nanoseconds")
       << "\",\n"
       << "  \"hardware_buffer_bytes\": " << options.hw_buffer_mb * 1024 * 1024
       << ",\n"
       << "  \"max_samples\": " << options.max_samples << ",\n"
       << "  \"config_passes\": " << state.config_passes << ",\n"
       << "  \"metric_count\": " << state.metrics.size() << ",\n"
       << "  \"metrics\": [";
  for (size_t i = 0; i < state.metrics.size(); ++i) {
    json << (i == 0 ? "" : ", ") << "\"" << json_escape(state.metrics[i])
         << "\"";
  }
  json << "],\n"
       << "  \"samples\": {\"total\": " << state.num_total_samples
       << ", \"populated\": " << state.num_populated_samples
       << ", \"completed\": " << state.num_completed_samples << "},\n"
       << "  \"hardware_buffer_overflow\": "
       << static_cast<int>(state.overflow) << ",\n"
       << "  \"decode_stop_reason\": " << state.decode_stop_reason << ",\n"
       << "  \"csv_rows\": " << state.csv_rows << ",\n"
       << "  \"collection_wall_ns\": " << state.collection_wall_ns << ",\n"
       << "  \"workload\": {\"reps\": " << options.workload.reps
       << ", \"gap_us\": " << options.workload.gap_us << "},\n"
       << "  \"host_phase_csv\": \"" << json_escape(workload_phase_path)
       << "\"\n"
       << "}\n";
  return json.str();
}

}  // namespace

int main(int argc, char** argv) {
  Options options;
  RunState state;
  try {
    options = parse_args(argc, argv);
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "pm_sampling_collector: %s\n", ex.what());
    return 2;
  }

  std::filesystem::create_directories(options.out_dir);
  const std::string summary_path = options.out_dir + "/pm_sampling_summary.json";
  const std::string trace_path = options.out_dir + "/pm_sampling_trace.csv";
  const std::string phase_path = options.out_dir + "/host_phases.csv";

  try {
    const CUresult drv = cuInit(0);
    if (drv != CUDA_SUCCESS) {
      throw std::runtime_error("cuInit failed");
    }

    state.stage = "profiler_initialize";
    CUpti_Profiler_Initialize_Params profiler_init = {
        CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
    check(cuptiProfilerInitialize(&profiler_init), "cuptiProfilerInitialize");

    state.stage = "chip_name";
    CUpti_Device_GetChipName_Params chip = {
        CUpti_Device_GetChipName_Params_STRUCT_SIZE};
    chip.deviceIndex = 0;
    check(cuptiDeviceGetChipName(&chip), "cuptiDeviceGetChipName");
    if (chip.pChipName == nullptr) {
      throw std::runtime_error("cuptiDeviceGetChipName returned null");
    }
    state.chip_name = chip.pChipName;

    state.metrics = read_metric_names(options.metrics_file);
    std::vector<const char*> metric_ptrs;
    metric_ptrs.reserve(state.metrics.size());
    for (const auto& name : state.metrics) metric_ptrs.push_back(name.c_str());

    // Accessibility query: the size call succeeds without counter privileges,
    // the fill call is where RmProfilingAdminOnly blocks the non-root user.
    state.stage = "counter_availability";
    CUpti_PmSampling_GetCounterAvailability_Params avail = {
        CUpti_PmSampling_GetCounterAvailability_Params_STRUCT_SIZE};
    avail.deviceIndex = 0;
    check(cuptiPmSamplingGetCounterAvailability(&avail),
          "cuptiPmSamplingGetCounterAvailability(size)");
    std::vector<uint8_t> availability(avail.counterAvailabilityImageSize);
    avail.pCounterAvailabilityImage = availability.data();
    check(cuptiPmSamplingGetCounterAvailability(&avail),
          "cuptiPmSamplingGetCounterAvailability(fill)");

    state.stage = "host_initialize";
    CUpti_Profiler_Host_Initialize_Params host_init = {
        CUpti_Profiler_Host_Initialize_Params_STRUCT_SIZE};
    host_init.profilerType = CUPTI_PROFILER_TYPE_PM_SAMPLING;
    host_init.pChipName = state.chip_name.c_str();
    host_init.pCounterAvailabilityImage = availability.data();
    check(cuptiProfilerHostInitialize(&host_init),
          "cuptiProfilerHostInitialize");
    CUpti_Profiler_Host_Object* host = host_init.pHostObject;

    state.stage = "config_image";
    CUpti_Profiler_Host_ConfigAddMetrics_Params add = {
        CUpti_Profiler_Host_ConfigAddMetrics_Params_STRUCT_SIZE};
    add.pHostObject = host;
    add.ppMetricNames = metric_ptrs.data();
    add.numMetrics = metric_ptrs.size();
    check(cuptiProfilerHostConfigAddMetrics(&add),
          "cuptiProfilerHostConfigAddMetrics");

    CUpti_Profiler_Host_GetConfigImageSize_Params image_size = {
        CUpti_Profiler_Host_GetConfigImageSize_Params_STRUCT_SIZE};
    image_size.pHostObject = host;
    check(cuptiProfilerHostGetConfigImageSize(&image_size),
          "cuptiProfilerHostGetConfigImageSize");
    std::vector<uint8_t> config_image(image_size.configImageSize);
    CUpti_Profiler_Host_GetConfigImage_Params image = {
        CUpti_Profiler_Host_GetConfigImage_Params_STRUCT_SIZE};
    image.pHostObject = host;
    image.pConfigImage = config_image.data();
    image.configImageSize = config_image.size();
    check(cuptiProfilerHostGetConfigImage(&image),
          "cuptiProfilerHostGetConfigImage");

    CUpti_Profiler_Host_GetNumOfPasses_Params passes = {
        CUpti_Profiler_Host_GetNumOfPasses_Params_STRUCT_SIZE};
    passes.pConfigImage = config_image.data();
    passes.configImageSize = config_image.size();
    check(cuptiProfilerHostGetNumOfPasses(&passes),
          "cuptiProfilerHostGetNumOfPasses");
    state.config_passes = passes.numOfPasses;
    if (state.config_passes != 1) {
      throw std::runtime_error(
          "config requires " + std::to_string(state.config_passes) +
          " passes; cuptiPmSamplingSetConfig accepts only 1");
    }

    CUDA_CHECK(cudaFree(nullptr));

    state.stage = "enable";
    CUpti_PmSampling_Enable_Params enable = {
        CUpti_PmSampling_Enable_Params_STRUCT_SIZE};
    enable.deviceIndex = 0;
    check(cuptiPmSamplingEnable(&enable), "cuptiPmSamplingEnable");
    CUpti_PmSampling_Object* sampler = enable.pPmSamplingObject;

    auto configure = [&](CUpti_PmSampling_TriggerMode mode) {
      CUpti_PmSampling_SetConfig_Params set = {
          CUpti_PmSampling_SetConfig_Params_STRUCT_SIZE};
      set.pPmSamplingObject = sampler;
      set.configSize = config_image.size();
      set.pConfig = config_image.data();
      set.hardwareBufferSize = options.hw_buffer_mb * 1024 * 1024;
      set.samplingInterval = options.interval_ns;
      set.triggerMode = mode;
      set.hwBufferAppendMode =
          CUPTI_PM_SAMPLING_HARDWARE_BUFFER_APPEND_MODE_KEEP_OLDEST;
      return cuptiPmSamplingSetConfig(&set);
    };

    state.stage = "set_config";
    CUptiResult config_result = CUPTI_ERROR_NOT_SUPPORTED;
    if (options.trigger == "sysclk") {
      config_result = configure(
          CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL);
      state.trigger_used = "sysclk";
    } else {
      config_result =
          configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_TIME_INTERVAL);
      state.trigger_used = "time";
      if (config_result != CUPTI_SUCCESS && options.trigger == "auto") {
        std::fprintf(stderr,
                     "GPU_TIME_INTERVAL rejected (%s); falling back to "
                     "GPU_SYSCLK_INTERVAL\n",
                     result_string(config_result).c_str());
        config_result = configure(
            CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL);
        state.trigger_used = "sysclk";
      }
    }
    check(config_result, "cuptiPmSamplingSetConfig");
    state.sampling_interval = options.interval_ns;

    state.stage = "counter_data_image";
    CUpti_PmSampling_GetCounterDataSize_Params data_size = {
        CUpti_PmSampling_GetCounterDataSize_Params_STRUCT_SIZE};
    data_size.pPmSamplingObject = sampler;
    data_size.pMetricNames = metric_ptrs.data();
    data_size.numMetrics = metric_ptrs.size();
    data_size.maxSamples = static_cast<uint32_t>(options.max_samples);
    check(cuptiPmSamplingGetCounterDataSize(&data_size),
          "cuptiPmSamplingGetCounterDataSize");

    std::vector<uint8_t> counter_data(data_size.counterDataSize);
    CUpti_PmSampling_CounterDataImage_Initialize_Params data_init = {
        CUpti_PmSampling_CounterDataImage_Initialize_Params_STRUCT_SIZE};
    data_init.pPmSamplingObject = sampler;
    data_init.counterDataSize = counter_data.size();
    data_init.pCounterData = counter_data.data();
    check(cuptiPmSamplingCounterDataImageInitialize(&data_init),
          "cuptiPmSamplingCounterDataImageInitialize");

    state.stage = "start";
    CUpti_PmSampling_Start_Params start = {
        CUpti_PmSampling_Start_Params_STRUCT_SIZE};
    start.pPmSamplingObject = sampler;
    check(cuptiPmSamplingStart(&start), "cuptiPmSamplingStart");

    state.stage = "workload";
    const auto workload_wall_start = std::chrono::steady_clock::now();
    const auto workload_result =
        run_controlled_workload(options.workload, phase_path);
    CUDA_CHECK(cudaStreamSynchronize(0));

    state.stage = "stop";
    CUpti_PmSampling_Stop_Params stop = {
        CUpti_PmSampling_Stop_Params_STRUCT_SIZE};
    stop.pPmSamplingObject = sampler;
    check(cuptiPmSamplingStop(&stop), "cuptiPmSamplingStop");
    const auto workload_wall_end = std::chrono::steady_clock::now();
    state.collection_wall_ns =
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            workload_wall_end - workload_wall_start)
            .count();

    state.stage = "decode";
    CUpti_PmSampling_DecodeData_Params decode = {
        CUpti_PmSampling_DecodeData_Params_STRUCT_SIZE};
    decode.pPmSamplingObject = sampler;
    decode.pCounterDataImage = counter_data.data();
    decode.counterDataImageSize = counter_data.size();
    check(cuptiPmSamplingDecodeData(&decode), "cuptiPmSamplingDecodeData");
    state.overflow = decode.overflow;
    state.decode_stop_reason = static_cast<int>(decode.decodeStopReason);

    CUpti_PmSampling_GetCounterDataInfo_Params info = {
        CUpti_PmSampling_GetCounterDataInfo_Params_STRUCT_SIZE};
    info.pCounterDataImage = counter_data.data();
    info.counterDataImageSize = counter_data.size();
    check(cuptiPmSamplingGetCounterDataInfo(&info),
          "cuptiPmSamplingGetCounterDataInfo");
    state.num_total_samples = info.numTotalSamples;
    state.num_populated_samples = info.numPopulatedSamples;
    state.num_completed_samples = info.numCompletedSamples;

    std::ofstream csv(trace_path, std::ios::out | std::ios::trunc);
    if (!csv) throw std::runtime_error("cannot open " + trace_path);
    csv << "sample_index,start_ns,end_ns,duration_ns";
    for (const auto& name : state.metrics) csv << ',' << csv_escape(name);
    csv << '\n';

    for (size_t i = 0; i < info.numPopulatedSamples; ++i) {
      CUpti_PmSampling_CounterData_GetSampleInfo_Params sample = {
          CUpti_PmSampling_CounterData_GetSampleInfo_Params_STRUCT_SIZE};
      sample.pPmSamplingObject = sampler;
      sample.pCounterDataImage = counter_data.data();
      sample.counterDataImageSize = counter_data.size();
      sample.sampleIndex = i;
      check(cuptiPmSamplingCounterDataGetSampleInfo(&sample),
            "cuptiPmSamplingCounterDataGetSampleInfo");

      std::vector<double> values(state.metrics.size());
      CUpti_Profiler_Host_EvaluateToGpuValues_Params eval = {
          CUpti_Profiler_Host_EvaluateToGpuValues_Params_STRUCT_SIZE};
      eval.pHostObject = host;
      eval.pCounterDataImage = counter_data.data();
      eval.counterDataImageSize = counter_data.size();
      eval.ppMetricNames = metric_ptrs.data();
      eval.numMetrics = metric_ptrs.size();
      eval.rangeIndex = i;
      eval.pMetricValues = values.data();
      check(cuptiProfilerHostEvaluateToGpuValues(&eval),
            "cuptiProfilerHostEvaluateToGpuValues");

      csv << i << ',' << sample.startTimestamp << ',' << sample.endTimestamp
          << ',' << (sample.endTimestamp - sample.startTimestamp);
      for (double value : values) {
        csv << ',' << std::setprecision(10) << value;
      }
      csv << '\n';
      ++state.csv_rows;
    }
    csv.flush();
    if (!csv) throw std::runtime_error("failed to flush " + trace_path);
    csv.close();

    state.stage = "cleanup";
    CUpti_PmSampling_Disable_Params disable = {
        CUpti_PmSampling_Disable_Params_STRUCT_SIZE};
    disable.pPmSamplingObject = sampler;
    check(cuptiPmSamplingDisable(&disable), "cuptiPmSamplingDisable");

    CUpti_Profiler_Host_Deinitialize_Params host_deinit = {
        CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
    host_deinit.pHostObject = host;
    check(cuptiProfilerHostDeinitialize(&host_deinit),
          "cuptiProfilerHostDeinitialize");

    CUpti_Profiler_DeInitialize_Params deinit = {
        CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
    check(cuptiProfilerDeInitialize(&deinit), "cuptiProfilerDeInitialize");

    state.status = "OK";
    write_atomic(summary_path,
                 build_summary_json(options, state, phase_path));

    std::cout << "pm_sampling_collector: samples="
              << state.num_populated_samples << " rows=" << state.csv_rows
              << " trigger=" << state.trigger_used
              << " interval=" << state.sampling_interval
              << " overflow=" << static_cast<int>(state.overflow) << "\n";
    std::cout << "pm_sampling_collector: wrote " << trace_path << "\n";
    return state.overflow == 0 ? 0 : 4;
  } catch (const CuptiCallError& ex) {
    state.status =
        ex.code == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES ? "BLOCKED" : "FAILED";
    state.blocked = ex.code == CUPTI_ERROR_INSUFFICIENT_PRIVILEGES;
    state.error_call = ex.call;
    state.error_code = static_cast<int>(ex.code);
    state.error_string = result_string(ex.code);
    try {
      write_atomic(summary_path,
                   build_summary_json(options, state, phase_path));
    } catch (const std::exception& write_error) {
      std::fprintf(stderr, "failed to write summary: %s\n", write_error.what());
    }
    std::fprintf(stderr, "pm_sampling_collector: %s failed: %d (%s) at stage %s\n",
                 ex.call.c_str(), state.error_code, state.error_string.c_str(),
                 state.stage.c_str());
    std::fprintf(stderr, "pm_sampling_collector: status=%s\n",
                 state.status.c_str());
    return state.blocked ? 3 : 1;
  } catch (const std::exception& ex) {
    state.status = "FAILED";
    state.error_call = state.stage;
    state.error_string = ex.what();
    try {
      write_atomic(summary_path,
                   build_summary_json(options, state, phase_path));
    } catch (...) {
    }
    std::fprintf(stderr, "pm_sampling_collector: %s\n", ex.what());
    return 1;
  }
}
