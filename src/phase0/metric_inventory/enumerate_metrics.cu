// BubbleScope Phase 0 - PM Sampling metric inventory.
//
// Enumerates the base metrics exposed by the CUPTI Profiler Host API for
// CUPTI_PROFILER_TYPE_PM_SAMPLING on the current device, and optionally builds
// a one-metric config image for each metric to record how many hardware passes
// it requires. A config image with numOfPasses == 1 is the precondition for
// use with cuptiPmSamplingSetConfig (multi-pass is rejected there).
//
// Counter availability image: CUPTI documents it as "required for future chip
// support". On an already-supported chip the host-side enumeration may work
// with a null image. This tool tries null first, then a zero-filled image of
// the reported size, and records which mode succeeded. It never fabricates
// metric values; it only enumerates names/properties and pass counts.
//
// This tool does not modify any system configuration.

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <set>
#include <string>
#include <vector>

#include <cuda.h>
#include <cupti.h>
#include <cupti_target.h>
#include <cupti_profiler_target.h>
#include <cupti_profiler_host.h>
#include <cupti_pmsampling.h>

namespace {

void print_result(CUptiResult result, const char* what) {
  if (result != CUPTI_SUCCESS) {
    const char* err = nullptr;
    cuptiGetResultString(result, &err);
    std::fprintf(stderr, "%s failed: %d (%s)\n", what, static_cast<int>(result),
                 err ? err : "unknown");
  }
}

const char* metric_type_name(CUpti_MetricType type) {
  switch (type) {
    case CUPTI_METRIC_TYPE_COUNTER: return "COUNTER";
    case CUPTI_METRIC_TYPE_RATIO: return "RATIO";
    case CUPTI_METRIC_TYPE_THROUGHPUT: return "THROUGHPUT";
    default: return "UNKNOWN";
  }
}

std::string csv_escape(const std::string& value) {
  bool needs_quotes = value.find_first_of(",\"\n") != std::string::npos;
  if (!needs_quotes) return value;
  std::string out = "\"";
  for (char c : value) {
    if (c == '"') out += '"';
    out += c;
  }
  out += '"';
  return out;
}

std::string json_escape(const std::string& value) {
  std::string out;
  for (char c : value) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (static_cast<unsigned char>(c) < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        } else {
          out += c;
        }
    }
  }
  return out;
}

struct MetricRecord {
  std::string name;
  std::string type;
  std::string hw_unit;
  std::string description;
  int passes = -1;          // -1 = not tested, 0 = error, >0 = pass count
  CUptiResult pass_status = CUPTI_SUCCESS;
};

// Returns CUPTI_ERROR_NOT_SUPPORTED-style failure for multi-pass configs; the
// pass count itself is still reported by the host API.
CUptiResult build_config_image(CUpti_Profiler_Host_Object* host,
                               std::vector<const char*>& metrics,
                               std::vector<uint8_t>& config_image,
                               size_t* num_passes) {
  CUpti_Profiler_Host_ConfigAddMetrics_Params add = {
      CUpti_Profiler_Host_ConfigAddMetrics_Params_STRUCT_SIZE};
  add.pHostObject = host;
  add.ppMetricNames = metrics.data();
  add.numMetrics = metrics.size();
  CUptiResult res = cuptiProfilerHostConfigAddMetrics(&add);
  if (res != CUPTI_SUCCESS) return res;

  CUpti_Profiler_Host_GetConfigImageSize_Params size_params = {
      CUpti_Profiler_Host_GetConfigImageSize_Params_STRUCT_SIZE};
  size_params.pHostObject = host;
  res = cuptiProfilerHostGetConfigImageSize(&size_params);
  if (res != CUPTI_SUCCESS) return res;
  config_image.resize(size_params.configImageSize);

  CUpti_Profiler_Host_GetConfigImage_Params image_params = {
      CUpti_Profiler_Host_GetConfigImage_Params_STRUCT_SIZE};
  image_params.pHostObject = host;
  image_params.pConfigImage = config_image.data();
  image_params.configImageSize = config_image.size();
  res = cuptiProfilerHostGetConfigImage(&image_params);
  if (res != CUPTI_SUCCESS) return res;

  CUpti_Profiler_Host_GetNumOfPasses_Params pass_params = {
      CUpti_Profiler_Host_GetNumOfPasses_Params_STRUCT_SIZE};
  pass_params.pConfigImage = config_image.data();
  pass_params.configImageSize = config_image.size();
  res = cuptiProfilerHostGetNumOfPasses(&pass_params);
  if (res != CUPTI_SUCCESS) return res;
  if (num_passes != nullptr) *num_passes = pass_params.numOfPasses;
  return CUPTI_SUCCESS;
}

}  // namespace

