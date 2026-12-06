// BubbleScope Phase 0 - CUPTI timestamp vs CLOCK_REALTIME offset probe.
//
// Measures the offset between cuptiGetTimestamp() and CLOCK_REALTIME on GB10.
// Each sample brackets one clock read with two reads of the other clock, so the
// bracket width is a local uncertainty bound:
//
//   even i: realtime r0, CUPTI c, realtime r1
//           offset ~= (r0 + r1) / 2 - c, uncertainty = (r1 - r0) / 2
//   odd  i: CUPTI c0, realtime r, CUPTI c1
//           offset ~= r - (c0 + c1) / 2, uncertainty = (c1 - c0) / 2
//
// This establishes whether CUPTI timestamps can be mapped to host time. It does
// not measure PM Sampling sample timestamps, which are unavailable while
// counter access is blocked.
//
// Usage: clock_offset_probe --out DIR [--samples N]

#include <cupti.h>
#include <cuda_runtime.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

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

uint64_t realtime_ns() {
  timespec ts{};
  clock_gettime(CLOCK_REALTIME, &ts);
  return static_cast<uint64_t>(ts.tv_sec) * 1000000000ull +
         static_cast<uint64_t>(ts.tv_nsec);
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

struct Stats {
  double mean = 0.0;
  double stdev = 0.0;
  int64_t min = 0;
  int64_t max = 0;
  int64_t p05 = 0;
  int64_t median = 0;
  int64_t p95 = 0;
};

Stats compute_stats(std::vector<int64_t> values) {
  Stats stats;
  if (values.empty()) return stats;
  std::sort(values.begin(), values.end());
  long double sum = 0.0L;
  for (int64_t v : values) sum += static_cast<long double>(v);
  stats.mean = static_cast<double>(sum / values.size());
  long double variance = 0.0L;
  for (int64_t v : values) {
    const long double d = static_cast<long double>(v) - stats.mean;
    variance += d * d;
  }
  stats.stdev =
      std::sqrt(static_cast<double>(variance / values.size()));
  stats.min = values.front();
  stats.max = values.back();
  auto pick = [&](double fraction) {
    const size_t index = static_cast<size_t>(
        fraction * static_cast<double>(values.size() - 1));
    return values[index];
  };
  stats.p05 = pick(0.05);
  stats.median = pick(0.5);
  stats.p95 = pick(0.95);
  return stats;
}

}  // namespace

int main(int argc, char** argv) {
  std::string out_dir;
  int samples = 2000;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--out") == 0 && i + 1 < argc) {
      out_dir = argv[++i];
    } else if (std::strcmp(argv[i], "--samples") == 0 && i + 1 < argc) {
      samples = std::atoi(argv[++i]);
    } else {
      std::fprintf(stderr, "usage: %s --out DIR [--samples N]\n", argv[0]);
      return 2;
    }
  }
  if (out_dir.empty() || samples < 10) {
    std::fprintf(stderr, "usage: %s --out DIR [--samples N>=10]\n", argv[0]);
    return 2;
  }

  try {
    std::filesystem::create_directories(out_dir);
    cudaFree(nullptr);

    uint32_t cupti_version = 0;
    CUPTI_CHECK(cuptiGetVersion(&cupti_version));

    std::vector<int64_t> offsets;
    offsets.reserve(samples);
    std::ofstream csv(out_dir + "/clock_offset_samples.csv",
                      std::ios::out | std::ios::trunc);
    if (!csv) throw std::runtime_error("cannot open clock_offset_samples.csv");
    csv << "sample,order,read_a_ns,read_b_ns,bracket_ns,offset_ns\n";

    for (int i = 0; i < samples; ++i) {
      const bool cupti_first = (i % 2) == 1;
      if (!cupti_first) {
        const uint64_t r0 = realtime_ns();
        uint64_t c = 0;
        CUPTI_CHECK(cuptiGetTimestamp(&c));
        const uint64_t r1 = realtime_ns();
        const int64_t offset =
            static_cast<int64_t>((r0 + r1) / 2) - static_cast<int64_t>(c);
        offsets.push_back(offset);
        csv << i << ",realtime_cupti_realtime," << r0 << ',' << r1 << ','
            << (r1 - r0) << ',' << offset << '\n';
      } else {
        uint64_t c0 = 0;
        CUPTI_CHECK(cuptiGetTimestamp(&c0));
        const uint64_t r = realtime_ns();
        uint64_t c1 = 0;
        CUPTI_CHECK(cuptiGetTimestamp(&c1));
        const int64_t offset =
            static_cast<int64_t>(r) -
            static_cast<int64_t>((c0 + c1) / 2);
        offsets.push_back(offset);
        csv << i << ",cupti_realtime_cupti," << c0 << ',' << c1 << ','
            << (c1 - c0) << ',' << offset << '\n';
      }
    }
    csv.flush();
    if (!csv) throw std::runtime_error("failed to flush clock samples");
    csv.close();

    const Stats stats = compute_stats(offsets);
    // Robust spread: median absolute deviation.
    std::vector<int64_t> deviations;
    deviations.reserve(offsets.size());
    for (int64_t v : offsets) deviations.push_back(std::llabs(v - stats.median));
    const Stats mad = compute_stats(deviations);

    std::ostringstream json;
    json << "{\n"
         << "  \"schema\": \"bubblescope.clock_offset.v1\",\n"
         << "  \"generated_at\": \"" << iso8601_now() << "\",\n"
         << "  \"host\": \"spark-76b8\",\n"
         << "  \"cupti_api_version\": " << cupti_version << ",\n"
         << "  \"samples\": " << offsets.size() << ",\n"
         << "  \"definition\": \"offset_ns = CLOCK_REALTIME_ns - "
            "cuptiGetTimestamp_ns\",\n"
         << "  \"offset_ns\": {\"mean\": " << std::fixed
         << std::setprecision(3) << stats.mean << ", \"stdev\": " << stats.stdev
         << ", \"min\": " << stats.min << ", \"p05\": " << stats.p05
         << ", \"median\": " << stats.median << ", \"p95\": " << stats.p95
         << ", \"max\": " << stats.max << "},\n"
         << "  \"median_absolute_deviation_ns\": " << mad.median << ",\n"
         << "  \"interpretation\": \"A small stable offset means CUPTI "
            "timestamps can be mapped to host time; it does not establish the "
            "PM Sampling timestamp domain\"\n"
         << "}\n";
    write_atomic(out_dir + "/clock_offset_summary.json", json.str());

    std::cout << "clock_offset_probe: samples=" << offsets.size()
              << " offset_ns median=" << stats.median
              << " p05=" << stats.p05 << " p95=" << stats.p95
              << " mad=" << mad.median << " min=" << stats.min
              << " max=" << stats.max << "\n";
    std::cout << "clock_offset_probe: wrote " << out_dir
              << "/clock_offset_summary.json\n";
    return 0;
  } catch (const std::exception& ex) {
    std::fprintf(stderr, "clock_offset_probe: %s\n", ex.what());
    return 1;
  }
}
