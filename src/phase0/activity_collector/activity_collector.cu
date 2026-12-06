// BubbleScope Phase 0 - CUPTI Activity collector.
//
// Collects CONCURRENT_KERNEL, MEMCPY, and MEMSET activity records for the
// controlled Phase 0 workload in the same process, and writes a kernel-level
// timeline. It does not collect hardware counters (see the PM Sampling
// collector), and it does not interpret device-level metrics.
//
// Usage: activity_collector --out DIR [--reps N] [--gap-us US]
//        [--compute-iters N] [--mem-mb N] [--buffer-mb N]

#include <cupti.h>
#include <cupti_activity.h>
#include <cuda.h>
#include <cuda_runtime.h>

#include "controlled_workload.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <mutex>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>

namespace {

using bubblescope::phase0::WorkloadConfig;
using bubblescope::phase0::run_controlled_workload;

#define CUPTI_CHECK(call)                                                    \
  do {                                                                       \
    CUptiResult res__ = (call);                                              \
    if (res__ != CUPTI_SUCCESS) {                                            \
      const char* err__ = nullptr;                                           \
      cuptiGetResultString(res__, &err__);                                   \
      std::fprintf(stderr, "CUPTI error at %s:%d: %s -> %s (%d)\n",          \
                   __FILE__, __LINE__, #call, err__ ? err__ : "unknown",     \
                   static_cast<int>(res__));                                 \
      throw std::runtime_error("CUPTI call failed: " #call);                 \
    }                                                                        \
  } while (0)

#define CUDA_CHECK(call)                                                     \
  do {                                                                       \
    cudaError_t err__ = (call);                                              \
    if (err__ != cudaSuccess) {                                              \
      std::fprintf(stderr, "CUDA error at %s:%d: %s -> %s\n", __FILE__,      \
                   __LINE__, #call, cudaGetErrorString(err__));              \
      throw std::runtime_error("CUDA call failed: " #call);                  \
    }                                                                        \
  } while (0)

constexpr size_t kDefaultBufferBytes = 8 * 1024 * 1024;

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

struct Collector {
  std::mutex mutex;
  std::ofstream csv;
  std::string out_dir;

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
    if (start != 0 && start < min_start_ns) {
      min_start_ns = start;
    }
    if (end > max_end_ns) {
      max_end_ns = end;
    }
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
        << quote_csv("memset") << ',' << quote_csv(memory_kind_name(m.memoryKind))
        << ",\n";
    ++memset_records;
    ++csv_rows;
    streams.insert(m.streamId);
    note_span(m.start, m.end);
  }
};

Collector* g_collector = nullptr;

void CUPTIAPI on_buffer_requested(uint8_t** buffer, size_t* size,
                                  size_t* max_num_records) {
  *size = kDefaultBufferBytes;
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
  if (g_collector == nullptr || buffer == nullptr) {
    std::free(buffer);
    return;
  }

  std::lock_guard<std::mutex> lock(g_collector->mutex);
  ++g_collector->buffers_completed;

  CUpti_Activity* record = nullptr;
  while (true) {
    const CUptiResult res =
        cuptiActivityGetNextRecord(buffer, valid_size, &record);
    if (res == CUPTI_ERROR_MAX_LIMIT_REACHED) {
      break;
    }
    if (res != CUPTI_SUCCESS) {
      const char* err = nullptr;
      cuptiGetResultString(res, &err);
      std::fprintf(stderr, "cuptiActivityGetNextRecord failed: %s\n",
                   err ? err : "unknown");
      break;
    }
    switch (record->kind) {
      case CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL:
      case CUPTI_ACTIVITY_KIND_KERNEL:
        g_collector->write_kernel(
            *reinterpret_cast<const CUpti_ActivityKernel10*>(record));
        break;
      case CUPTI_ACTIVITY_KIND_MEMCPY:
        g_collector->write_memcpy(
            *reinterpret_cast<const CUpti_ActivityMemcpy6*>(record));
        break;
      case CUPTI_ACTIVITY_KIND_MEMSET:
        g_collector->write_memset(
            *reinterpret_cast<const CUpti_ActivityMemset4*>(record));
        break;
      default:
        break;
    }
  }

  size_t dropped = 0;
  if (cuptiActivityGetNumDroppedRecords(context, stream_id, &dropped) ==
      CUPTI_SUCCESS) {
    g_collector->dropped_records += dropped;
  }
  std::free(buffer);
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
    if (!out) {
      throw std::runtime_error("cannot write " + tmp);
    }
    out << content;
    out.flush();
    if (!out) {
      throw std::runtime_error("write failed for " + tmp);
    }
  }
  if (std::rename(tmp.c_str(), path.c_str()) != 0) {
    throw std::runtime_error("rename failed for " + path);
  }
}

struct Options {
  std::string out_dir;
  WorkloadConfig workload;
};

Options parse_args(int argc, char** argv) {
  Options options;
  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    auto value = [&](const char* name) -> const char* {
      if (i + 1 >= argc) {
        throw std::invalid_argument(std::string("missing value for ") + name);
      }
      return argv[++i];
    };
    if (arg == "--out") {
      options.out_dir = value("--out");
    } else if (arg == "--reps") {
      options.workload.reps = std::atoi(value("--reps"));
    } else if (arg == "--gap-us") {
      options.workload.gap_us = std::atoi(value("--gap-us"));
    } else if (arg == "--compute-iters") {
      options.workload.compute_iters = std::atoi(value("--compute-iters"));
    } else if (arg == "--mem-mb") {
      options.workload.mem_mb = std::atoi(value("--mem-mb"));
    } else if (arg == "--buffer-mb") {
      (void)value("--buffer-mb");  // Reserved; buffer size is compile-time.
    } else if (arg == "--help" || arg == "-h") {
      std::cout
          << "usage: activity_collector --out DIR [--reps N] [--gap-us US]\n"
             "       [--compute-iters N] [--mem-mb N]\n";
      std::exit(0);
    } else {
      throw std::invalid_argument("unknown argument: " + arg);
    }
  }
  if (options.out_dir.empty()) {
    throw std::invalid_argument("--out DIR is required");
  }
  return options;
}

}  // namespace

