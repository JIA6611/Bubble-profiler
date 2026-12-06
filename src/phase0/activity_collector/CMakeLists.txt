add_executable(activity_collector activity_collector.cu)
target_include_directories(activity_collector PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(activity_collector
  PRIVATE bubblescope_phase0_workload ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)
