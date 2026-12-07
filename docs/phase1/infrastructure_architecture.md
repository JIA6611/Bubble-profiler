# Phase 1 Infrastructure Architecture

Status: M0.1 design baseline, 2026-12-07.
Branch: `phase1/operator-microbench`.

## 1. Goal and Non-Goals

Goal: one benchmark runner that runs synthetic and future operator workloads with
identical setup, warm-up, stream control, phase markers, Activity/PM Sampling
instrumentation, and output schemas.

Non-goals for P1-M0: bubble detection, root-cause attribution, ERBF, ML models,
operator scheduling, vLLM integration, multi-GPU/NCCL experiments. P1-M0 does not
produce operator resource profiles; it produces the infrastructure that later
milestones will use.

## 2. Layering

```text
config JSON
    |
    v
benchmark_runner (src/phase1/infrastructure/benchmark_runner)
    |
    +-- json config parser (src/phase1/infrastructure/json)
    +-- workload interface (src/phase1/infrastructure/workload_interface.h)
    |       |
    |       v
    |   synthetic_workloads (compute / memory / tiny)
    |
    +-- execution controller (streams, serial/concurrent)
    +-- phase marker (host CLOCK_REALTIME + CUPTI timestamp domain)
    +-- instrumentation
    |       +-- activity recorder  (CUPTI Activity callbacks)
    |       +-- PM sampler         (CUPTI PM Sampling)
    |       +-- PC sampling        (interface reserved; not enabled in M0)
    |
    +-- data writer / metadata
            |
            v
        run directory (raw CSV + JSON)
```

## 3. Reuse of Phase 0

Phase 0 code is the verified reference and is not modified.

- `ActivityRecorder` reuses the CUPTI sequence and record decoding of
  `src/phase0/activity_collector/activity_collector.cu` and
  `src/phase0/dual_collector/dual_collector.cu`: callback registration,
  8 MiB buffers, `CONCURRENT_KERNEL`/`MEMCPY`/`MEMSET`, forced flush,
  dropped-record accounting.
- `PmSampler` reuses the sequence of
  `src/phase0/pm_sampling_collector/pm_sampling_collector.cu` and the dual
  collector: profiler init, chip name, availability fill, host config image,
  single-pass check, set config with GPU time interval, counter data image,
  start/stop, decode, sample info, evaluate.
- The Phase 1 wrappers add lifecycle and multi-stream support; they do not
  change the API order or invent fallbacks. The Phase 0 binaries remain the
  regression reference.
- Phase 0 calibration facts are assumptions carried forward and re-checked:
  Activity/PM timestamps are on the host `CLOCK_REALTIME` ns domain; observed
  offset median 0 ns, p05/p95 -8/+8 ns.

Rationale for a wrapper rather than linking the Phase 0 executables: the Phase 0
tools are monolithic `main()` programs that own the workload. P1-M0 needs the
same instrumentation around arbitrary workloads and stream topologies. The
wrappers are the integration layer, not a second independent collector design.

## 4. Lifecycle

Every run follows a fixed order:

1. Parse and validate JSON configuration.
2. Initialize CUDA context (`cudaFree(nullptr)`).
3. Create streams (serial mode uses one stream; concurrent creates N) and the
   workload; allocate device memory and initialize inputs.
4. Warm-up: configurable launches, then synchronize.
5. Start Activity recorder (if enabled) and run a short labelled post-enable
   warm-up to absorb the one-time CUPTI activation cost.
6. Initialize the PM calibration sampler (if enabled).
7. Calibrate repetitions if `repetitions == 0`, with PM Sampling **running**, so
   the repetition count includes sampling overhead. Calibration launches stay
   in the warm-up phase.
8. Tear down the calibration sampler; CUPTI does not allow `Start` again on a
   used object. Reinitialize a fresh verification sampler, run one timed batch,
   and adjust repetitions; then tear it down and reinitialize the measurement
   sampler.
