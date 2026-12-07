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
__global__ void pc_vector_add(const int* a, const int* b, int* c, int n) {
  const int i = blockDim.x * blockIdx.x + threadIdx.x;
  if (i < n) c[i] = a[i] + b[i];
}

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
  std::string runtime_error;
  std::string config_status;
  std::string first_function;
  uint32_t first_function_samples = 0;
};

}  // namespace

int main(int argc, char** argv) {
  std::string out_path;
  bool run_pc = true;
  bool run_range = true;
  size_t pc_capacity = 16384;
  size_t pc_hw_mb = 8;
  size_t pc_scratch_mb = 8;
  int pc_launches = 1;
  int pc_iters = 20000;
  int pc_blocks = 64;
  bool pc_serialized = false;
  bool pc_no_config = false;
  bool pc_minimal_config = false;
  bool pc_vector_workload = false;
  uint32_t pc_period = 0;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--json") == 0 && i + 1 < argc) {
      out_path = argv[++i];
    } else if (std::strcmp(argv[i], "--skip-pc") == 0) {
      run_pc = false;
    } else if (std::strcmp(argv[i], "--skip-range") == 0) {
      run_range = false;
    } else if (std::strcmp(argv[i], "--pc-capacity") == 0 && i + 1 < argc) {
      pc_capacity = std::strtoull(argv[++i], nullptr, 10);
    } else if (std::strcmp(argv[i], "--pc-hw-mb") == 0 && i + 1 < argc) {
      pc_hw_mb = std::strtoull(argv[++i], nullptr, 10);
    } else if (std::strcmp(argv[i], "--pc-scratch-mb") == 0 && i + 1 < argc) {
      pc_scratch_mb = std::strtoull(argv[++i], nullptr, 10);
    } else if (std::strcmp(argv[i], "--pc-launches") == 0 && i + 1 < argc) {
      pc_launches = std::atoi(argv[++i]);
    } else if (std::strcmp(argv[i], "--pc-iters") == 0 && i + 1 < argc) {
      pc_iters = std::atoi(argv[++i]);
    } else if (std::strcmp(argv[i], "--pc-blocks") == 0 && i + 1 < argc) {
      pc_blocks = std::atoi(argv[++i]);
    } else if (std::strcmp(argv[i], "--pc-no-config") == 0) {
      pc_no_config = true;
    } else if (std::strcmp(argv[i], "--pc-minimal-config") == 0) {
      pc_minimal_config = true;
    } else if (std::strcmp(argv[i], "--pc-vector") == 0) {
      pc_vector_workload = true;
    } else if (std::strcmp(argv[i], "--pc-period") == 0 && i + 1 < argc) {
      pc_period = std::strtoul(argv[++i], nullptr, 10);
    } else if (std::strcmp(argv[i], "--pc-mode") == 0 && i + 1 < argc) {
      const std::string mode = argv[++i];
      if (mode == "serialized") {
        pc_serialized = true;
      } else if (mode != "continuous") {
        std::fprintf(stderr, "invalid --pc-mode %s\n", mode.c_str());
        return 2;
      }
    } else {
      std::fprintf(stderr,
                   "usage: %s [--json PATH] [--skip-pc] [--skip-range]\n"
                   "       [--pc-capacity N] [--pc-hw-mb N] "
                   "[--pc-scratch-mb N]\n"
                   "       [--pc-launches N] [--pc-iters N] [--pc-blocks N]\n"
                   "       [--pc-mode continuous|serialized] [--pc-no-config]\n"
                   "       [--pc-minimal-config] [--pc-vector]\n",
                   argv[0]);
      return 2;
    }
  }

  if (pc_capacity == 0 || pc_hw_mb == 0 || pc_scratch_mb == 0 ||
      pc_launches < 1 || pc_iters < 1 || pc_blocks < 1 ||
      (pc_period != 0 && (pc_period < 5 || pc_period > 31))) {
    std::fprintf(stderr, "invalid PC sampling probe configuration\n");
    return 2;
  }

  try {
    CUresult cuda_result = cuInit(0);
    if (cuda_result != CUDA_SUCCESS) {
      throw std::runtime_error("cuInit failed: " +
                               std::to_string(cuda_result));
    }
    Outcome profiler_init;
    Outcome pc_device_supported;
    int pc_is_supported = -1;
    if (run_pc) {
      // The upstream sample initializes the profiler and checks device
      // support before creating the profiling context.
      int init_device = 0;
      cudaGetDevice(&init_device);
      CUpti_Profiler_Initialize_Params init = {
          CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
      profiler_init = outcome(cuptiProfilerInitialize(&init));
      if (profiler_init.code == CUPTI_SUCCESS) {
        CUpti_Profiler_DeviceSupported_Params support = {
            CUpti_Profiler_DeviceSupported_Params_STRUCT_SIZE};
        support.cuDevice = init_device;
        support.api = CUPTI_PROFILER_PC_SAMPLING;
        pc_device_supported = outcome(cuptiProfilerDeviceSupported(&support));
        pc_is_supported = static_cast<int>(support.isSupported);
      }
    }
    CUcontext context = nullptr;
    CUcontext created_context = nullptr;
    if (run_pc) {
      // Mirror the upstream start/stop PC sampling sample: initialize the
      // runtime device selection, then create an explicit context and launch
      // the PC-sampled kernels on it. Primary-context PC sampling on GB10
      // starts successfully but returns zero samples.
      int device = 0;
      cudaError_t device_result = cudaGetDevice(&device);
      if (device_result != cudaSuccess) {
        throw std::runtime_error(std::string("cudaGetDevice failed: ") +
                                 cudaGetErrorString(device_result));
      }
      CUcontext current_context = nullptr;
      cuCtxGetCurrent(&current_context);
      CUdevice cu_device = 0;
      cuda_result = cuDeviceGet(&cu_device, device);
      if (cuda_result != CUDA_SUCCESS) {
        throw std::runtime_error("cuDeviceGet failed");
      }
      cuda_result = cuCtxCreate(&created_context, nullptr, 0, cu_device);
      if (cuda_result != CUDA_SUCCESS || created_context == nullptr) {
        throw std::runtime_error("cuCtxCreate failed");
      }
      context = created_context;
    } else {
      cudaError_t runtime_result = cudaFree(nullptr);
      if (runtime_result != cudaSuccess) {
        throw std::runtime_error(std::string("cudaFree(0) failed: ") +
                                 cudaGetErrorString(runtime_result));
      }
      cuda_result = cuCtxGetCurrent(&context);
      if (cuda_result != CUDA_SUCCESS || context == nullptr) {
        throw std::runtime_error("cuCtxGetCurrent failed");
      }
    }

    Outcome pc_enable;
    Outcome pc_disable;
    PcRuntimeResult pc_runtime;
    if (run_pc) {
      float* pc_out = nullptr;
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
            indices[i] = static_cast<uint32_t>(i);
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
            const size_t n_pcs = pc_capacity;
            std::vector<CUpti_PCSamplingPCData> pcs(n_pcs);
            std::vector<std::vector<CUpti_PCSamplingStallReason>> stalls(
                n_pcs, std::vector<CUpti_PCSamplingStallReason>(
                           num_stall_reasons));
            for (size_t i = 0; i < n_pcs; ++i) {
              pcs[i].stallReason = stalls[i].data();
            }
            CUpti_PCSamplingData data;
            data.size = sizeof(CUpti_PCSamplingData);
            data.collectNumPcs = n_pcs;
            data.pPcData = pcs.data();

            // The configured sampling buffer and the GetData output must be
            // distinct objects (upstream sample behavior). Sharing one object
            // yields zero samples on GB10.
            std::vector<CUpti_PCSamplingPCData> config_pcs(n_pcs);
            std::vector<std::vector<CUpti_PCSamplingStallReason>> config_stalls(
                n_pcs, std::vector<CUpti_PCSamplingStallReason>(
                           num_stall_reasons));
            for (size_t i = 0; i < n_pcs; ++i) {
              config_pcs[i].stallReason = config_stalls[i].data();
            }
            CUpti_PCSamplingData config_data;
            config_data.size = sizeof(CUpti_PCSamplingData);
            config_data.collectNumPcs = n_pcs;
            config_data.pPcData = config_pcs.data();

            CUpti_PCSamplingConfigurationInfo sampling_buffer{};
            sampling_buffer.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_SAMPLING_DATA_BUFFER;
            sampling_buffer.attributeData.samplingDataBufferData
                .samplingDataBuffer = &config_data;
            CUpti_PCSamplingConfigurationInfo collection_mode{};
            collection_mode.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_COLLECTION_MODE;
            collection_mode.attributeData.collectionModeData.collectionMode =
                pc_serialized
                    ? CUPTI_PC_SAMPLING_COLLECTION_MODE_KERNEL_SERIALIZED
                    : CUPTI_PC_SAMPLING_COLLECTION_MODE_CONTINUOUS;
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
                .hardwareBufferSize = pc_hw_mb * 1024u * 1024u;
            CUpti_PCSamplingConfigurationInfo scratch_buffer{};
            scratch_buffer.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_SCRATCH_BUFFER_SIZE;
            scratch_buffer.attributeData.scratchBufferSizeData
                .scratchBufferSize = pc_scratch_mb * 1024u * 1024u;

            CUpti_PCSamplingConfigurationInfo sampling_period{};
            sampling_period.attributeType =
                CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_SAMPLING_PERIOD;
            sampling_period.attributeData.samplingPeriodData.samplingPeriod =
                pc_period;
            std::vector<CUpti_PCSamplingConfigurationInfo> attributes;
            if (pc_minimal_config) {
              attributes = {start_stop, sampling_buffer};
            } else {
              attributes = {sampling_buffer, collection_mode, start_stop,
                            stall_reason, hardware_buffer, scratch_buffer};
              if (pc_period != 0) attributes.push_back(sampling_period);
            }
            CUpti_PCSamplingConfigurationInfoParams config{};
            config.size = CUpti_PCSamplingConfigurationInfoParamsSize;
            config.ctx = context;
            config.numAttributes = attributes.size();
            config.pPCSamplingConfigurationInfo = attributes.data();
            if (pc_no_config) {
              pc_runtime.configured = outcome(CUPTI_SUCCESS);
            } else {
              pc_runtime.configured =
                  outcome(cuptiPCSamplingSetConfigurationAttribute(&config));
              for (const auto& attribute : attributes) {
                pc_runtime.config_status +=
                    std::to_string(static_cast<int>(attribute.attributeType)) +
                    ":" +
                    std::to_string(static_cast<int>(attribute.attributeStatus)) +
                    ",";
              }
            }
            if (pc_runtime.configured.code == CUPTI_SUCCESS) {
              // Mirror the upstream sample: one kernel outside the sampling
              // range, after configuration and immediately before Start.
              cudaMalloc(&pc_out, 512 * sizeof(float));
              pc_probe_kernel<<<64, 256>>>(pc_out, 1000);
              cudaDeviceSynchronize();
              CUpti_PCSamplingStartParams start{};
              start.size = CUpti_PCSamplingStartParamsSize;
              start.ctx = context;
              pc_runtime.started = outcome(cuptiPCSamplingStart(&start));
              if (pc_runtime.started.code == CUPTI_SUCCESS) {
                cudaError_t launch_error = cudaGetLastError();
                if (launch_error != cudaSuccess) {
                  pc_runtime.runtime_error = cudaGetErrorString(launch_error);
                }
                if (pc_vector_workload) {
                  const int n = 32000;
                  int* a = nullptr;
                  int* b = nullptr;
                  int* c = nullptr;
                  cudaMalloc(&a, n * sizeof(int));
                  cudaMalloc(&b, n * sizeof(int));
                  cudaMalloc(&c, n * sizeof(int));
                  cudaMemset(a, 0, n * sizeof(int));
                  cudaMemset(b, 0, n * sizeof(int));
                  for (int launch = 0; launch < pc_launches; ++launch) {
                    pc_vector_add<<<125, 256>>>(a, b, c, n);
                  }
                  cudaDeviceSynchronize();
                  cudaFree(a);
                  cudaFree(b);
                  cudaFree(c);
                } else {
                  for (int launch = 0; launch < pc_launches; ++launch) {
                    pc_probe_kernel<<<pc_blocks, 256>>>(pc_out, pc_iters);
                  }
                  cudaDeviceSynchronize();
                }
                cudaError_t work_error = cudaDeviceSynchronize();
                if (work_error != cudaSuccess) {
                  pc_runtime.runtime_error = cudaGetErrorString(work_error);
                }
                cudaError_t last_error = cudaGetLastError();
                if (last_error != cudaSuccess) {
                  pc_runtime.runtime_error = cudaGetErrorString(last_error);
                }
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
      if (pc_out != nullptr) cudaFree(pc_out);
    }

    Outcome chip_name;
    Outcome availability_size;
    Outcome availability_fill;
    std::string chip = "";
    size_t availability_bytes = 0;

    if (run_range) {
      if (profiler_init.code < 0) {
        CUpti_Profiler_Initialize_Params init = {
            CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
        profiler_init = outcome(cuptiProfilerInitialize(&init));
      }
      if (profiler_init.code == CUPTI_SUCCESS) {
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

      }
    }

    if (profiler_init.code == CUPTI_SUCCESS) {
      CUpti_Profiler_DeInitialize_Params deinit = {
          CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
      cuptiProfilerDeInitialize(&deinit);
    }

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.deep_profiling_probe.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"host\": \"spark-76b8\",\n"
         << "  \"chip_name\": \"" << chip << "\",\n"
         << "  \"pc_probe_config\": {\"capacity_pcs\": " << pc_capacity
         << ", \"hardware_buffer_mb\": " << pc_hw_mb
         << ", \"scratch_buffer_mb\": " << pc_scratch_mb
         << ", \"launches\": " << pc_launches << ", \"iters\": " << pc_iters
         << ", \"blocks\": " << pc_blocks << ", \"mode\": \""
         << (pc_serialized ? "kernel_serialized" : "continuous")
         << "\", \"default_config\": " << (pc_no_config ? "true" : "false")
         << ", \"minimal_config\": " << (pc_minimal_config ? "true" : "false")
         << ", \"vector_workload\": " << (pc_vector_workload ? "true" : "false")
         << ", \"sampling_period\": " << pc_period << "},\n"
         << "  \"pc_profiler_init\": " << json_outcome(profiler_init)
         << ",\n  \"pc_device_supported\": "
         << json_outcome(pc_device_supported) << ",\n  \"pc_is_supported\": "
         << pc_is_supported << ",\n"
         << "  \"pc_sampling\": {\"enable\": " << json_outcome(pc_enable)
         << ", \"configured\": " << json_outcome(pc_runtime.configured)
         << ", \"started\": " << json_outcome(pc_runtime.started)
         << ", \"stopped\": " << json_outcome(pc_runtime.stopped)
         << ", \"get_data\": " << json_outcome(pc_runtime.got_data)
         << ", \"disable\": " << json_outcome(pc_disable)
         << ", \"runtime_error\": \"" << pc_runtime.runtime_error << "\""
         << ", \"config_status\": \"" << pc_runtime.config_status << "\""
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
    if (created_context != nullptr) cuCtxDestroy(created_context);
    return 0;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "deep_profiling_probe: %s\n", ex.what());
    return 1;
  }
}
