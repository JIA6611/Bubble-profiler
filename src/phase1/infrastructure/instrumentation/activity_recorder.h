// BubbleScope Phase 1 - CUPTI Activity recorder.
//
// Wrapper around the CUPTI Activity API verified in Phase 0. It records
// CONCURRENT_KERNEL, MEMCPY, and MEMSET records and writes the Phase 1
// activity_trace.csv schema. One recorder may be active per process because
// the CUPTI callbacks are process-global.
//
// This is the Phase 1 integration layer; the Phase 0 activity_collector and
// dual_collector remain the reference implementations and are not modified.

#ifndef BUBBLESCOPE_PHASE1_ACTIVITY_RECORDER_H_
#define BUBBLESCOPE_PHASE1_ACTIVITY_RECORDER_H_

#include <cupti.h>

#include <cstdint>
#include <fstream>
#include <mutex>
#include <set>
#include <string>

namespace bubblescope {
namespace phase1 {

struct ActivityRecorderStats {
  uint64_t buffers_completed = 0;
  uint64_t kernel_records = 0;
  uint64_t memcpy_records = 0;
  uint64_t memset_records = 0;
  uint64_t dropped_records = 0;
  // cuptiActivityGetNextRecord returned an error other than
  // CUPTI_ERROR_MAX_LIMIT_REACHED; the buffer was not fully decoded.
  uint64_t decode_errors = 0;
  uint64_t csv_rows = 0;
  uint64_t kernel_busy_ns = 0;
  uint64_t min_start_ns = UINT64_MAX;
  uint64_t max_end_ns = 0;
  std::set<uint32_t> streams;
};

class ActivityRecorder {
 public:
  ActivityRecorder() = default;
  ~ActivityRecorder();

  ActivityRecorder(const ActivityRecorder&) = delete;
  ActivityRecorder& operator=(const ActivityRecorder&) = delete;

  // Registers callbacks, enables kernel/memcpy/memset activity, and opens the
  // CSV. Throws std::runtime_error on any failure.
  void enable(const std::string& csv_path, std::string run_id,
              int phase_id);

  // Changes the phase_id written to subsequent Activity records. Used to
  // separate the labelled post-enable warm-up from the measurement phase.
  void set_phase_id(int phase_id);

  // Forces a flush and returns the wall time spent in the flush call in ns.
  uint64_t flush();

  // Disables the activity kinds. Must be called after flush and before
  // close_csv so no callback writes after the stream is closed.
  void disable();

  // Flushes and closes the CSV. Returns the wall time spent closing in ns.
  uint64_t close_csv();

  bool active() const { return active_; }

  ActivityRecorderStats stats() const;

  // Callback implementation entry points used by the CUPTI C callbacks.
  void on_buffer_completed(CUcontext context, uint32_t stream_id,
                           uint8_t* buffer, size_t size, size_t valid_size);

 private:
  void write_kernel(const CUpti_ActivityKernel10& kernel);
  void write_memcpy(const CUpti_ActivityMemcpy6& memcpy_record);
  void write_memset(const CUpti_ActivityMemset4& memset_record);
  void note_span(uint64_t start, uint64_t end);

  mutable std::mutex mutex_;
  std::ofstream csv_;
  std::string run_id_;
  int phase_id_ = 0;
  bool enabled_ = false;
  bool active_ = false;
  ActivityRecorderStats stats_;
};

}  // namespace phase1
}  // namespace bubblescope

#endif  // BUBBLESCOPE_PHASE1_ACTIVITY_RECORDER_H_
