add_executable(clock_offset_probe clock_offset_probe.cu)
target_include_directories(clock_offset_probe PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(clock_offset_probe
  PRIVATE ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)