9. Forced Activity flush while the warm-up phase id is current.
10. Mark measurement phase start.
11. Start PM Sampling immediately **before** the marker (start costs
    milliseconds and is recorded separately).
12. Enqueue measurement repetitions on the configured streams.
13. Synchronize all streams once.
14. Mark measurement phase end.
15. Stop PM Sampling after the end marker; measure stop cost; decode, classify,
    and evaluate samples into the long CSV.
16. Stop Activity; measure forced-flush and CSV-write cost.
17. Write metadata, phases, and summary; free streams, workload buffers, and
    profiler objects.

Allocation, initialization, and workload warm-up happen **before** PM Sampling
starts. No allocation or device synchronization occurs inside the measurement
enqueue loop. One synchronization is used after the loop. PM sampler
initialization, calibration, and verification are warm-up work and are
excluded from the measurement window.

The calibration sampler, verification sampler, and measurement sampler are
separate reinitializations of the same wrapper object. The verification batch
uses a fresh sampler under the same conditions as the measurement; this was
required because the first sampler and the measurement sampler showed
different sampling overhead. PM start, stop, decode, CSV write, and teardown
times are reported individually in `run_summary.json`.

## 5. Phase Marker Semantics

- Host timestamps use `clock_gettime(CLOCK_REALTIME)` in nanoseconds, the
  verified common domain for Activity and PM samples on this host.
- `workload_phases.csv` records setup, allocation, initialization, warm-up,
  measurement, collection, and cleanup intervals, each with `phase_type`.
- `measurement` is the only phase whose interval is used for PM sample
  validity classification. A PM sample is `valid` only when its whole
  evaluation window lies inside `[measurement_start, measurement_end]`.
- A sample overlapping a phase boundary is `boundary`; a sample wholly before
  or after the measurement interval is `outside`; sample 0 with an anomalous
  duration (or an invalid window) is `startup_anomaly`. In Phase 1 the startup
  sample consistently carried a multi-day evaluation window ending near the
  measurement start; its raw values are retained but never used. No
  boundary/outside/startup sample is attributed to the workload.
- PM start and stop are outside the measurement markers. Samples produced
  during those calls are `outside`. This keeps the measurement interval a
  kernel-time interval while preserving the raw sample stream.
- Distinguish host launch delay from GPU idle: host timestamps describe enqueue
  time; kernel start/end timestamps describe execution. A host gap is not
  evidence of GPU idle.

## 6. Streams and Execution Modes

- `serial`: one stream; repetitions are enqueued back-to-back in order.
- `concurrent`: N streams; repetitions are assigned round-robin. All streams
  are synchronized once at the end.
- Stream IDs are recorded by CUPTI. Submission to two streams does not prove
  overlap; overlap is established only from Activity intervals.
- The multi-stream validator (M0.2) covers independent concurrent streams,
  real interval overlap, event dependency, and multi-kernel streams.

## 7. Workload Interface

`src/phase1/infrastructure/workload_interface.h` defines:

```cpp
class BenchmarkWorkload {
 public:
  virtual ~BenchmarkWorkload() = default;
  virtual void allocate() = 0;
  virtual void initialize(cudaStream_t stream) = 0;
  virtual void warmup(cudaStream_t stream) = 0;
  virtual void enqueue(cudaStream_t stream, int stream_slot) = 0;
  virtual void synchronize() = 0;
  virtual void cleanup() = 0;
  virtual const WorkloadInfo& info() const = 0;
};
```

`WorkloadInfo` carries name, type, data type, grid, block, bytes, and a JSON
fragment of parameters for metadata. Future GEMM/Attention/MLP/tiny modules
implement the same interface and register in the factory.

P1-M0 implements three synthetic modules:

- `compute`: FP32 FMA loop, configurable blocks/threads/iters. It is a compute
  load, not a model of Tensor Core GEMM.
