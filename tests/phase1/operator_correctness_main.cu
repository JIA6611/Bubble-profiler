// P1-M1 operator correctness entry point. Exit codes are fixed by
// docs/phase1/P1-M1-validation.md and design section 5.5:
//   0 pass, 1 numerical/determinism failure, 2 environment/setup, 3 unsupported.

#include "workload.h"

#include <cstdio>
#include <cstring>
#include <string>

int main(int argc, char** argv) {
  std::string json_path = "reports/phase1/correctness.json";
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "--json") == 0 && i + 1 < argc) {
      json_path = argv[++i];
    } else if (std::strcmp(argv[i], "--help") == 0) {
      std::printf(
          "usage: %s [--json PATH]\n"
          "  exit 0 pass, 1 numerical/determinism failure, "
          "2 environment/setup failure, 3 unsupported case\n",
          argv[0]);
      return 2;
    } else {
      std::fprintf(stderr, "unknown argument: %s\n", argv[i]);
      return 2;
    }
  }

  std::string error;
  const int code =
      bubblescope::phase1::run_operator_correctness(json_path, &error);
  if (!error.empty()) {
    std::fprintf(stderr, "operator correctness: %s\n", error.c_str());
  }
  std::printf("operator correctness exit %d, json=%s\n", code,
              json_path.c_str());
  return code;
}
