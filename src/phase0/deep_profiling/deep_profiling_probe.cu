// BubbleScope Phase 0 - PC Sampling / Range Profiling runtime probe.
//
// Device support for PC_SAMPLING and RANGE_PROFILING was checked in M2 via
// cuptiProfilerDeviceSupported. This probe tests whether the current user can
// actually start the corresponding counter path on GB10.
//
// It performs the smallest calls that cross the permission boundary:
//   - cuptiPCSamplingEnable on a live CUcontext, then Disable on success;
//   - cuptiProfilerGetCounterAvailability size query and fill.
//
// It writes a JSON report and exits 0 whenever the probe itself ran, even if
// profiling is denied; the denial is the result.

#include <cupti.h>
#include <cupti_pcsampling.h>
#include <cupti_profiler_target.h>
#include <cupti_target.h>
#include <cuda.h>
#include <cuda_runtime.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

const char* result_name(CUptiResult result) {
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  return text != nullptr ? text : "UNKNOWN";
}

struct Outcome {
  int code = -1;
  std::string string = "NOT_CALLED";
};

Outcome outcome(CUptiResult result) {
  Outcome out;
  out.code = static_cast<int>(result);
  out.string = result_name(result);
  return out;
}

std::string iso8601_now() {
  const std::time_t now = std::time(nullptr);
  std::tm tm{};
  gmtime_r(&now, &tm);
  char buf[32];
  std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buf;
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

std::string json_outcome(const Outcome& o) {
  std::ostringstream out;
  out << "{\"code\": " << o.code << ", \"string\": \"" << o.string << "\"}";
  return out.str();
}

// Enough arithmetic to generate PC samples, and a data-dependent store so the
// compiler cannot remove the loop.
__global__ void pc_probe_kernel(float* out, int iters) {
  float x = static_cast<float>(threadIdx.x) * 1.0e-7f + 0.125f;
  float y = x + 0.25f;
#pragma unroll 1
  for (int i = 0; i < iters; ++i) {
    x = fmaf(x, 1.0000001f, 1.0e-7f);
    y = fmaf(y, 1.0000001f, 1.0e-7f);
  }
  if (x + y == 12345.678f) out[threadIdx.x] = x + y;
}

struct PcRuntimeResult {
  Outcome configured;
  Outcome started;
  Outcome stopped;
  Outcome got_data;
  uint64_t total_samples = 0;
  uint64_t dropped_samples = 0;
  uint64_t non_user_samples = 0;
  size_t total_pcs = 0;
  size_t remaining_pcs = 0;
  bool hardware_buffer_full = false;
  size_t stall_reason_count = 0;
  std::string first_function;
  uint32_t first_function_samples = 0;
};

}  // namespace

