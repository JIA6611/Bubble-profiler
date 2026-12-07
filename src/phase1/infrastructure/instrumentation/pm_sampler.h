// BubbleScope Phase 1 - CUPTI PM Sampling wrapper.
//
// Wraps the full documented PM Sampling sequence verified in Phase 0:
// profiler initialize -> chip name -> counter availability -> host object ->
// config image (single pass required) -> enable -> set config -> counter data
// image -> start/stop -> decode -> sample info -> evaluate.
//
// PM Sampling is device-level. Callers must not attribute a sample to a single
// kernel. Counter access may require elevated privileges; an insufficient
// privilege failure is reported as PmError with CUPTI_ERROR_INSUFFICIENT_PRIVILEGES.

#ifndef BUBBLESCOPE_PHASE1_PM_SAMPLER_H_
#define BUBBLESCOPE_PHASE1_PM_SAMPLER_H_

#include <cupti.h>

#include <cstdint>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace bubblescope {
namespace phase1 {

struct PmSamplingConfig {
  std::string metrics_file;
  std::string metric_set_version;
  uint64_t interval_ns = 100000;
  uint32_t max_samples = 10000;
  size_t hardware_buffer_mb = 16;
  std::string trigger = "auto";  // auto | time | sysclk
};

struct PmSample {
  uint32_t sample_index = 0;
  uint64_t start_ns = 0;
  uint64_t end_ns = 0;
  std::vector<double> values;
};

struct PmStats {
  std::string chip_name;
  std::string trigger_used;
  uint64_t sampling_interval = 0;
  size_t config_passes = 0;
  size_t total_samples = 0;
  size_t populated_samples = 0;
  size_t completed_samples = 0;
  uint8_t overflow = 0;
  int decode_stop_reason = -1;
  std::vector<std::string> metrics;
};

class PmError : public std::runtime_error {
 public:
  PmError(std::string call, CUptiResult code);
  const std::string& call() const { return call_; }
  CUptiResult code() const { return code_; }

 private:
  std::string call_;
  CUptiResult code_;
};

class PmSampler {
 public:
  PmSampler();
  ~PmSampler();

  PmSampler(const PmSampler&) = delete;
  PmSampler& operator=(const PmSampler&) = delete;

  // Full setup through counter-data-image initialization. Throws PmError.
  void initialize(const PmSamplingConfig& config);

  void start();
  void stop();

  // Decodes and evaluates all populated samples. Throws PmError.
  void decode(std::vector<PmSample>* samples);

  // Disables the sampler and releases profiler objects. Idempotent.
  void cleanup();

  bool ready() const;
  const PmStats& stats() const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

// Whitespace/comment-tolerant metric list reader. Throws PmError.
std::vector<std::string> read_pm_metric_file(const std::string& path);

}  // namespace phase1
}  // namespace bubblescope

#endif  // BUBBLESCOPE_PHASE1_PM_SAMPLER_H_
