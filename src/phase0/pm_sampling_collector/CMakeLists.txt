add_executable(pm_sampling_collector pm_sampling_collector.cu)
target_include_directories(pm_sampling_collector PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(pm_sampling_collector
  PRIVATE bubblescope_phase0_workload ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)