int main(int argc, char** argv) {
  try {
    const Options options = parse_args(argc, argv);

    CUDA_CHECK(cudaFree(nullptr));  // Initialize CUDA and create context.

    cudaDeviceProp prop{};
    CUDA_CHECK(cudaGetDeviceProperties(&prop, 0));

    Collector collector;
    collector.out_dir = options.out_dir;
    const std::string trace_path = options.out_dir + "/activity_trace.csv";
    const std::string phase_path = options.out_dir + "/host_phases.csv";
    const std::string summary_path = options.out_dir + "/activity_summary.json";
    collector.csv.open(trace_path, std::ios::out | std::ios::trunc);
    if (!collector.csv) {
      throw std::runtime_error("cannot open " + trace_path);
    }
    collector.csv
        << "record_type,name,start_ns,end_ns,duration_ns,device_id,"
           "context_id,stream_id,correlation_id,grid_x,grid_y,grid_z,"
           "block_x,block_y,block_z,registers_per_thread,"
           "static_shared_mem_bytes,dynamic_shared_mem_bytes,bytes,"
           "copy_kind,memory_kind\n";

    g_collector = &collector;
    CUPTI_CHECK(cuptiActivityRegisterCallbacks(on_buffer_requested,
                                               on_buffer_completed));
    CUPTI_CHECK(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL));
    CUPTI_CHECK(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMCPY));
    CUPTI_CHECK(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMSET));

    uint32_t cupti_version = 0;
    CUPTI_CHECK(cuptiGetVersion(&cupti_version));

    const auto wall_start = std::chrono::steady_clock::now();
    const auto workload_result =
        run_controlled_workload(options.workload, phase_path);

    CUDA_CHECK(cudaStreamSynchronize(0));
    CUPTI_CHECK(cuptiActivityFlushAll(CUPTI_ACTIVITY_FLAG_FLUSH_FORCED));
    const auto wall_end = std::chrono::steady_clock::now();

    CUPTI_CHECK(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL));
    CUPTI_CHECK(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMCPY));
    CUPTI_CHECK(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMSET));
    g_collector = nullptr;

    {
      std::lock_guard<std::mutex> lock(collector.mutex);
      collector.csv.flush();
      if (!collector.csv) {
        throw std::runtime_error("failed to flush " + trace_path);
      }
      collector.csv.close();
    }

    const auto wall_ns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                             wall_end - wall_start)
                             .count();

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.activity_summary.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"host\": \"spark-76b8\",\n"
         << "  \"timestamp_domain\": \"CUPTI activity nanoseconds; observed "
            "consistent with Unix epoch on this host, exact CLOCK_REALTIME "
            "offset not yet measured\",\n"
         << "  \"cupti_api_version\": " << cupti_version << ",\n"
         << "  \"device_name\": " << quote_csv(prop.name) << ",\n"
         << "  \"compute_capability\": \"" << prop.major << '.' << prop.minor
         << "\",\n"
         << "  \"kinds_enabled\": [\"CONCURRENT_KERNEL\", \"MEMCPY\", "
            "\"MEMSET\"],\n"
         << "  \"buffer_size_bytes\": " << kDefaultBufferBytes << ",\n"
         << "  \"buffers_completed\": " << collector.buffers_completed << ",\n"
         << "  \"records\": {\"kernel\": " << collector.kernel_records
         << ", \"memcpy\": " << collector.memcpy_records
         << ", \"memset\": " << collector.memset_records << "},\n"
         << "  \"csv_rows\": " << collector.csv_rows << ",\n"
         << "  \"dropped_records\": " << collector.dropped_records << ",\n"
         << "  \"distinct_streams\": " << collector.streams.size() << ",\n"
         << "  \"span\": {\"min_start_ns\": "
         << (collector.min_start_ns == UINT64_MAX ? 0 : collector.min_start_ns)
         << ", \"max_end_ns\": " << collector.max_end_ns << "},\n"
         << "  \"kernel_busy_ns_sum\": " << collector.kernel_busy_ns << ",\n"
         << "  \"workload\": {\"reps\": " << options.workload.reps
         << ", \"compute_blocks\": " << options.workload.compute_blocks
         << ", \"compute_threads\": " << options.workload.compute_threads
         << ", \"compute_iters\": " << options.workload.compute_iters
         << ", \"mem_blocks\": " << options.workload.mem_blocks
         << ", \"mem_threads\": " << options.workload.mem_threads
         << ", \"mem_mb\": " << options.workload.mem_mb
         << ", \"gap_us\": " << options.workload.gap_us << "},\n"
         << "  \"host_phase_means_ns\": {\"compute\": "
         << workload_result.compute_host_ns_mean << ", \"memory\": "
         << workload_result.memory_host_ns_mean << ", \"gap\": "
         << workload_result.gap_host_ns_mean << "},\n"
         << "  \"collection_wall_ns\": " << wall_ns << "\n"
         << "}\n";
    write_atomic(summary_path, json.str());

    std::cout << "activity_collector: wrote " << trace_path << " ("
              << collector.csv_rows << " rows)\n"
              << "activity_collector: kernels=" << collector.kernel_records
              << " memcpy=" << collector.memcpy_records
              << " memset=" << collector.memset_records
              << " dropped=" << collector.dropped_records
              << " span_ns="
              << (collector.max_end_ns -
                  (collector.min_start_ns == UINT64_MAX ? 0
                                                        : collector.min_start_ns))
              << "\n";
    return collector.dropped_records == 0 ? 0 : 2;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "activity_collector: %s\n", ex.what());
    return 1;
  }
}
