// BubbleScope Phase 0 - PC Sampling collector.
//
// This follows the CUPTI pc_sampling_start_stop sample flow exactly:
// profiler initialize and device-support check, explicit CUcontext,
// cuptiPCSamplingEnable, stall-reason enumeration, minimal configuration
// (start/stop control + sampling data buffer), Start, kernels, Stop, GetData.
//
// It exists because deep_profiling_probe's richer configuration started
// successfully on GB10 but returned zero samples. This collector keeps the
// upstream sample's proven call sequence and writes the samples as JSON.

#include <cupti_pcsampling.h>
#include <cupti_profiler_target.h>
#include <cuda.h>
#include <cuda_runtime.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr int kCapacity = 100;
constexpr int kArraySize = 32000;
constexpr int kThreads = 256;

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

__global__ void vector_add(const int* a, const int* b, int* c, int n) {
  const int i = blockDim.x * blockIdx.x + threadIdx.x;
  if (i < n) c[i] = a[i] + b[i];
}

__global__ void vector_sub(const int* a, const int* b, int* c, int n) {
  const int i = blockDim.x * blockIdx.x + threadIdx.x;
  if (i < n) c[i] = a[i] - b[i];
}

void check(CUptiResult result, const char* what) {
  if (result == CUPTI_SUCCESS) return;
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  std::ostringstream message;
  message << what << ": " << static_cast<int>(result) << " "
          << (text != nullptr ? text : "UNKNOWN");
  throw std::runtime_error(message.str());
}

void run_vector(bool subtract, int n, int launches, int* host_a, int* host_b,
                int* host_c) {
  const size_t bytes = static_cast<size_t>(n) * sizeof(int);
  int* device_a = nullptr;
  int* device_b = nullptr;
  int* device_c = nullptr;
  if (cudaMalloc(&device_a, bytes) != cudaSuccess ||
      cudaMalloc(&device_b, bytes) != cudaSuccess ||
      cudaMalloc(&device_c, bytes) != cudaSuccess) {
    throw std::runtime_error("cudaMalloc failed");
  }
  if (cudaMemcpy(device_a, host_a, bytes, cudaMemcpyHostToDevice) !=
          cudaSuccess ||
      cudaMemcpy(device_b, host_b, bytes, cudaMemcpyHostToDevice) !=
          cudaSuccess) {
    throw std::runtime_error("cudaMemcpy failed");
  }
  const int blocks = (n + kThreads - 1) / kThreads;
  for (int i = 0; i < launches; ++i) {
    if (subtract) {
      vector_sub<<<blocks, kThreads>>>(device_a, device_b, device_c, n);
    } else {
      vector_add<<<blocks, kThreads>>>(device_a, device_b, device_c, n);
    }
  }
  if (cudaDeviceSynchronize() != cudaSuccess) {
    throw std::runtime_error(std::string("kernel failed: ") +
                             cudaGetErrorString(cudaGetLastError()));
  }
  cudaFree(device_a);
  cudaFree(device_b);
  cudaFree(device_c);
  (void)host_c;
}

}  // namespace

