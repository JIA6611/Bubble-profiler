# Phase 1 Multi-stream Activity Validation

| Scenario | Name | Kernels | Streams | Dropped | Overlap/Gap | Result |
|---|---|---|---|---|---|---|
| A | independent_streams | 2 | 2 | 0 | overlap=910593 ns (0.286 of shorter) | PASS |
| B | real_overlap | 2 | 2 | 0 | overlap=13634213 ns (0.857 of shorter) | PASS |
| C | event_dependency | 2 | 2 | 0 | gap=2880 ns | PASS |
| D | multiple_kernels_per_stream | 6 | 2 | 0 | per-stream order | PASS |

## Checks

### Scenario A - independent_streams

- [PASS] kernel_count: records=2 expected=2
- [PASS] kernel_names: records=['validate_spin_kernel', 'validate_spin_kernel'] expected=['validate_spin_kernel', 'validate_spin_kernel']
- [PASS] dropped_records_zero: dropped=0
- [PASS] correlation_ids_unique: unique=2 records=2
- [PASS] timestamps_monotonic_per_record: end_ns >= start_ns for every record
- [PASS] duration_matches_timestamps: duration_ns equals end_ns - start_ns and is positive
- [PASS] grid_block_match: grid=(1, 1, 1) block=(64, 1, 1)
- [PASS] phase_id_attribution: all phase_id=0
- [PASS] stream_ids_reported: csv_streams=2 summary_streams=2
- [PASS] distinct_streams: streams=2 expected=2

### Scenario B - real_overlap

- [PASS] kernel_count: records=2 expected=2
- [PASS] kernel_names: records=['validate_spin_kernel', 'validate_spin_kernel'] expected=['validate_spin_kernel', 'validate_spin_kernel']
- [PASS] dropped_records_zero: dropped=0
- [PASS] correlation_ids_unique: unique=2 records=2
- [PASS] timestamps_monotonic_per_record: end_ns >= start_ns for every record
- [PASS] duration_matches_timestamps: duration_ns equals end_ns - start_ns and is positive
- [PASS] grid_block_match: grid=(1, 1, 1) block=(64, 1, 1)
- [PASS] phase_id_attribution: all phase_id=0
- [PASS] stream_ids_reported: csv_streams=2 summary_streams=2
- [PASS] distinct_streams: streams=2 expected=2
- [PASS] real_overlap_at_least_half: overlap=13634213 shorter=15908902 fraction=0.857
- [PASS] busy_fraction_of_span: busy=18184102 span=18184102 fraction=1.000

### Scenario C - event_dependency

- [PASS] kernel_count: records=2 expected=2
- [PASS] kernel_names: records=['validate_spin_kernel', 'validate_spin_kernel'] expected=['validate_spin_kernel', 'validate_spin_kernel']
- [PASS] dropped_records_zero: dropped=0
- [PASS] correlation_ids_unique: unique=2 records=2
- [PASS] timestamps_monotonic_per_record: end_ns >= start_ns for every record
- [PASS] duration_matches_timestamps: duration_ns equals end_ns - start_ns and is positive
- [PASS] grid_block_match: grid=(1, 1, 1) block=(64, 1, 1)
- [PASS] phase_id_attribution: all phase_id=0
- [PASS] stream_ids_reported: csv_streams=2 summary_streams=2
- [PASS] distinct_streams: streams=2 expected=2
- [PASS] event_dependency_no_overlap: kernel intervals do not overlap
- [PASS] event_dependency_ordering: kernel2.start - kernel1.end = 2880 ns
- [PASS] event_dependency_serialized: sum_durations=11932742 gpu_span=11935622

### Scenario D - multiple_kernels_per_stream

- [PASS] kernel_count: records=6 expected=6
- [PASS] kernel_names: records=['validate_stage1_kernel', 'validate_stage1_kernel', 'validate_stage2_kernel', 'validate_stage2_kernel', 'validate_stage3_kernel', 'validate_stage3_kernel'] expected=['validate_stage1_kernel', 'validate_stage1_kernel', 'validate_stage2_kernel', 'validate_stage2_kernel', 'validate_stage3_kernel', 'validate_stage3_kernel']
- [PASS] dropped_records_zero: dropped=0
- [PASS] correlation_ids_unique: unique=6 records=6
- [PASS] timestamps_monotonic_per_record: end_ns >= start_ns for every record
- [PASS] duration_matches_timestamps: duration_ns equals end_ns - start_ns and is positive
- [PASS] grid_block_match: grid=(1, 1, 1) block=(64, 1, 1)
- [PASS] phase_id_attribution: all phase_id=0
- [PASS] stream_ids_reported: csv_streams=2 summary_streams=2
- [PASS] distinct_streams: streams=2 expected=2
- [PASS] per_stream_stage_order: stream=13 names=['validate_stage1_kernel', 'validate_stage2_kernel', 'validate_stage3_kernel']; stream=14 names=['validate_stage1_kernel', 'validate_stage2_kernel', 'validate_stage3_kernel']
- [PASS] per_stream_sequential: each stream's next kernel starts at/after the previous end
- [PASS] three_kernels_per_stream: counts=[3, 3]
