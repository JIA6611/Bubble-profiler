// BubbleScope Phase 0 - CUPTI profiler device-support probe.
//
// Purpose: determine, without collecting counters, whether the device supports
// Range Profiling, PC Sampling, and PM Sampling, and whether the current user
// has the privileges required to query PM Sampling counter availability.
//
// This tool does not modify any system configuration.

#include <cstdio>
#include <cstring>
#include <vector>

#include <cuda.h>
#include <cupti.h>
#include <cupti_target.h>
#include <cupti_profiler_target.h>
#include <cupti_pmsampling.h>

namespace {

const char* support_level_name(CUpti_Profiler_Support_Level level) {
  switch (level) {
    case CUPTI_PROFILER_CONFIGURATION_UNKNOWN: return "UNKNOWN";
    case CUPTI_PROFILER_CONFIGURATION_UNSUPPORTED: return "UNSUPPORTED";
    case CUPTI_PROFILER_CONFIGURATION_DISABLED: return "DISABLED";
    case CUPTI_PROFILER_CONFIGURATION_SUPPORTED: return "SUPPORTED";
  }
  return "INVALID";
}

const char* api_name(CUpti_Profiler_API api) {
  switch (api) {
    case CUPTI_PROFILER_RANGE_PROFILING: return "RANGE_PROFILING";
    case CUPTI_PROFILER_PC_SAMPLING: return "PC_SAMPLING";
    case CUPTI_PROFILER_SASS_METRICS: return "SASS_METRICS";
    case CUPTI_PROFILER_PM_SAMPLING: return "PM_SAMPLING";
    default: return "UNKNOWN_API";
  }
}

void check(CUptiResult result, const char* what) {
  if (result != CUPTI_SUCCESS) {
    const char* err = nullptr;
    cuptiGetResultString(result, &err);
    std::fprintf(stderr, "%s failed: %d (%s)\n", what, static_cast<int>(result),
                 err ? err : "unknown");
  }
}

}  // namespace

int main() {
  CUresult drv = cuInit(0);
  if (drv != CUDA_SUCCESS) {
    std::fprintf(stderr, "cuInit failed: %d\n", static_cast<int>(drv));
    return 1;
  }

  int device_count = 0;
  cuDeviceGetCount(&device_count);
  std::printf("cuda_device_count,%d\n", device_count);
  if (device_count < 1) return 1;

  CUdevice device;
  cuDeviceGet(&device, 0);
  char device_name[256] = {0};
  cuDeviceGetName(device_name, sizeof(device_name), device);
  int cc_major = 0, cc_minor = 0;
  cuDeviceGetAttribute(&cc_major, CU_DEVICE_ATTRIBUTE_COMPUTE_CAPABILITY_MAJOR, device);
  cuDeviceGetAttribute(&cc_minor, CU_DEVICE_ATTRIBUTE_COMPUTE_CAPABILITY_MINOR, device);

  int driver_version = 0;
  cuDriverGetVersion(&driver_version);
  std::printf("cuda_driver_version,%d\n", driver_version);
  std::printf("device_name,%s\n", device_name);
  std::printf("compute_capability,%d.%d\n", cc_major, cc_minor);

  // Chip name (used to initialize the profiler host API).
  CUpti_Profiler_Initialize_Params init_params = {CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
  CUptiResult res = cuptiProfilerInitialize(&init_params);
  check(res, "cuptiProfilerInitialize");

  CUpti_Device_GetChipName_Params chip_params = {CUpti_Device_GetChipName_Params_STRUCT_SIZE};
  chip_params.deviceIndex = 0;
  res = cuptiDeviceGetChipName(&chip_params);
  if (res == CUPTI_SUCCESS && chip_params.pChipName != nullptr) {
    std::printf("chip_name,%s\n", chip_params.pChipName);
  } else {
    std::printf("chip_name,UNAVAILABLE\n");
    check(res, "cuptiDeviceGetChipName");
  }

  // Device support for each profiler API.
  for (CUpti_Profiler_API api :
       {CUPTI_PROFILER_RANGE_PROFILING, CUPTI_PROFILER_PC_SAMPLING,
        CUPTI_PROFILER_SASS_METRICS, CUPTI_PROFILER_PM_SAMPLING}) {
    CUpti_Profiler_DeviceSupported_Params params = {CUpti_Profiler_DeviceSupported_Params_STRUCT_SIZE};
    params.cuDevice = device;
    params.api = api;
    res = cuptiProfilerDeviceSupported(&params);
    if (res != CUPTI_SUCCESS) {
      check(res, "cuptiProfilerDeviceSupported");
      std::printf("api_%s,ERROR\n", api_name(api));
      continue;
    }
    std::printf("api_%s,isSupported=%s,architecture=%s,sli=%s,vgpu=%s,cc=%s,cmp=%s,wsl=%s\n",
                api_name(api),
                support_level_name(params.isSupported),
                support_level_name(params.architecture),
                support_level_name(params.sli),
                support_level_name(params.vGpu),
                support_level_name(params.confidentialCompute),
                support_level_name(params.cmp),
                support_level_name(params.wsl));
  }

  // Does the current user have permission to query PM Sampling counter availability?
  // Two calls: the first returns the size, the second fills the image. They can fail
  // independently, so both are reported.
  CUpti_PmSampling_GetCounterAvailability_Params avail = {
      CUpti_PmSampling_GetCounterAvailability_Params_STRUCT_SIZE};
  avail.deviceIndex = 0;
  avail.counterAvailabilityImageSize = 0;
  avail.pCounterAvailabilityImage = nullptr;
  res = cuptiPmSamplingGetCounterAvailability(&avail);
  const char* err = nullptr;
  cuptiGetResultString(res, &err);
  std::printf("pm_counter_availability_size,result=%d,error=%s,size=%zu\n",
              static_cast<int>(res), err ? err : "unknown",
              avail.counterAvailabilityImageSize);

  if (res == CUPTI_SUCCESS && avail.counterAvailabilityImageSize > 0) {
    std::vector<uint8_t> image(avail.counterAvailabilityImageSize);
    avail.pCounterAvailabilityImage = image.data();
    res = cuptiPmSamplingGetCounterAvailability(&avail);
    err = nullptr;
    cuptiGetResultString(res, &err);
    std::printf("pm_counter_availability_fill,result=%d,error=%s,size=%zu\n",
                static_cast<int>(res), err ? err : "unknown",
                avail.counterAvailabilityImageSize);
  }

  CUpti_Profiler_DeInitialize_Params deinit = {CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
  cuptiProfilerDeInitialize(&deinit);
  return 0;
}
