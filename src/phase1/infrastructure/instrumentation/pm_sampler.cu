// BubbleScope Phase 1 - CUPTI PM Sampling wrapper implementation.
//
// Sequence and error handling follow the verified Phase 0 PM collector. No
// sample is synthesized when setup fails.

#include "pm_sampler.h"

#include <cupti_pmsampling.h>
#include <cupti_profiler_host.h>
#include <cupti_profiler_target.h>
#include <cupti_target.h>
#include <cuda.h>
#include <cuda_runtime.h>

#include <cstdio>
#include <fstream>
#include <utility>

namespace bubblescope {
namespace phase1 {
namespace {

std::string result_string(CUptiResult result) {
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  return text != nullptr ? text : "unknown";
}

void check(CUptiResult result, const char* call) {
  if (result != CUPTI_SUCCESS) {
    throw PmError(call, result);
  }
}

void check_cuda(cudaError_t status, const char* call) {
  if (status != cudaSuccess) {
    throw PmError(std::string(call) + ": " + cudaGetErrorString(status),
                  CUPTI_SUCCESS);
  }
}

}  // namespace

PmError::PmError(std::string call, CUptiResult code)
    : std::runtime_error(call + ": " + result_string(code) + " (" +
                         std::to_string(static_cast<int>(code)) + ")"),
      call_(std::move(call)),
      code_(code) {}

std::vector<std::string> read_pm_metric_file(const std::string& path) {
  std::ifstream input(path);
  if (!input) {
    throw PmError("cannot open metrics file: " + path, CUPTI_SUCCESS);
  }
  std::vector<std::string> names;
  std::string line;
  while (std::getline(input, line)) {
    while (!line.empty() && (line.back() == '\r' || line.back() == ' ' ||
                             line.back() == '\t')) {
      line.pop_back();
    }
    if (line.empty() || line[0] == '#') continue;
    names.push_back(line);
  }
  if (names.empty()) {
    throw PmError("metrics file is empty: " + path, CUPTI_SUCCESS);
  }
  return names;
}

struct PmSampler::Impl {
  CUpti_Profiler_Host_Object* host = nullptr;
  CUpti_PmSampling_Object* sampler = nullptr;
  std::vector<std::string> metrics;
  std::vector<const char*> metric_ptrs;
  std::vector<uint8_t> config_image;
  std::vector<uint8_t> counter_data;
  bool initialized = false;
  bool profiler_initialized = false;
  bool host_initialized = false;
  bool enabled = false;
  PmStats stats;
};

PmSampler::PmSampler() : impl_(std::make_unique<Impl>()) {}

PmSampler::~PmSampler() {
  try {
    cleanup();
  } catch (...) {
  }
}

bool PmSampler::ready() const { return impl_->initialized; }

const PmStats& PmSampler::stats() const { return impl_->stats; }

void PmSampler::initialize(const PmSamplingConfig& config) {
  Impl& state = *impl_;
  if (state.initialized) {
    throw PmError("PM sampler already initialized", CUPTI_SUCCESS);
  }

  state.metrics = read_pm_metric_file(config.metrics_file);
  state.metric_ptrs.clear();
  state.metric_ptrs.reserve(state.metrics.size());
  for (const std::string& name : state.metrics) {
    state.metric_ptrs.push_back(name.c_str());
  }

  CUresult driver = cuInit(0);
  if (driver != CUDA_SUCCESS) {
    throw PmError("cuInit failed", CUPTI_SUCCESS);
  }

  CUpti_Profiler_Initialize_Params profiler_init = {
      CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
  check(cuptiProfilerInitialize(&profiler_init), "cuptiProfilerInitialize");
  state.profiler_initialized = true;

  CUpti_Device_GetChipName_Params chip = {
      CUpti_Device_GetChipName_Params_STRUCT_SIZE};
  chip.deviceIndex = 0;
  check(cuptiDeviceGetChipName(&chip), "cuptiDeviceGetChipName");
  if (chip.pChipName == nullptr) {
    throw PmError("cuptiDeviceGetChipName returned null", CUPTI_SUCCESS);
  }
  state.stats.chip_name = chip.pChipName;

  CUpti_PmSampling_GetCounterAvailability_Params availability = {
      CUpti_PmSampling_GetCounterAvailability_Params_STRUCT_SIZE};
  availability.deviceIndex = 0;
  check(cuptiPmSamplingGetCounterAvailability(&availability),
        "cuptiPmSamplingGetCounterAvailability(size)");
  std::vector<uint8_t> availability_image(
      availability.counterAvailabilityImageSize);
  availability.pCounterAvailabilityImage = availability_image.data();
  check(cuptiPmSamplingGetCounterAvailability(&availability),
        "cuptiPmSamplingGetCounterAvailability(fill)");

  CUpti_Profiler_Host_Initialize_Params host_init = {
      CUpti_Profiler_Host_Initialize_Params_STRUCT_SIZE};
  host_init.profilerType = CUPTI_PROFILER_TYPE_PM_SAMPLING;
  host_init.pChipName = state.stats.chip_name.c_str();
  host_init.pCounterAvailabilityImage = availability_image.data();
  check(cuptiProfilerHostInitialize(&host_init), "cuptiProfilerHostInitialize");
  state.host = host_init.pHostObject;
  state.host_initialized = true;

  CUpti_Profiler_Host_ConfigAddMetrics_Params add = {
      CUpti_Profiler_Host_ConfigAddMetrics_Params_STRUCT_SIZE};
  add.pHostObject = state.host;
  add.ppMetricNames = state.metric_ptrs.data();
  add.numMetrics = state.metric_ptrs.size();
  check(cuptiProfilerHostConfigAddMetrics(&add),
        "cuptiProfilerHostConfigAddMetrics");

  CUpti_Profiler_Host_GetConfigImageSize_Params image_size = {
      CUpti_Profiler_Host_GetConfigImageSize_Params_STRUCT_SIZE};
  image_size.pHostObject = state.host;
  check(cuptiProfilerHostGetConfigImageSize(&image_size),
        "cuptiProfilerHostGetConfigImageSize");
  state.config_image.resize(image_size.configImageSize);
  CUpti_Profiler_Host_GetConfigImage_Params image = {
      CUpti_Profiler_Host_GetConfigImage_Params_STRUCT_SIZE};
  image.pHostObject = state.host;
  image.pConfigImage = state.config_image.data();
  image.configImageSize = state.config_image.size();
  check(cuptiProfilerHostGetConfigImage(&image),
        "cuptiProfilerHostGetConfigImage");

  CUpti_Profiler_Host_GetNumOfPasses_Params passes = {
      CUpti_Profiler_Host_GetNumOfPasses_Params_STRUCT_SIZE};
  passes.pConfigImage = state.config_image.data();
  passes.configImageSize = state.config_image.size();
  check(cuptiProfilerHostGetNumOfPasses(&passes),
        "cuptiProfilerHostGetNumOfPasses");
  state.stats.config_passes = passes.numOfPasses;
  if (state.stats.config_passes != 1) {
    throw PmError("PM config requires " +
                      std::to_string(state.stats.config_passes) +
                      " passes; PM Sampling accepts only 1",
                  CUPTI_SUCCESS);
  }

  // Match the Phase 0 sequence: force context initialization before enabling
  // the sampler.
  check_cuda(cudaFree(nullptr), "cudaFree(0)");

  CUpti_PmSampling_Enable_Params enable = {
      CUpti_PmSampling_Enable_Params_STRUCT_SIZE};
  enable.deviceIndex = 0;
  check(cuptiPmSamplingEnable(&enable), "cuptiPmSamplingEnable");
  state.sampler = enable.pPmSamplingObject;
  state.enabled = true;

  auto configure = [&](CUpti_PmSampling_TriggerMode mode) {
    CUpti_PmSampling_SetConfig_Params set = {
        CUpti_PmSampling_SetConfig_Params_STRUCT_SIZE};
    set.pPmSamplingObject = state.sampler;
    set.configSize = state.config_image.size();
    set.pConfig = state.config_image.data();
    set.hardwareBufferSize = config.hardware_buffer_mb * 1024 * 1024;
    set.samplingInterval = config.interval_ns;
    set.triggerMode = mode;
    set.hwBufferAppendMode =
        CUPTI_PM_SAMPLING_HARDWARE_BUFFER_APPEND_MODE_KEEP_OLDEST;
    return cuptiPmSamplingSetConfig(&set);
  };

  CUptiResult config_result = CUPTI_ERROR_NOT_SUPPORTED;
  if (config.trigger == "sysclk") {
    config_result =
        configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL);
    state.stats.trigger_used = "sysclk";
  } else {
    config_result = configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_TIME_INTERVAL);
    state.stats.trigger_used = "time";
    if (config_result != CUPTI_SUCCESS && config.trigger == "auto") {
      std::fprintf(stderr,
                   "PM Sampling: GPU_TIME_INTERVAL rejected (%s); falling back "
                   "to GPU_SYSCLK_INTERVAL\n",
                   result_string(config_result).c_str());
      config_result =
          configure(CUPTI_PM_SAMPLING_TRIGGER_MODE_GPU_SYSCLK_INTERVAL);
      state.stats.trigger_used = "sysclk";
    }
  }
  check(config_result, "cuptiPmSamplingSetConfig");
  state.stats.sampling_interval = config.interval_ns;

