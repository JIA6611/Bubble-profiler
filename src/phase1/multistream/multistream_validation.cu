// BubbleScope Phase 1 - multi-stream CUDA Activity validation.
//
// Four scenarios exercise the timeline semantics that the Phase 1 benchmark
// harness depends on:
//   A: two independent streams, no dependency
//   B: two independent long kernels that must actually overlap on the GPU
//   C: stream 2 waits on a CUDA event recorded after stream 1's kernel
//   D: three sequential kernels per stream, two streams
//
// The program warms up the context outside the measured phase, then enables
// the Phase 1 Activity recorder, enqueues the scenario, synchronizes, and
// records host launch timestamps alongside the CUPTI trace. The validator
// (tests/phase1/validate_multistream.py) checks kernel names, timestamps,
// duration, stream IDs, correlation IDs, grid/block, dropped records, and
// the actual GPU overlap.

#include <cuda_runtime.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "activity_recorder.h"

namespace {

using bubblescope::phase1::ActivityRecorder;
using bubblescope::phase1::ActivityRecorderStats;

constexpr int kGridBlocks = 1;
constexpr int kBlockThreads = 64;

// Busy spin for a fixed SM clock-cycle count. One block only, so two kernels
// on two streams can occupy two SMs concurrently. The loop reads clock64()
// through a volatile asm in the intrinsic and cannot be optimized away.
extern "C" __global__ void validate_spin_kernel(float* out,
                                                unsigned long long cycles) {
  const unsigned long long start = clock64();
  while (clock64() - start < cycles) {
  }
  if (threadIdx.x == 0 && blockIdx.x == 0) {
    out[0] = static_cast<float>(clock64() - start);
  }
}

#define DEFINE_STAGE_KERNEL(name)                                         \
  extern "C" __global__ void name(float* out, unsigned long long cycles) { \
    const unsigned long long start = clock64();                           \
    while (clock64() - start < cycles) {                                  \
    }                                                                     \
    if (threadIdx.x == 0 && blockIdx.x == 0) {                            \
      out[0] = static_cast<float>(clock64() - start);                     \
    }                                                                     \
  }

DEFINE_STAGE_KERNEL(validate_stage1_kernel)
DEFINE_STAGE_KERNEL(validate_stage2_kernel)
DEFINE_STAGE_KERNEL(validate_stage3_kernel)

void check_cuda(cudaError_t status, const char* call) {
  if (status != cudaSuccess) {
    throw std::runtime_error(std::string(call) + " failed: " +
                             cudaGetErrorString(status));
  }
}

uint64_t now_ns() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(
          std::chrono::steady_clock::now().time_since_epoch())
          .count());
}

std::string json_escape(const std::string& text) {
  std::string out;
  for (char c : text) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      default: out += c; break;
    }
  }
  return out;
}

struct LaunchMark {
  std::string kernel;
  int stream_index = 0;
  uint64_t cycles = 0;
  uint64_t host_start_ns = 0;
  uint64_t host_launch_done_ns = 0;
};

struct ScenarioSpec {
  char id = 'A';
  std::string name;
  std::string description;
  uint64_t cycles = 0;
  int stages = 1;
  bool wait_event = false;
};

class ScenarioRunner {
 public:
  ScenarioRunner(const ScenarioSpec& spec, const std::string& out_dir,
                 const std::string& run_id);
  int run();

 private:
  void warmup();
  void measure();
  void write_summary(uint64_t wall_ns, uint64_t flush_ns,
                     uint64_t close_ns, const ActivityRecorderStats& stats);
  void launch_named(const char* name, int stream_index, uint64_t cycles);
  void mark_launch(const std::string& name, int stream_index, uint64_t cycles,
                   uint64_t host_start, uint64_t host_done);

  ScenarioSpec spec_;
  std::string out_dir_;
  std::string run_id_;
  std::string csv_path_;
  cudaStream_t streams_[2] = {nullptr, nullptr};
  cudaEvent_t event_ = nullptr;
  float* device_out_ = nullptr;
  std::vector<LaunchMark> marks_;
};