int main(int argc, char** argv) {
  std::string out_path;
  int launches = 2;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--json") == 0 && i + 1 < argc) {
      out_path = argv[++i];
    } else if (std::strcmp(argv[i], "--launches") == 0 && i + 1 < argc) {
      launches = std::atoi(argv[++i]);
    } else {
      std::fprintf(stderr, "usage: %s --json PATH [--launches N]\n", argv[0]);
      return 2;
    }
  }
  if (out_path.empty() || launches < 1) {
    std::fprintf(stderr, "usage: %s --json PATH [--launches N>=1]\n", argv[0]);
    return 2;
  }

  try {
    int device = 0;
    std::string device_name;
    int major = 0;
    int minor = 0;
    cudaGetDevice(&device);
    cudaDeviceGetAttribute(&major, cudaDevAttrComputeCapabilityMajor, device);
    cudaDeviceGetAttribute(&minor, cudaDevAttrComputeCapabilityMinor, device);
    char name[256] = {};
    cuDeviceGetName(name, sizeof(name), device);
    device_name = name;

    CUpti_Profiler_Initialize_Params init = {
        CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
    check(cuptiProfilerInitialize(&init), "cuptiProfilerInitialize");
    CUpti_Profiler_DeviceSupported_Params support = {
        CUpti_Profiler_DeviceSupported_Params_STRUCT_SIZE};
    support.cuDevice = device;
    support.api = CUPTI_PROFILER_PC_SAMPLING;
    check(cuptiProfilerDeviceSupported(&support),
          "cuptiProfilerDeviceSupported");
    if (support.isSupported != CUPTI_PROFILER_CONFIGURATION_SUPPORTED) {
      throw std::runtime_error("PC sampling unsupported on this device");
    }

    CUcontext current = nullptr;
    cuCtxGetCurrent(&current);
    CUcontext context = nullptr;
    CUresult context_result =
        cuCtxCreate(&context, nullptr, 0, static_cast<CUdevice>(device));
    if (context_result != CUDA_SUCCESS || context == nullptr) {
      throw std::runtime_error("cuCtxCreate failed");
    }

    CUpti_PCSamplingEnableParams enable{};
    enable.size = CUpti_PCSamplingEnableParamsSize;
    enable.ctx = context;
    check(cuptiPCSamplingEnable(&enable), "cuptiPCSamplingEnable");

    size_t stall_reason_count = 0;
    CUpti_PCSamplingGetNumStallReasonsParams num_params{};
    num_params.size = CUpti_PCSamplingGetNumStallReasonsParamsSize;
    num_params.ctx = context;
    num_params.numStallReasons = &stall_reason_count;
    check(cuptiPCSamplingGetNumStallReasons(&num_params),
          "cuptiPCSamplingGetNumStallReasons");
    if (stall_reason_count == 0) {
      throw std::runtime_error("no PC sampling stall reasons reported");
    }

    std::vector<char*> reason_names(stall_reason_count, nullptr);
    std::vector<uint32_t> reason_indices(stall_reason_count, 0);
    for (size_t i = 0; i < stall_reason_count; ++i) {
      reason_names[i] = new char[CUPTI_STALL_REASON_STRING_SIZE]();
    }
    CUpti_PCSamplingGetStallReasonsParams reasons_params{};
    reasons_params.size = CUpti_PCSamplingGetStallReasonsParamsSize;
    reasons_params.ctx = context;
    reasons_params.numStallReasons = stall_reason_count;
    reasons_params.stallReasonIndex = reason_indices.data();
    reasons_params.stallReasons = reason_names.data();
    check(cuptiPCSamplingGetStallReasons(&reasons_params),
          "cuptiPCSamplingGetStallReasons");

    // Upstream sample uses distinct objects for the configured sampling
    // buffer and the GetData output. Mirror that split exactly: the config
    // buffer is driver-owned staging; GetData copies into its own buffer.
    CUpti_PCSamplingData config_data;
    config_data.size = sizeof(CUpti_PCSamplingData);
    config_data.collectNumPcs = kCapacity;
    config_data.pPcData = static_cast<CUpti_PCSamplingPCData*>(
        std::calloc(kCapacity, sizeof(CUpti_PCSamplingPCData)));
    if (config_data.pPcData == nullptr) throw std::runtime_error("calloc failed");
    std::vector<std::vector<CUpti_PCSamplingStallReason>> config_stalls(
        kCapacity,
        std::vector<CUpti_PCSamplingStallReason>(stall_reason_count));
    for (int i = 0; i < kCapacity; ++i) {
      config_data.pPcData[i].stallReason = config_stalls[i].data();
    }

    CUpti_PCSamplingData data;
    data.size = sizeof(CUpti_PCSamplingData);
    data.collectNumPcs = kCapacity;
    data.pPcData = static_cast<CUpti_PCSamplingPCData*>(
        std::calloc(kCapacity, sizeof(CUpti_PCSamplingPCData)));
    if (data.pPcData == nullptr) throw std::runtime_error("calloc failed");
    std::vector<std::vector<CUpti_PCSamplingStallReason>> stalls(
        kCapacity,
        std::vector<CUpti_PCSamplingStallReason>(stall_reason_count));
    for (int i = 0; i < kCapacity; ++i) {
      data.pPcData[i].stallReason = stalls[i].data();
    }

    CUpti_PCSamplingConfigurationInfo start_stop{};
    start_stop.attributeType =
        CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_ENABLE_START_STOP_CONTROL;
    start_stop.attributeData.enableStartStopControlData
        .enableStartStopControl = true;
    CUpti_PCSamplingConfigurationInfo sampling_buffer{};
    sampling_buffer.attributeType =
        CUPTI_PC_SAMPLING_CONFIGURATION_ATTR_TYPE_SAMPLING_DATA_BUFFER;
    sampling_buffer.attributeData.samplingDataBufferData.samplingDataBuffer =
        &config_data;
    std::vector<CUpti_PCSamplingConfigurationInfo> attributes = {
        start_stop, sampling_buffer};
    CUpti_PCSamplingConfigurationInfoParams config{};
    config.size = CUpti_PCSamplingConfigurationInfoParamsSize;
    config.ctx = context;
    config.numAttributes = attributes.size();
    config.pPCSamplingConfigurationInfo = attributes.data();
    check(cuptiPCSamplingSetConfigurationAttribute(&config),
          "cuptiPCSamplingSetConfigurationAttribute");

    std::vector<int> host_a(kArraySize);
    std::vector<int> host_b(kArraySize);
    std::vector<int> host_c(kArraySize);
    for (int i = 0; i < kArraySize; ++i) {
      host_a[i] = i;
      host_b[i] = 2 * i;
    }

    // Kernel outside the collection range.
    run_vector(false, kArraySize, 1, host_a.data(), host_b.data(),
               host_c.data());

    CUpti_PCSamplingStartParams start{};
    start.size = CUpti_PCSamplingStartParamsSize;
    start.ctx = context;
    check(cuptiPCSamplingStart(&start), "cuptiPCSamplingStart");
    run_vector(false, kArraySize, launches, host_a.data(), host_b.data(),
               host_c.data());
    run_vector(true, kArraySize, launches, host_a.data(), host_b.data(),
               host_c.data());
    CUpti_PCSamplingStopParams stop{};
    stop.size = CUpti_PCSamplingStopParamsSize;
    stop.ctx = context;
    check(cuptiPCSamplingStop(&stop), "cuptiPCSamplingStop");

    CUpti_PCSamplingGetDataParams get_data{};
    get_data.size = CUpti_PCSamplingGetDataParamsSize;
    get_data.ctx = context;
    get_data.pcSamplingData = &data;
    check(cuptiPCSamplingGetData(&get_data), "cuptiPCSamplingGetData");

    std::unordered_map<std::string, uint64_t> by_reason;
    uint64_t function_samples = 0;
    std::string first_function;
    for (size_t i = 0; i < data.totalNumPcs; ++i) {
      const CUpti_PCSamplingPCData& pc = data.pPcData[i];
      if (pc.functionName != nullptr && first_function.empty()) {
        first_function = pc.functionName;
      }
      for (size_t j = 0; j < pc.stallReasonCount; ++j) {
        const uint32_t index = pc.stallReason[j].pcSamplingStallReasonIndex;
        std::string reason = "unknown";
        for (size_t k = 0; k < stall_reason_count; ++k) {
          if (reason_indices[k] == index) {
            reason = reason_names[k];
            break;
          }
        }
        by_reason[reason] += pc.stallReason[j].samples;
        function_samples += pc.stallReason[j].samples;
      }
    }

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.pc_sampling.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"host\": \"spark-76b8\",\n"
         << "  \"device_name\": \"" << device_name << "\",\n"
         << "  \"compute_capability\": \"" << major << '.' << minor << "\",\n"
         << "  \"pc_sampling\": {\"status\": \"OK\", \"stall_reason_count\": "
         << stall_reason_count << ", \"capacity_pcs\": " << kCapacity
         << ", \"launches_per_kernel\": " << launches
         << ", \"total_samples\": " << data.totalSamples
         << ", \"dropped_samples\": " << data.droppedSamples
         << ", \"non_user_kernel_samples\": " << data.nonUsrKernelsTotalSamples
         << ", \"total_pcs\": " << data.totalNumPcs
         << ", \"range_id\": " << data.rangeId
         << ", \"remaining_pcs\": " << data.remainingNumPcs
         << ", \"hardware_buffer_full\": "
         << (data.hardwareBufferFull != 0 ? "true" : "false")
         << ", \"first_function\": \"" << first_function
         << "\", \"samples_in_pc_entries\": " << function_samples << "},\n"
         << "  \"stall_reasons\": {";
    bool first = true;
    for (const auto& entry : by_reason) {
      if (!first) json << ", ";
      first = false;
      json << "\"" << entry.first << "\": " << entry.second;
    }
    json << "}\n}\n";

    if (!out_path.empty()) {
      const std::filesystem::path parent =
          std::filesystem::path(out_path).parent_path();
      if (!parent.empty()) {
        std::filesystem::create_directories(parent);
      }
      write_atomic(out_path, json.str());
    }
    std::printf("%s", json.str().c_str());

    CUpti_PCSamplingDisableParams disable{};
    disable.size = CUpti_PCSamplingDisableParamsSize;
    disable.ctx = context;
    check(cuptiPCSamplingDisable(&disable), "cuptiPCSamplingDisable");
    for (char* name : reason_names) delete[] name;
    std::free(data.pPcData);
    cuCtxDestroy(context);
    return 0;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "pc_sampling_collector: %s\n", ex.what());
    return 1;
  }
}