  CUpti_PmSampling_GetCounterDataSize_Params data_size = {
      CUpti_PmSampling_GetCounterDataSize_Params_STRUCT_SIZE};
  data_size.pPmSamplingObject = state.sampler;
  data_size.pMetricNames = state.metric_ptrs.data();
  data_size.numMetrics = state.metric_ptrs.size();
  data_size.maxSamples = config.max_samples;
  check(cuptiPmSamplingGetCounterDataSize(&data_size),
        "cuptiPmSamplingGetCounterDataSize");

  state.counter_data.resize(data_size.counterDataSize);
  CUpti_PmSampling_CounterDataImage_Initialize_Params data_init = {
      CUpti_PmSampling_CounterDataImage_Initialize_Params_STRUCT_SIZE};
  data_init.pPmSamplingObject = state.sampler;
  data_init.counterDataSize = state.counter_data.size();
  data_init.pCounterData = state.counter_data.data();
  check(cuptiPmSamplingCounterDataImageInitialize(&data_init),
        "cuptiPmSamplingCounterDataImageInitialize");

  state.stats.metrics = state.metrics;
  state.initialized = true;
}

void PmSampler::start() {
  if (!impl_->initialized) {
    throw PmError("PM sampler not initialized", CUPTI_SUCCESS);
  }
  CUpti_PmSampling_Start_Params start = {
      CUpti_PmSampling_Start_Params_STRUCT_SIZE};
  start.pPmSamplingObject = impl_->sampler;
  check(cuptiPmSamplingStart(&start), "cuptiPmSamplingStart");
}

void PmSampler::stop() {
  if (!impl_->initialized) {
    throw PmError("PM sampler not initialized", CUPTI_SUCCESS);
  }
  CUpti_PmSampling_Stop_Params stop = {
      CUpti_PmSampling_Stop_Params_STRUCT_SIZE};
  stop.pPmSamplingObject = impl_->sampler;
  check(cuptiPmSamplingStop(&stop), "cuptiPmSamplingStop");
}

void PmSampler::decode(std::vector<PmSample>* samples) {
  Impl& state = *impl_;
  if (!state.initialized) {
    throw PmError("PM sampler not initialized", CUPTI_SUCCESS);
  }

  CUpti_PmSampling_DecodeData_Params decode = {
      CUpti_PmSampling_DecodeData_Params_STRUCT_SIZE};
  decode.pPmSamplingObject = state.sampler;
  decode.pCounterDataImage = state.counter_data.data();
  decode.counterDataImageSize = state.counter_data.size();
  check(cuptiPmSamplingDecodeData(&decode), "cuptiPmSamplingDecodeData");
  state.stats.overflow = decode.overflow;
  state.stats.decode_stop_reason = static_cast<int>(decode.decodeStopReason);

  CUpti_PmSampling_GetCounterDataInfo_Params info = {
      CUpti_PmSampling_GetCounterDataInfo_Params_STRUCT_SIZE};
  info.pCounterDataImage = state.counter_data.data();
  info.counterDataImageSize = state.counter_data.size();
  check(cuptiPmSamplingGetCounterDataInfo(&info),
        "cuptiPmSamplingGetCounterDataInfo");
  state.stats.total_samples = info.numTotalSamples;
  state.stats.populated_samples = info.numPopulatedSamples;
  state.stats.completed_samples = info.numCompletedSamples;

  samples->clear();
  samples->reserve(info.numPopulatedSamples);
  for (size_t i = 0; i < info.numPopulatedSamples; ++i) {
    CUpti_PmSampling_CounterData_GetSampleInfo_Params sample = {
        CUpti_PmSampling_CounterData_GetSampleInfo_Params_STRUCT_SIZE};
    sample.pPmSamplingObject = state.sampler;
    sample.pCounterDataImage = state.counter_data.data();
    sample.counterDataImageSize = state.counter_data.size();
    sample.sampleIndex = static_cast<uint32_t>(i);
    check(cuptiPmSamplingCounterDataGetSampleInfo(&sample),
          "cuptiPmSamplingCounterDataGetSampleInfo");

    PmSample out;
    out.sample_index = static_cast<uint32_t>(i);
    out.start_ns = sample.startTimestamp;
    out.end_ns = sample.endTimestamp;
    out.values.resize(state.metrics.size());
    CUpti_Profiler_Host_EvaluateToGpuValues_Params eval = {
        CUpti_Profiler_Host_EvaluateToGpuValues_Params_STRUCT_SIZE};
    eval.pHostObject = state.host;
    eval.pCounterDataImage = state.counter_data.data();
    eval.counterDataImageSize = state.counter_data.size();
    eval.ppMetricNames = state.metric_ptrs.data();
    eval.numMetrics = state.metric_ptrs.size();
    eval.rangeIndex = static_cast<uint32_t>(i);
    eval.pMetricValues = out.values.data();
    check(cuptiProfilerHostEvaluateToGpuValues(&eval),
          "cuptiProfilerHostEvaluateToGpuValues");
    samples->push_back(std::move(out));
  }
}

void PmSampler::cleanup() {
  Impl& state = *impl_;
  if (state.enabled && state.sampler != nullptr) {
    CUpti_PmSampling_Disable_Params disable = {
        CUpti_PmSampling_Disable_Params_STRUCT_SIZE};
    disable.pPmSamplingObject = state.sampler;
    if (cuptiPmSamplingDisable(&disable) != CUPTI_SUCCESS) {
      std::fprintf(stderr, "PM Sampling: disable failed\n");
    }
    state.sampler = nullptr;
    state.enabled = false;
  }
  if (state.host_initialized && state.host != nullptr) {
    CUpti_Profiler_Host_Deinitialize_Params host_deinit = {
        CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
    host_deinit.pHostObject = state.host;
    if (cuptiProfilerHostDeinitialize(&host_deinit) != CUPTI_SUCCESS) {
      std::fprintf(stderr, "PM Sampling: host deinitialize failed\n");
    }
    state.host = nullptr;
    state.host_initialized = false;
  }
  if (state.profiler_initialized) {
    CUpti_Profiler_DeInitialize_Params deinit = {
        CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
    if (cuptiProfilerDeInitialize(&deinit) != CUPTI_SUCCESS) {
      std::fprintf(stderr, "PM Sampling: profiler deinitialize failed\n");
    }
    state.profiler_initialized = false;
  }
  state.initialized = false;
}

}  // namespace phase1
}  // namespace bubblescope
