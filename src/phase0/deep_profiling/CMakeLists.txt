add_executable(deep_profiling_probe deep_profiling_probe.cu)
target_include_directories(deep_profiling_probe PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(deep_profiling_probe
  PRIVATE ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)

add_executable(pc_sampling_collector pc_sampling_collector.cu)
target_include_directories(pc_sampling_collector PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(pc_sampling_collector
  PRIVATE ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)
