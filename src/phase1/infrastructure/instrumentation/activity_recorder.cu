// BubbleScope Phase 1 - CUPTI Activity recorder implementation.
//
// API order and record decoding follow the Phase 0 verified collector:
//   1. cuptiActivityRegisterCallbacks
//   2. cuptiActivityEnable(CONCURRENT_KERNEL/MEMCPY/MEMSET)
//   3. workload
//   4. cuptiActivityFlushAll(FORCED)
//   5. cuptiActivityDisable(...)
//
// The Phase 1 CSV adds run_id and phase_id columns to the Phase 0 schema.

#include "activity_recorder.h"

#include <cupti_activity.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <stdexcept>
#include <utility>

namespace bubblescope {
namespace phase1 {
namespace {

constexpr size_t kBufferBytes = 8 * 1024 * 1024;

ActivityRecorder* g_recorder = nullptr;

std::string result_string(CUptiResult result) {
  const char* text = nullptr;
  cuptiGetResultString(result, &text);
  return text != nullptr ? text : "unknown";
}

void check(CUptiResult result, const char* call) {
  if (result != CUPTI_SUCCESS) {
    throw std::runtime_error(std::string(call) + " failed: " +
                             result_string(result) + " (" +
                             std::to_string(static_cast<int>(result)) + ")");
  }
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

std::string quote_csv(const std::string& text) { return quote_csv(text.c_str()); }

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

void CUPTIAPI activity_buffer_requested(uint8_t** buffer, size_t* size,
                                        size_t* max_records) {
  *size = kBufferBytes;
  *buffer = static_cast<uint8_t*>(std::malloc(*size));
  if (*buffer == nullptr) {
    *size = 0;
    std::fprintf(stderr, "phase1 activity: buffer allocation failed\n");
  }
  *max_records = 0;
}

void CUPTIAPI activity_buffer_completed(CUcontext context, uint32_t stream_id,
                                        uint8_t* buffer, size_t size,
                                        size_t valid_size) {
  (void)size;
  if (g_recorder == nullptr || buffer == nullptr) {
    std::free(buffer);
    return;
  }
  g_recorder->on_buffer_completed(context, stream_id, buffer, size,
                                  valid_size);
}

uint64_t elapsed_ns(std::chrono::steady_clock::time_point start,
                    std::chrono::steady_clock::time_point end) {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(end - start).count());
}

}  // namespace

ActivityRecorder::~ActivityRecorder() {
  // Best effort: never throw from a destructor. Normal shutdown is via
  // flush()/disable()/close_csv().
  try {
    if (active_) {
      cuptiActivityFlushAll(CUPTI_ACTIVITY_FLAG_FLUSH_FORCED);
      g_recorder = nullptr;
      active_ = false;
    }
    if (enabled_) {
      cuptiActivityDisable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL);
      cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMCPY);
      cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMSET);
      enabled_ = false;
    }
    if (csv_.is_open()) csv_.close();
  } catch (...) {
  }
}

void ActivityRecorder::enable(const std::string& csv_path, std::string run_id,
                              int phase_id) {
  if (active_ || enabled_) {
    throw std::runtime_error("activity recorder already enabled");
  }
  if (g_recorder != nullptr) {
    throw std::runtime_error("another activity recorder is active");
  }

  run_id_ = std::move(run_id);
  phase_id_ = phase_id;
  csv_.open(csv_path, std::ios::out | std::ios::trunc);
  if (!csv_) {
    throw std::runtime_error("cannot open activity trace: " + csv_path);
  }
  csv_ << "run_id,phase_id,record_type,name,start_ns,end_ns,duration_ns,"
          "device_id,context_id,stream_id,correlation_id,grid_x,grid_y,grid_z,"
          "block_x,block_y,block_z,registers_per_thread,"
          "static_shared_mem_bytes,dynamic_shared_mem_bytes,bytes,copy_kind,"
          "memory_kind\n";

  g_recorder = this;
  check(cuptiActivityRegisterCallbacks(activity_buffer_requested,
                                       activity_buffer_completed),
        "cuptiActivityRegisterCallbacks");
  check(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL),
        "cuptiActivityEnable(CONCURRENT_KERNEL)");
  check(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMCPY),
        "cuptiActivityEnable(MEMCPY)");
  check(cuptiActivityEnable(CUPTI_ACTIVITY_KIND_MEMSET),
        "cuptiActivityEnable(MEMSET)");
  enabled_ = true;
  active_ = true;
}

void ActivityRecorder::set_phase_id(int phase_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  phase_id_ = phase_id;
}

uint64_t ActivityRecorder::flush() {
  if (!active_) return 0;
  const auto start = std::chrono::steady_clock::now();
  check(cuptiActivityFlushAll(CUPTI_ACTIVITY_FLAG_FLUSH_FORCED),
        "cuptiActivityFlushAll(FORCED)");
  const auto end = std::chrono::steady_clock::now();
  return elapsed_ns(start, end);
}

void ActivityRecorder::disable() {
  if (!enabled_) return;
  check(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL),
        "cuptiActivityDisable(CONCURRENT_KERNEL)");
  check(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMCPY),
        "cuptiActivityDisable(MEMCPY)");
  check(cuptiActivityDisable(CUPTI_ACTIVITY_KIND_MEMSET),
        "cuptiActivityDisable(MEMSET)");
  enabled_ = false;
  active_ = false;
  g_recorder = nullptr;
}

