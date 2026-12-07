add_library(bubblescope_phase1_instrumentation STATIC
  activity_recorder.cu
  pm_sampler.cu)
target_include_directories(bubblescope_phase1_instrumentation
  PUBLIC ${CMAKE_CURRENT_SOURCE_DIR} ${CUPTI_INCLUDE_DIR})
target_link_libraries(bubblescope_phase1_instrumentation
  PUBLIC ${CUPTI_LIBRARY} CUDA::cudart CUDA::cuda_driver)
