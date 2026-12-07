add_executable(phase1_operator_correctness operator_correctness_main.cu)
target_link_libraries(phase1_operator_correctness
  PRIVATE bubblescope_phase1_workload
          CUDA::cudart CUDA::cublas CUDA::cublasLt)