ScenarioRunner::ScenarioRunner(const ScenarioSpec& spec,
                               const std::string& out_dir,
                               const std::string& run_id)
    : spec_(spec),
      out_dir_(out_dir),
      run_id_(run_id),
      csv_path_(out_dir + "/activity_trace.csv") {
  std::filesystem::create_directories(out_dir_);
  check_cuda(cudaSetDevice(0), "cudaSetDevice");
  check_cuda(cudaStreamCreateWithFlags(&streams_[0], cudaStreamNonBlocking),
             "cudaStreamCreate(0)");
  check_cuda(cudaStreamCreateWithFlags(&streams_[1], cudaStreamNonBlocking),
             "cudaStreamCreate(1)");
  check_cuda(cudaEventCreateWithFlags(&event_, cudaEventDisableTiming),
             "cudaEventCreate");
  check_cuda(cudaMalloc(reinterpret_cast<void**>(&device_out_),
                        sizeof(float) * kGridBlocks),
             "cudaMalloc");
}

void ScenarioRunner::mark_launch(const std::string& name, int stream_index,
                                 uint64_t cycles, uint64_t host_start,
                                 uint64_t host_done) {
  LaunchMark mark;
  mark.kernel = name;
  mark.stream_index = stream_index;
  mark.cycles = cycles;
  mark.host_start_ns = host_start;
  mark.host_launch_done_ns = host_done;
  marks_.push_back(mark);
}

void ScenarioRunner::launch_named(const char* name, int stream_index,
                                  uint64_t cycles) {
  const uint64_t host_start = now_ns();
  if (std::string(name) == "validate_spin_kernel") {
    validate_spin_kernel<<<kGridBlocks, kBlockThreads, 0,
                           streams_[stream_index]>>>(device_out_, cycles);
  } else if (std::string(name) == "validate_stage1_kernel") {
    validate_stage1_kernel<<<kGridBlocks, kBlockThreads, 0,
                             streams_[stream_index]>>>(device_out_, cycles);
  } else if (std::string(name) == "validate_stage2_kernel") {
    validate_stage2_kernel<<<kGridBlocks, kBlockThreads, 0,
                             streams_[stream_index]>>>(device_out_, cycles);
  } else {
    validate_stage3_kernel<<<kGridBlocks, kBlockThreads, 0,
                             streams_[stream_index]>>>(device_out_, cycles);
  }
  check_cuda(cudaGetLastError(), "kernel launch");
  const uint64_t host_done = now_ns();
  mark_launch(name, stream_index, cycles, host_start, host_done);
}

void ScenarioRunner::warmup() {
  // Warm the context, streams, event dependency, and allocator before the
  // Activity recorder is enabled so warm-up traffic is not measured.
  for (int iteration = 0; iteration < 5; ++iteration) {
    if (spec_.id == 'C') {
      validate_spin_kernel<<<kGridBlocks, kBlockThreads, 0, streams_[0]>>>(
          device_out_, 1000);
      check_cuda(cudaGetLastError(), "warmup launch");
      check_cuda(cudaEventRecord(event_, streams_[0]), "warmup event record");
      check_cuda(cudaStreamWaitEvent(streams_[1], event_, 0),
                 "warmup stream wait");
      validate_spin_kernel<<<kGridBlocks, kBlockThreads, 0, streams_[1]>>>(
          device_out_, 1000);
      check_cuda(cudaGetLastError(), "warmup launch");
    } else if (spec_.id == 'D') {
      validate_stage1_kernel<<<kGridBlocks, kBlockThreads, 0, streams_[0]>>>(
          device_out_, 1000);
      validate_stage1_kernel<<<kGridBlocks, kBlockThreads, 0, streams_[1]>>>(
          device_out_, 1000);
      check_cuda(cudaGetLastError(), "warmup launch");
    } else {
      for (int stream = 0; stream < 2; ++stream) {
        validate_spin_kernel<<<kGridBlocks, kBlockThreads, 0,
                               streams_[stream]>>>(device_out_, 1000);
        check_cuda(cudaGetLastError(), "warmup launch");
      }
    }
  }
  check_cuda(cudaDeviceSynchronize(), "warmup synchronize");
}