- `memory`: grid-stride streaming read/write over a configurable buffer.
  Effective bandwidth is application-level traffic divided by kernel time; it
  is not PMU DRAM bandwidth.
- `tiny`: low-grid, short kernel to exercise launch-bound records.

## 8. Instrumentation State Machine

| Mode | Activity | PM Sampling |
|---|---|---|
| `none` | off | off |
| `activity` | on | off |
| `pm` | off | on |
| `both` | on | on |

Constraints:

- One Activity recorder per process (CUPTI callbacks are process-global).
- Activity starts after the unlabelled warm-up. A short labelled post-enable
  warm-up and the calibration probes absorb CUPTI activation cost; a forced
  flush at the phase boundary writes them with the warm-up phase id. Only
  measurement-phase rows are used for measured kernel statistics.
- PM sampling is device-level; no per-kernel attribution is emitted.
- PC Sampling is reserved as a separate diagnostic path; the main runner does
  not enable it in P1-M0. The config-image buffer and the `GetData` buffer must
  be distinct objects (Phase 0 finding).

## 9. Data Path

The runner writes only raw data plus metadata. Analysis scripts derive
`aligned_trace.csv` and aggregate statistics. Raw CSVs are flushed and closed
before the atomic run summary is written. Run directories are named
`data/phase1/runs/<UTC timestamp>_<run_id>/`.

## 10. Error Handling

- Every CUDA/CUPTI call is checked with call name, code, and message.
- Missing counter privileges produce `status: BLOCKED` with the failing call
  and code; the PM CSV is header-only and no samples are fabricated. A `both`
  run still writes its Activity trace.
- PM start/stop/decode failures produce `status: FAILED` (exit 1) and no
  fabricated samples; already-collected Activity data is retained.
- CUPTI rejects a second `Start` on a used sampler object
  (`CUPTI_ERROR_UNKNOWN`). The runner never reuses a started sampler: it fully
  tears down and reinitializes between calibration, verification, and
  measurement (finding F1-0010).
- Auto-calibration runs sustained batches at the target duration and verifies
  under a fresh PM sampler. PM-enabled reference configs target 12 ms so the
  verified measurement stays inside the required 10-20 ms window.
- Non-zero dropped Activity records fail the run (`exit 2`).
- PM hardware buffer overflow fails the run (`exit 4`).
- A build or run failure is recorded in `reports/phase1/findings.md`; it is
  never reported as PASS.

## 11. Root Execution

Host `sudo` is not available non-interactively and no password is stored.
Counter runs use the Phase 0 authorized route:

```text
docker run --rm --privileged --gpus all \
  -v /:/host:ro -v "$PWD:/work" -w /work \
  --entrypoint /host/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 \
  nvcr.io/nvidia/k8s/dcgm-exporter:latest \
  --library-path <host libs> /work/build/.../benchmark_runner ...
```

The binary is built by `zyx`; Docker root only executes it. Output ownership is
returned with a targeted `chown` of the run directory. No host driver,
`RmProfilingAdminOnly`, clock, or power setting is changed.

## 12. Build Targets

```text
bubblescope_phase1_json          static library (header-only parser)
bubblescope_phase1_activity      static library (CUPTI Activity recorder)
bubblescope_phase1_pm            static library (CUPTI PM sampler)
bubblescope_phase1_workloads     static library (synthetic workloads)
benchmark_runner                 executable
multistream_validation           executable (M0.2)
```

All targets use `sm_121` and CUDA 13.0, and are added under
`src/phase1/CMakeLists.txt`.

## 13. Extension Points

- New workload: subclass, register in the factory, add config params; no
  change to runner or instrumentation.
- New metric set: add a versioned text file, re-run pass validation, record
  hash; keep `gb10_phase0_single_pass_v1` immutable.
- PC Sampling: add a separate diagnostic runner that shares phase and metadata
  writers but not the PM sampler object.
- Multi-phase workloads: `workload_phases.csv` already supports multiple
  `phase_id` values; a future config may declare a phase sequence.
