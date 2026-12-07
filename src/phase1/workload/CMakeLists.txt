add_library(bubblescope_phase1_workload STATIC
  synthetic_workloads.cu
  operator_workloads.cu)
target_include_directories(bubblescope_phase1_workload
  PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(bubblescope_phase1_workload
  PUBLIC CUDA::cudart CUDA::cublas CUDA::cublasLt)