void ScenarioRunner::measure() {
  if (spec_.id == 'C') {
    launch_named("validate_spin_kernel", 0, spec_.cycles);
    check_cuda(cudaEventRecord(event_, streams_[0]), "cudaEventRecord");
    check_cuda(cudaStreamWaitEvent(streams_[1], event_, 0),
               "cudaStreamWaitEvent");
    launch_named("validate_spin_kernel", 1, spec_.cycles);
  } else if (spec_.id == 'D') {
    const char* stage_names[3] = {"validate_stage1_kernel",
                                  "validate_stage2_kernel",
                                  "validate_stage3_kernel"};
    for (int stage = 0; stage < spec_.stages; ++stage) {
      for (int stream = 0; stream < 2; ++stream) {
        launch_named(stage_names[stage], stream, spec_.cycles);
      }
    }
  } else {
    launch_named("validate_spin_kernel", 0, spec_.cycles);
    launch_named("validate_spin_kernel", 1, spec_.cycles);
  }
}

int ScenarioRunner::run() {
  warmup();

  ActivityRecorder recorder;
  recorder.enable(csv_path_, run_id_, 0);

  const uint64_t wall_start = now_ns();
  measure();
  check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize");
  const uint64_t wall_end = now_ns();

  const uint64_t flush_ns = recorder.flush();
  recorder.disable();
  const uint64_t close_ns = recorder.close_csv();
  const ActivityRecorderStats stats = recorder.stats();

  write_summary(wall_end - wall_start, flush_ns, close_ns, stats);
  std::printf(
      "scenario %c: kernels=%llu streams=%zu dropped=%llu wall=%.3f ms\n",
      spec_.id, static_cast<unsigned long long>(stats.kernel_records),
      stats.streams.size(),
      static_cast<unsigned long long>(stats.dropped_records),
      static_cast<double>(wall_end - wall_start) / 1e6);

  check_cuda(cudaFree(device_out_), "cudaFree");
  check_cuda(cudaEventDestroy(event_), "cudaEventDestroy");
  check_cuda(cudaStreamDestroy(streams_[0]), "cudaStreamDestroy(0)");
  check_cuda(cudaStreamDestroy(streams_[1]), "cudaStreamDestroy(1)");
  return 0;
}