uint64_t ActivityRecorder::close_csv() {
  const auto start = std::chrono::steady_clock::now();
  {
    std::lock_guard<std::mutex> lock(mutex_);
    csv_.flush();
    if (!csv_) {
      throw std::runtime_error("failed to flush activity trace");
    }
    csv_.close();
  }
  const auto end = std::chrono::steady_clock::now();
  return elapsed_ns(start, end);
}

ActivityRecorderStats ActivityRecorder::stats() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return stats_;
}

void ActivityRecorder::on_buffer_completed(CUcontext context,
                                            uint32_t stream_id,
                                            uint8_t* buffer, size_t size,
                                            size_t valid_size) {
  (void)size;
  std::lock_guard<std::mutex> lock(mutex_);
  ++stats_.buffers_completed;

  CUpti_Activity* record = nullptr;
  while (true) {
    const CUptiResult result =
        cuptiActivityGetNextRecord(buffer, valid_size, &record);
    if (result == CUPTI_ERROR_MAX_LIMIT_REACHED) break;
    if (result != CUPTI_SUCCESS) {
      ++stats_.decode_errors;
      std::fprintf(stderr, "phase1 activity: GetNextRecord failed: %s\n",
                   result_string(result).c_str());
      break;
    }
    switch (record->kind) {
      case CUPTI_ACTIVITY_KIND_CONCURRENT_KERNEL:
      case CUPTI_ACTIVITY_KIND_KERNEL:
        write_kernel(*reinterpret_cast<const CUpti_ActivityKernel10*>(record));
        break;
      case CUPTI_ACTIVITY_KIND_MEMCPY:
        write_memcpy(*reinterpret_cast<const CUpti_ActivityMemcpy6*>(record));
        break;
      case CUPTI_ACTIVITY_KIND_MEMSET:
        write_memset(*reinterpret_cast<const CUpti_ActivityMemset4*>(record));
        break;
      default:
        break;
    }
  }

  size_t dropped = 0;
  if (cuptiActivityGetNumDroppedRecords(context, stream_id, &dropped) ==
      CUPTI_SUCCESS) {
    stats_.dropped_records += dropped;
  }
  std::free(buffer);
}

void ActivityRecorder::note_span(uint64_t start, uint64_t end) {
  if (start != 0 && start < stats_.min_start_ns) stats_.min_start_ns = start;
  if (end > stats_.max_end_ns) stats_.max_end_ns = end;
}

void ActivityRecorder::write_kernel(const CUpti_ActivityKernel10& kernel) {
  const uint64_t duration =
      kernel.end >= kernel.start ? kernel.end - kernel.start : 0;
  csv_ << quote_csv(run_id_) << ',' << phase_id_ << ",kernel,"
       << quote_csv(kernel.name) << ',' << kernel.start << ',' << kernel.end
       << ',' << duration << ',' << kernel.deviceId << ','
       << kernel.contextId << ',' << kernel.streamId << ','
       << kernel.correlationId << ',' << kernel.gridX << ',' << kernel.gridY
       << ',' << kernel.gridZ << ',' << kernel.blockX << ',' << kernel.blockY
       << ',' << kernel.blockZ << ',' << kernel.registersPerThread << ','
       << kernel.staticSharedMemory << ',' << kernel.dynamicSharedMemory
       << ",0,,,\n";
  ++stats_.kernel_records;
  ++stats_.csv_rows;
  stats_.kernel_busy_ns += duration;
  stats_.streams.insert(kernel.streamId);
  note_span(kernel.start, kernel.end);
}

void ActivityRecorder::write_memcpy(const CUpti_ActivityMemcpy6& record) {
  const uint64_t duration =
      record.end >= record.start ? record.end - record.start : 0;
  csv_ << quote_csv(run_id_) << ',' << phase_id_ << ",memcpy,"
       << quote_csv(memcpy_kind_name(record.copyKind)) << ',' << record.start
       << ',' << record.end << ',' << duration << ',' << record.deviceId
       << ',' << record.contextId << ',' << record.streamId << ','
       << record.correlationId << ",0,0,0,0,0,0,0,0,0," << record.bytes << ','
       << quote_csv(memcpy_kind_name(record.copyKind)) << ','
       << quote_csv(std::string(memory_kind_name(record.srcKind)) + "->" +
                    memory_kind_name(record.dstKind))
       << ",\n";
  ++stats_.memcpy_records;
  ++stats_.csv_rows;
  stats_.streams.insert(record.streamId);
  note_span(record.start, record.end);
}

void ActivityRecorder::write_memset(const CUpti_ActivityMemset4& record) {
  const uint64_t duration =
      record.end >= record.start ? record.end - record.start : 0;
  csv_ << quote_csv(run_id_) << ',' << phase_id_ << ",memset,"
       << quote_csv("memset") << ',' << record.start << ',' << record.end
       << ',' << duration << ',' << record.deviceId << ',' << record.contextId
       << ',' << record.streamId << ',' << record.correlationId
       << ",0,0,0,0,0,0,0,0,0," << record.bytes << ','
       << quote_csv("memset") << ','
       << quote_csv(memory_kind_name(record.memoryKind)) << ",\n";
  ++stats_.memset_records;
  ++stats_.csv_rows;
  stats_.streams.insert(record.streamId);
  note_span(record.start, record.end);
}

}  // namespace phase1
}  // namespace bubblescope
