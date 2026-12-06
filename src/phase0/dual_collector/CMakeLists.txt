add_executable(dual_collector dual_collector.cu ../workload/controlled_workload.cu)
target_include_directories(dual_collector PRIVATE
  ${CUPTI_INCLUDE_DIR} ${CMAKE_SOURCE_DIR}/src/phase0/workload)
target_link_libraries(dual_collector
  PRIVATE ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)
target_compile_options(dual_collector PRIVATE $<$<COMPILE_LANGUAGE:CUDA>:-Xptxas=-v>)