void ScenarioRunner::write_summary(uint64_t wall_ns, uint64_t flush_ns,
                                   uint64_t close_ns,
                                   const ActivityRecorderStats& stats) {
  cudaDeviceProp prop{};
  check_cuda(cudaGetDeviceProperties(&prop, 0), "cudaGetDeviceProperties");

  std::ofstream out(out_dir_ + "/summary.json", std::ios::out | std::ios::trunc);
  if (!out) {
    throw std::runtime_error("cannot open summary.json");
  }

  out << "{\n";
  out << "  \"schema\": \"bubblescope.multistream_validation.v1\",\n";
  out << "  \"run_id\": \"" << json_escape(run_id_) << "\",\n";
  out << "  \"scenario\": \"" << spec_.id << "\",\n";
  out << "  \"scenario_name\": \"" << json_escape(spec_.name) << "\",\n";
  out << "  \"scenario_description\": \"" << json_escape(spec_.description)
      << "\",\n";
  out << "  \"device\": {\"name\": \"" << json_escape(prop.name)
      << "\", \"sm_count\": " << prop.multiProcessorCount
      << ", \"compute_capability\": \"" << prop.major << "." << prop.minor
      << "\"},\n";
  out << "  \"phase_id\": 0,\n";
  out << "  \"grid\": [" << kGridBlocks << ", 1, 1],\n";
  out << "  \"block\": [" << kBlockThreads << ", 1, 1],\n";
  out << "  \"wait_event\": " << (spec_.wait_event ? "true" : "false")
      << ",\n";
  out << "  \"wall_ns\": " << wall_ns << ",\n";
  out << "  \"launches\": [\n";
  for (size_t i = 0; i < marks_.size(); ++i) {
    const LaunchMark& mark = marks_[i];
    out << "    {\"kernel\": \"" << json_escape(mark.kernel)
        << "\", \"stream_index\": " << mark.stream_index
        << ", \"cycles\": " << mark.cycles
        << ", \"host_start_ns\": " << mark.host_start_ns
        << ", \"host_launch_done_ns\": " << mark.host_launch_done_ns << "}";
    out << (i + 1 == marks_.size() ? "\n" : ",\n");
  }
  out << "  ],\n";
  out << "  \"activity\": {\n";
  out << "    \"csv\": \"activity_trace.csv\",\n";
  out << "    \"flush_ns\": " << flush_ns << ",\n";
  out << "    \"close_ns\": " << close_ns << ",\n";
  out << "    \"buffers_completed\": " << stats.buffers_completed << ",\n";
  out << "    \"kernel_records\": " << stats.kernel_records << ",\n";
  out << "    \"memcpy_records\": " << stats.memcpy_records << ",\n";
  out << "    \"memset_records\": " << stats.memset_records << ",\n";
  out << "    \"csv_rows\": " << stats.csv_rows << ",\n";
  out << "    \"dropped_records\": " << stats.dropped_records << ",\n";
  out << "    \"kernel_busy_ns\": " << stats.kernel_busy_ns << ",\n";
  out << "    \"min_start_ns\": "
      << (stats.min_start_ns == UINT64_MAX ? 0 : stats.min_start_ns) << ",\n";
  out << "    \"max_end_ns\": " << stats.max_end_ns << ",\n";
  out << "    \"stream_ids\": [";
  bool first = true;
  for (uint32_t stream : stats.streams) {
    if (!first) out << ", ";
    out << stream;
    first = false;
  }
  out << "]\n";
  out << "  }\n";
  out << "}\n";
  out.close();
  if (!out) {
    throw std::runtime_error("failed to write summary.json");
  }
}

ScenarioSpec scenario_spec(char id) {
  switch (id) {
    case 'A':
      return {'A', "independent_streams",
              "Two independent streams with no dependency. Overlap is "
              "observed and reported but not required.",
              8000000, 1, false};
    case 'B':
      return {'B', "real_overlap",
              "Two long single-block kernels on independent streams. The "
              "intervals must overlap by at least half of the shorter "
              "kernel.",
              40000000, 1, false};
    case 'C':
      return {'C', "event_dependency",
              "Stream 2 waits on a CUDA event recorded after stream 1's "
              "kernel. Kernel 2 must start at or after kernel 1 ends.",
              15000000, 1, true};
    case 'D':
      return {'D', "multiple_kernels_per_stream",
              "Three sequential kernels per stream on two streams. Per-stream "
              "order and non-overlap must hold.",
              6000000, 3, false};
    default:
      throw std::runtime_error("scenario must be A, B, C, or D");
  }
}

void usage(const char* argv0) {
  std::fprintf(stderr,
               "usage: %s --scenario A|B|C|D --out-dir DIR [--run-id ID]\n",
               argv0);
}

}  // namespace

int main(int argc, char** argv) {
  std::string scenario;
  std::string out_dir;
  std::string run_id;

  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    if (arg == "--scenario" && i + 1 < argc) {
      scenario = argv[++i];
    } else if (arg == "--out-dir" && i + 1 < argc) {
      out_dir = argv[++i];
    } else if (arg == "--run-id" && i + 1 < argc) {
      run_id = argv[++i];
    } else {
      usage(argv[0]);
      return 1;
    }
  }
  if (scenario.size() != 1 || out_dir.empty()) {
    usage(argv[0]);
    return 1;
  }

  try {
    const ScenarioSpec spec = scenario_spec(scenario[0]);
    if (run_id.empty()) {
      run_id = std::string("multistream_") + spec.id;
    }
    ScenarioRunner runner(spec, out_dir, run_id);
    return runner.run();
  } catch (const std::exception& error) {
    std::fprintf(stderr, "multistream_validation: %s\n", error.what());
    return 2;
  }
}
