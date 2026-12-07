add_executable(benchmark_runner benchmark_runner.cu)
target_include_directories(benchmark_runner
  PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/../infrastructure/config
          ${CMAKE_CURRENT_SOURCE_DIR}/../infrastructure/hash)
target_link_libraries(benchmark_runner
  PRIVATE bubblescope_phase1_instrumentation
          bubblescope_phase1_workload
          CUDA::cudart CUDA::cuda_driver)