int main(int argc, char** argv) {
  std::string out_path;
  bool run_pc = true;
  bool run_range = true;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--json") == 0 && i + 1 < argc) {
      out_path = argv[++i];
    } else if (std::strcmp(argv[i], "--skip-pc") == 0) {
      run_pc = false;
    } else if (std::strcmp(argv[i], "--skip-range") == 0) {
      run_range = false;
    } else {
      std::fprintf(stderr,
                   "usage: %s [--json PATH] [--skip-pc] [--skip-range]\n",
                   argv[0]);
      return 2;
    }
  }

  try {
    CUresult cuda_result = cuInit(0);
    if (cuda_result != CUDA_SUCCESS) {
      throw std::runtime_error("cuInit failed: " +
                               std::to_string(cuda_result));
    }
    // Use the runtime's primary context so CUPTI and kernel launches agree.
    cudaError_t runtime_result = cudaFree(nullptr);
    if (runtime_result != cudaSuccess) {
      throw std::runtime_error(std::string("cudaFree(0) failed: ") +
                               cudaGetErrorString(runtime_result));
    }
    CUcontext context = nullptr;
    cuda_result = cuCtxGetCurrent(&context);
    if (cuda_result != CUDA_SUCCESS || context == nullptr) {
      throw std::runtime_error("cuCtxGetCurrent failed");
    }

    Outcome pc_enable;
    Outcome pc_disable;
    PcRuntimeResult pc_runtime;
    if (run_pc) {
      CUpti_PCSamplingEnableParams enable{};
      enable.size = CUpti_PCSamplingEnableParamsSize;
      enable.ctx = context;
      const CUptiResult res = cuptiPCSamplingEnable(&enable);
      pc_enable = outcome(res);
      if (res == CUPTI_SUCCESS) {
        size_t num_stall_reasons = 0;
        CUpti_PCSamplingGetNumStallReasonsParams num_params{};
        num_params.size = CUpti_PCSamplingGetNumStallReasonsParamsSize;
        num_params.ctx = context;
        num_params.numStallReasons = &num_stall_reasons;
        const CUptiResult num_res =
            cuptiPCSamplingGetNumStallReasons(&num_params);
        if (num_res == CUPTI_SUCCESS && num_stall_reasons > 0) {
          pc_runtime.stall_reason_count = num_stall_reasons;
          std::vector<char*> names(num_stall_reasons, nullptr);
          std::vector<uint32_t> indices(num_stall_reasons, 0);
          for (size_t i = 0; i < num_stall_reasons; ++i) {
            names[i] = new char[CUPTI_STALL_REASON_STRING_SIZE]();
          }
          CUpti_PCSamplingGetStallReasonsParams reasons{};
          reasons.size = CUpti_PCSamplingGetStallReasonsParamsSize;
          reasons.ctx = context;
          reasons.numStallReasons = num_stall_reasons;
          reasons.stallReasonIndex = indices.data();
          reasons.stallReasons = names.data();
          const CUptiResult reasons_res = cuptiPCSamplingGetStallReasons(&reasons);
          if (reasons_res == CUPTI_SUCCESS) {
            const size_t n_pcs = 4096;
            std::vector<CUpti_PCSamplingPCData> pcs(n_pcs);
            std::vector<std::vector<CUpti_PCSamplingStallReason>> stalls(
                n_pcs, std::vector<CUpti_PCSamplingStallReason>(
                           num_stall_reasons));
            for (size_t i = 0; i < n_pcs; ++i) {
              pcs[i].size = sizeof(CUpti_PCSamplingPCData);
              pcs[i].stallReason = stalls[i].data();
              pcs[i].stallReasonCount = num_stall_reasons;
            }
            CUpti_PCSamplingData data{};
            data.size = sizeof(CUpti_PCSamplingData);
            data.collectNumPcs = n_pcs;
            data.pPcData = pcs.data();

            CUpti_PCSamplingConfigurationInfo sampling_buffer{};
            sampling_buffer.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_SAMPLING_DATA_BUFFER;
            sampling_buffer.attributeData.samplingDataBufferData
                .samplingDataBuffer = &data;
            CUpti_PCSamplingConfigurationInfo collection_mode{};
            collection_mode.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_COLLECTION_MODE;
            collection_mode.attributeData.collectionModeData.collectionMode =
                CUPTI_PC_SAMPLING_COLLECTION_MODE_CONTINUOUS;
            CUpti_PCSamplingConfigurationInfo start_stop{};
            start_stop.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_ENABLE_START_STOP_CONTROL;
            start_stop.attributeData.enableStartStopControlData
                .enableStartStopControl = 1;
            CUpti_PCSamplingConfigurationInfo stall_reason{};
            stall_reason.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_STALL_REASON;
            stall_reason.attributeData.stallReasonData.stallReasonCount =
                num_stall_reasons;
            stall_reason.attributeData.stallReasonData.pStallReasonIndex =
                indices.data();
            CUpti_PCSamplingConfigurationInfo hardware_buffer{};
            hardware_buffer.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_HARDWARE_BUFFER_SIZE;
            hardware_buffer.attributeData.hardwareBufferSizeData
                .hardwareBufferSize = 4u * 1024u * 1024u;
            CUpti_PCSamplingConfigurationInfo scratch_buffer{};
            scratch_buffer.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_SCRATCH_BUFFER_SIZE;
            scratch_buffer.attributeData.scratchBufferSizeData
                .scratchBufferSize = 4u * 1024u * 1024u;

            std::vector<CUpti_PCSamplingConfigurationInfo> attributes = {
                sampling_buffer, collection_mode, start_stop, stall_reason,
                hardware_buffer, scratch_buffer};
            CUpti_PCSamplingConfigurationInfoParams config{};
            config.size = CUpti_PCSamplingConfigurationInfoParamsSize;
            config.ctx = context;
            config.numAttributes = attributes.size();
            config.pPCSamplingConfigurationInfo = attributes.data();
            pc_runtime.configured =
                outcome(cuptiPCSamplingSetConfigurationAttribute(&config));
            if (pc_runtime.configured.code == CUPTI_SUCCESS) {
              CUpti_PCSamplingStartParams start{};
              start.size = CUpti_PCSamplingStartParamsSize;
              start.ctx = context;
              pc_runtime.started = outcome(cuptiPCSamplingStart(&start));
              if (pc_runtime.started.code == CUPTI_SUCCESS) {
                float* out = nullptr;
                cudaMalloc(&out, 512 * sizeof(float));
                for (int launch = 0; launch < 4; ++launch) {
                  pc_probe_kernel<<<512, 256>>>(out, 300000);
                }
                cudaDeviceSynchronize();
                cudaFree(out);
                CUpti_PCSamplingStopParams stop{};
                stop.size = CUpti_PCSamplingStopParamsSize;
                stop.ctx = context;
                pc_runtime.stopped = outcome(cuptiPCSamplingStop(&stop));
                if (pc_runtime.stopped.code == CUPTI_SUCCESS) {
                  CUpti_PCSamplingGetDataParams get_data{};
                  get_data.size = CUpti_PCSamplingGetDataParamsSize;
                  get_data.ctx = context;
                  get_data.pcSamplingData = &data;
                  pc_runtime.got_data =
                      outcome(cuptiPCSamplingGetData(&get_data));
                  pc_runtime.total_samples = data.totalSamples;
                  pc_runtime.dropped_samples = data.droppedSamples;
                  pc_runtime.non_user_samples = data.nonUsrKernelsTotalSamples;
                  pc_runtime.total_pcs = data.totalNumPcs;
                  pc_runtime.remaining_pcs = data.remainingNumPcs;
                  pc_runtime.hardware_buffer_full =
                      data.hardwareBufferFull != 0;
                  if (data.totalNumPcs > 0 &&
                      data.pPcData[0].functionName != nullptr) {
                    pc_runtime.first_function = data.pPcData[0].functionName;
                    for (size_t i = 0;
                         i < data.pPcData[0].stallReasonCount; ++i) {
                      pc_runtime.first_function_samples +=
                          data.pPcData[0].stallReason[i].samples;
                    }
                  }
                }
              }
            }
          }
          for (char* name : names) delete[] name;
        }
        CUpti_PCSamplingDisableParams disable{};
        disable.size = CUpti_PCSamplingDisableParamsSize;
        disable.ctx = context;
        pc_disable = outcome(cuptiPCSamplingDisable(&disable));
      }
    }

    Outcome profiler_init;
    Outcome chip_name;
    Outcome availability_size;
    Outcome availability_fill;
    std::string chip = "";
    size_t availability_bytes = 0;

    if (run_range) {
      CUpti_Profiler_Initialize_Params init = {
          CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
      const CUptiResult res = cuptiProfilerInitialize(&init);
      profiler_init = outcome(res);
      if (res == CUPTI_SUCCESS) {
        CUpti_Device_GetChipName_Params chip_params = {
            CUpti_Device_GetChipName_Params_STRUCT_SIZE};
        chip_params.deviceIndex = 0;
        const CUptiResult chip_res = cuptiDeviceGetChipName(&chip_params);
        chip_name = outcome(chip_res);
        if (chip_res == CUPTI_SUCCESS && chip_params.pChipName != nullptr) {
          chip = chip_params.pChipName;
        }

        CUpti_Profiler_GetCounterAvailability_Params size_params = {
            CUpti_Profiler_GetCounterAvailability_Params_STRUCT_SIZE};
        size_params.ctx = context;
        const CUptiResult size_res =
            cuptiProfilerGetCounterAvailability(&size_params);
        availability_size = outcome(size_res);
        availability_bytes = size_params.counterAvailabilityImageSize;
        if (size_res == CUPTI_SUCCESS && availability_bytes > 0) {
          std::vector<uint8_t> image(availability_bytes, 0);
          CUpti_Profiler_GetCounterAvailability_Params fill_params = {
              CUpti_Profiler_GetCounterAvailability_Params_STRUCT_SIZE};
          fill_params.ctx = context;
          fill_params.counterAvailabilityImageSize = image.size();
          fill_params.pCounterAvailabilityImage = image.data();
          availability_fill =
              outcome(cuptiProfilerGetCounterAvailability(&fill_params));
        }

        CUpti_Profiler_DeInitialize_Params deinit = {
            CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
        cuptiProfilerDeInitialize(&deinit);
      }
    }

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.deep_profiling_probe.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"host\": \"spark-76b8\",\n"
         << "  \"chip_name\": \"" << chip << "\",\n"
         << "  \"pc_sampling\": {\"enable\": " << json_outcome(pc_enable)
         << ", \"configured\": " << json_outcome(pc_runtime.configured)
         << ", \"started\": " << json_outcome(pc_runtime.started)
         << ", \"stopped\": " << json_outcome(pc_runtime.stopped)
         << ", \"get_data\": " << json_outcome(pc_runtime.got_data)
         << ", \"disable\": " << json_outcome(pc_disable)
         << ", \"stall_reason_count\": " << pc_runtime.stall_reason_count
         << ", \"total_samples\": " << pc_runtime.total_samples
         << ", \"dropped_samples\": " << pc_runtime.dropped_samples
         << ", \"non_user_kernel_samples\": " << pc_runtime.non_user_samples
         << ", \"total_pcs\": " << pc_runtime.total_pcs
         << ", \"remaining_pcs\": " << pc_runtime.remaining_pcs
         << ", \"hardware_buffer_full\": "
         << (pc_runtime.hardware_buffer_full ? "true" : "false")
         << ", \"first_function\": \""
         << pc_runtime.first_function << "\", \"first_function_samples\": "
         << pc_runtime.first_function_samples << "},\n"
         << "  \"range_profiling\": {\"profiler_initialize\": "
         << json_outcome(profiler_init) << ", \"chip_name\": "
         << json_outcome(chip_name) << ", \"availability_size\": "
         << json_outcome(availability_size) << ", \"availability_bytes\": "
         << availability_bytes << ", \"availability_fill\": "
         << json_outcome(availability_fill) << "}\n"
         << "}\n";

    if (!out_path.empty()) {
      std::filesystem::path parent =
          std::filesystem::path(out_path).parent_path();
      if (!parent.empty()) std::filesystem::create_directories(parent);
      write_atomic(out_path, json.str());
    }
    std::cout << json.str();
    return 0;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "deep_profiling_probe: %s\n", ex.what());
    return 1;
  }
}
