add_executable(probe_device_support probe_device_support.cu)
target_include_directories(probe_device_support PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(probe_device_support PRIVATE ${CUPTI_LIBRARY} CUDA::cuda_driver)

add_executable(enumerate_metrics enumerate_metrics.cu)
target_include_directories(enumerate_metrics PRIVATE ${CUPTI_INCLUDE_DIR})
target_link_libraries(enumerate_metrics PRIVATE ${CUPTI_LIBRARY} CUDA::cuda_driver)