int main(int argc, char** argv) {
  std::string out_dir = "data/phase0/processed";
  std::string availability_mode_request = "auto";
  std::string explicit_metrics;
  std::string metrics_file;
  bool test_passes = false;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--out-dir") == 0 && i + 1 < argc) {
      out_dir = argv[++i];
    } else if (std::strcmp(argv[i], "--passes") == 0) {
      test_passes = true;
    } else if (std::strcmp(argv[i], "--availability") == 0 && i + 1 < argc) {
      availability_mode_request = argv[++i];
    } else if (std::strcmp(argv[i], "--test-metrics") == 0 && i + 1 < argc) {
      explicit_metrics = argv[++i];
    } else if (std::strcmp(argv[i], "--metrics-file") == 0 && i + 1 < argc) {
      metrics_file = argv[++i];
    } else {
      std::fprintf(stderr,
                   "usage: %s [--out-dir DIR] [--passes] "
                   "[--availability auto|null|zeros] [--test-metrics a,b,c] "
                   "[--metrics-file FILE]\n",
                   argv[0]);
      return 2;
    }
  }

  CUresult drv = cuInit(0);
  if (drv != CUDA_SUCCESS) return 1;

  CUpti_Profiler_Initialize_Params init = {CUpti_Profiler_Initialize_Params_STRUCT_SIZE};
  CUptiResult res = cuptiProfilerInitialize(&init);
  print_result(res, "cuptiProfilerInitialize");
  if (res != CUPTI_SUCCESS) return 1;

  CUpti_Device_GetChipName_Params chip = {CUpti_Device_GetChipName_Params_STRUCT_SIZE};
  chip.deviceIndex = 0;
  res = cuptiDeviceGetChipName(&chip);
  print_result(res, "cuptiDeviceGetChipName");
  if (res != CUPTI_SUCCESS || chip.pChipName == nullptr) return 1;
  const std::string chip_name = chip.pChipName;
  std::printf("chip_name,%s\n", chip_name.c_str());

  // Size of the availability image (this query succeeds without counter access).
  CUpti_PmSampling_GetCounterAvailability_Params avail = {
      CUpti_PmSampling_GetCounterAvailability_Params_STRUCT_SIZE};
  avail.deviceIndex = 0;
  res = cuptiPmSamplingGetCounterAvailability(&avail);
  print_result(res, "cuptiPmSamplingGetCounterAvailability(size)");
  const size_t avail_size = avail.counterAvailabilityImageSize;
  std::printf("availability_image_size,%zu\n", avail_size);

  // Try host init with a null availability image (auto mode), or force the
  // requested mode. A zero-filled image is a fallback only; it is not a valid
  // availability image and is recorded as such.
  std::vector<uint8_t> zeros;
  std::string availability_mode = "null";
  CUpti_Profiler_Host_Initialize_Params host_init = {
      CUpti_Profiler_Host_Initialize_Params_STRUCT_SIZE};
  host_init.profilerType = CUPTI_PROFILER_TYPE_PM_SAMPLING;
  host_init.pChipName = chip_name.c_str();
  host_init.pCounterAvailabilityImage = nullptr;

  if (availability_mode_request == "zeros") {
    zeros.assign(avail_size, 0);
    host_init.pCounterAvailabilityImage = zeros.data();
    availability_mode = "zero-filled";
  }

  res = cuptiProfilerHostInitialize(&host_init);
  if (res != CUPTI_SUCCESS && availability_mode_request == "auto") {
    print_result(res, "cuptiProfilerHostInitialize(null availability)");
    zeros.assign(avail_size, 0);
    host_init.pCounterAvailabilityImage = zeros.data();
    availability_mode = "zero-filled";
    res = cuptiProfilerHostInitialize(&host_init);
    print_result(res, "cuptiProfilerHostInitialize(zero availability)");
  }
  if (res != CUPTI_SUCCESS) {
    std::printf("host_init_status,BLOCKED\n");
    CUpti_Profiler_DeInitialize_Params deinit = {
        CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
    cuptiProfilerDeInitialize(&deinit);
    return 3;
  }
  CUpti_Profiler_Host_Object* host = host_init.pHostObject;
  std::printf("host_init_status,OK,availability_mode,%s\n", availability_mode.c_str());

  // Optional: test each metric from a file and write per-metric pass results.
  // A failed ConfigAddMetrics poisons the host object, so each metric gets a
  // fresh host object.
  if (!metrics_file.empty()) {
    {
      CUpti_Profiler_Host_Deinitialize_Params host_deinit = {
          CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
      host_deinit.pHostObject = host;
      cuptiProfilerHostDeinitialize(&host_deinit);
    }
    host = nullptr;

    std::ifstream in(metrics_file);
    if (!in) {
      std::fprintf(stderr, "cannot open %s\n", metrics_file.c_str());
      return 6;
    }
    std::vector<std::string> names;
    std::string line;
    while (std::getline(in, line)) {
      while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
      if (line.empty() || line[0] == '#') continue;
      names.push_back(line);
    }
    const std::string results_path = out_dir + "/metric_pass_results.csv";
    std::ofstream out(results_path);
    out << "metric_name,result,error,passes,pm_sampling_schedulable\n";
    size_t ok = 0, single = 0;
    for (const auto& name : names) {
      CUpti_Profiler_Host_Object* fresh_host = nullptr;
      CUpti_Profiler_Host_Initialize_Params fresh = {
          CUpti_Profiler_Host_Initialize_Params_STRUCT_SIZE};
      fresh.profilerType = CUPTI_PROFILER_TYPE_PM_SAMPLING;
      fresh.pChipName = chip_name.c_str();
      fresh.pCounterAvailabilityImage = nullptr;
      CUptiResult r = cuptiProfilerHostInitialize(&fresh);
      size_t passes = 0;
      if (r == CUPTI_SUCCESS) {
        fresh_host = fresh.pHostObject;
        std::vector<const char*> one{name.c_str()};
        std::vector<uint8_t> config;
        r = build_config_image(fresh_host, one, config, &passes);
        CUpti_Profiler_Host_Deinitialize_Params host_deinit = {
            CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
        host_deinit.pHostObject = fresh_host;
        cuptiProfilerHostDeinitialize(&host_deinit);
      }
      const char* err = nullptr;
      cuptiGetResultString(r, &err);
      const bool schedulable = (r == CUPTI_SUCCESS && passes == 1);
      if (r == CUPTI_SUCCESS) ++ok;
      if (schedulable) ++single;
      out << csv_escape(name) << ',' << static_cast<int>(r) << ','
          << csv_escape(err ? err : "unknown") << ','
          << (r == CUPTI_SUCCESS ? static_cast<int>(passes) : 0) << ','
          << (schedulable ? "true" : "false") << '\n';
    }
    out.close();
    std::printf("metrics_file_test,count=%zu,success=%zu,single_pass=%zu\n",
                names.size(), ok, single);
    std::printf("wrote,%s\n", results_path.c_str());
    CUpti_Profiler_DeInitialize_Params deinit = {
        CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
    cuptiProfilerDeInitialize(&deinit);
    return 0;
  }

  // Optional: test an explicit metric list and report the pass count.
  if (!explicit_metrics.empty()) {
    std::vector<std::string> split;
    std::string current;
    for (char c : explicit_metrics) {
      if (c == ',') { split.push_back(current); current.clear(); } else { current += c; }
    }
    if (!current.empty()) split.push_back(current);
    std::vector<const char*> names;
    for (const auto& name : split) names.push_back(name.c_str());
    std::vector<uint8_t> config;
    size_t passes = 0;
    CUptiResult test_res = build_config_image(host, names, config, &passes);
    const char* err = nullptr;
    cuptiGetResultString(test_res, &err);
    std::printf("explicit_metrics_test,count=%zu,result=%d,error=%s,passes=%zu\n",
                names.size(), static_cast<int>(test_res), err ? err : "unknown", passes);
    CUpti_Profiler_Host_Deinitialize_Params host_deinit = {
        CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
    host_deinit.pHostObject = host;
    cuptiProfilerHostDeinitialize(&host_deinit);
    CUpti_Profiler_DeInitialize_Params deinit = {
        CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
    cuptiProfilerDeInitialize(&deinit);
    return test_res == CUPTI_SUCCESS ? 0 : 5;
  }

  // Enumerate base metrics by type.
  std::vector<MetricRecord> records;
  std::set<std::string> seen;
  for (int type_index = 0; type_index < CUPTI_METRIC_TYPE__COUNT; ++type_index) {
    CUpti_Profiler_Host_GetBaseMetrics_Params base = {
        CUpti_Profiler_Host_GetBaseMetrics_Params_STRUCT_SIZE};
    base.pHostObject = host;
    base.metricType = static_cast<CUpti_MetricType>(type_index);
    res = cuptiProfilerHostGetBaseMetrics(&base);
    if (res != CUPTI_SUCCESS) {
      print_result(res, "cuptiProfilerHostGetBaseMetrics");
      continue;
    }
    std::printf("base_metrics,type=%s,count=%zu\n",
                metric_type_name(base.metricType), base.numMetrics);
    for (size_t i = 0; i < base.numMetrics; ++i) {
      const char* name = base.ppMetricNames[i];
      if (name == nullptr || !seen.insert(name).second) continue;
      MetricRecord rec;
      rec.name = name;
      rec.type = metric_type_name(base.metricType);

      CUpti_Profiler_Host_GetMetricProperties_Params props = {
          CUpti_Profiler_Host_GetMetricProperties_Params_STRUCT_SIZE};
      props.pHostObject = host;
      props.pMetricName = name;
      CUptiResult prop_res = cuptiProfilerHostGetMetricProperties(&props);
      if (prop_res == CUPTI_SUCCESS) {
        if (props.pDescription != nullptr) rec.description = props.pDescription;
        if (props.pHwUnit != nullptr) rec.hw_unit = props.pHwUnit;
      }
      records.push_back(std::move(rec));
    }
  }
  std::printf("total_unique_base_metrics,%zu\n", records.size());

  if (test_passes) {
    size_t single_pass = 0;
    size_t multi_pass = 0;
    size_t errored = 0;
    size_t errors_printed = 0;
    for (auto& rec : records) {
      std::vector<const char*> metrics{rec.name.c_str()};
      std::vector<uint8_t> config;
      size_t passes = 0;
      CUptiResult pass_res = build_config_image(host, metrics, config, &passes);
      rec.pass_status = pass_res;
      if (pass_res == CUPTI_SUCCESS) {
        rec.passes = static_cast<int>(passes);
        if (passes == 1) ++single_pass; else ++multi_pass;
      } else {
        rec.passes = 0;
        ++errored;
        if (errors_printed < 5) {
          const char* err = nullptr;
          cuptiGetResultString(pass_res, &err);
          std::printf("pass_test_error,metric=%s,result=%d,error=%s\n",
                      rec.name.c_str(), static_cast<int>(pass_res), err ? err : "unknown");
          ++errors_printed;
        }
      }
    }
    std::printf("pass_test,single_pass=%zu,multi_pass=%zu,error=%zu\n",
                single_pass, multi_pass, errored);
  }

  // Write CSV.
  const std::string csv_path = out_dir + "/gb10_metric_inventory.csv";
  std::ofstream csv(csv_path);
  if (!csv) {
    std::fprintf(stderr, "cannot open %s\n", csv_path.c_str());
    return 4;
  }
  csv << "metric_name,metric_type,hw_unit,passes,single_pass_capable,description\n";
  for (const auto& rec : records) {
    std::string single = "unknown";
    if (test_passes) single = (rec.passes == 1) ? "true" : "false";
    csv << csv_escape(rec.name) << ',' << rec.type << ',' << csv_escape(rec.hw_unit)
        << ',' << rec.passes << ',' << single << ','
        << csv_escape(rec.description) << '\n';
  }
  csv.close();
  std::printf("wrote,%s\n", csv_path.c_str());

  // Write JSON.
  const std::string json_path = out_dir + "/gb10_metric_inventory.json";
  std::ofstream json(json_path);
  if (!json) {
    std::fprintf(stderr, "cannot open %s\n", json_path.c_str());
    return 4;
  }
  json << "{\n";
  json << "  \"schema\": \"bubblescope.gb10_metric_inventory.v1\",\n";
  json << "  \"chip_name\": \"" << json_escape(chip_name) << "\",\n";
  json << "  \"host_init_availability_mode\": \"" << availability_mode << "\",\n";
  json << "  \"availability_image_size\": " << avail_size << ",\n";
  json << "  \"passes_tested\": " << (test_passes ? "true" : "false") << ",\n";
  json << "  \"metrics\": [\n";
  for (size_t i = 0; i < records.size(); ++i) {
    const auto& rec = records[i];
    json << "    {\"name\": \"" << json_escape(rec.name) << "\", "
         << "\"type\": \"" << rec.type << "\", "
         << "\"hw_unit\": \"" << json_escape(rec.hw_unit) << "\", "
         << "\"passes\": " << rec.passes << ", "
         << "\"single_pass_capable\": ";
    if (test_passes) {
      json << (rec.passes == 1 ? "true" : "false");
    } else {
      json << "null";
    }
    json << ", \"description\": \"" << json_escape(rec.description) << "\"}";
    if (i + 1 != records.size()) json << ',';
    json << '\n';
  }
  json << "  ]\n}\n";
  json.close();
  std::printf("wrote,%s\n", json_path.c_str());

  CUpti_Profiler_Host_Deinitialize_Params host_deinit = {
      CUpti_Profiler_Host_Deinitialize_Params_STRUCT_SIZE};
  host_deinit.pHostObject = host;
  cuptiProfilerHostDeinitialize(&host_deinit);
  CUpti_Profiler_DeInitialize_Params deinit = {CUpti_Profiler_DeInitialize_Params_STRUCT_SIZE};
  cuptiProfilerDeInitialize(&deinit);
  return 0;
}
