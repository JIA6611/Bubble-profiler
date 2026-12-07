cmake_minimum_required(VERSION 3.28)

project(BubbleScope
        VERSION 0.1.0
        DESCRIPTION "Context-aware GPU performance bubble detection and attribution"
        LANGUAGES CXX CUDA)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_CUDA_STANDARD 17)
set(CMAKE_CUDA_STANDARD_REQUIRED ON)

# GB10 is compute capability 12.1. Override only for cross-compilation experiments.
if(NOT DEFINED CMAKE_CUDA_ARCHITECTURES)
  set(CMAKE_CUDA_ARCHITECTURES 121)
endif()

find_package(CUDAToolkit 13.0 REQUIRED)

# CUPTI ships inside the CUDA toolkit for SBSA in CUDA 13.
# Headers:  ${CUDAToolkit_INCLUDE_DIRS}
# Library:  ${CUDAToolkit_LIBRARY_DIR}/libcupti.so
find_path(CUPTI_INCLUDE_DIR
  NAMES cupti.h
  HINTS "${CUDAToolkit_INCLUDE_DIRS}" "${CUDAToolkit_INCLUDE_DIR}"
  REQUIRED)
find_library(CUPTI_LIBRARY
  NAMES cupti
  HINTS "${CUDAToolkit_LIBRARY_DIR}"
  REQUIRED)

message(STATUS "BubbleScope: CUPTI headers: ${CUPTI_INCLUDE_DIR}")
message(STATUS "BubbleScope: CUPTI library: ${CUPTI_LIBRARY}")

# Phase 0 targets are added as each milestone lands.
# M2: metric capability probe. M3: activity_collector. M4: pm_sampling_collector.
# M5: dual_collector. Each source directory is added with its implementation commit so
# that every commit builds.
add_subdirectory(src/phase0/metric_inventory)
add_subdirectory(src/phase0/workload)
add_subdirectory(src/phase0/activity_collector)
add_subdirectory(src/phase0/pm_sampling_collector)
add_subdirectory(src/phase0/alignment)
add_subdirectory(src/phase0/dual_collector)
add_subdirectory(src/phase0/deep_profiling)

# Phase 1 infrastructure: shared instrumentation, workloads, validation, runner.
add_subdirectory(src/phase1/infrastructure/instrumentation)
add_subdirectory(src/phase1/workload)
add_subdirectory(src/phase1/multistream)
add_subdirectory(src/phase1/runner)
add_subdirectory(tests/phase1)

enable_testing()
