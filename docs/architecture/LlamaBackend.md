# Veloxity llama.cpp binary contract

## Evidence for the shipping slices

The reference source is [ggml-org/llama.cpp at 88405c1af](https://github.com/ggml-org/llama.cpp/tree/88405c1afe4557e6e90e078650d94d61a3a568aa). SHA-256 checks for the immutable codeload archive, both binaries, public headers, module map and C export sets live in [pin.json](../../Scripts/inference/llama/pin.json). Both arm64 slices contain the same 11 public headers as that snapshot and the same 361 exported `llama_` and `mtmd_` C symbols. Extended batching, `llama_process`, sampler registration, sequence memory and checkpoint functions, load/lazy modes, `n_outputs_max`, and the MoE cache fields are present at this pin. None requires a proprietary header shim.

| Slice | Evidence | Limits |
| --- | --- | --- |
| iOS arm64 | Image contains 88405c1af, embedded Metal sources, CPU, Metal and BLAS exports. Matching dSYM reports Apple Clang 21, optimized compilation with iPhoneOS26.4 SDK and Xcode 26.4.1. | Mach-O lists minimum OS and SDK 16.4. The pinned [build script](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/build-xcframework.sh) rewrites both with vtool. Exact original CMake flags are unavailable. |
| Simulator arm64 | Minimum 18.0, SDK 27.2, CPU and BLAS exports. | No matching dSYM or known revision marker. It links the Metal framework but lacks the ggml Metal backend and embedded kernels. Its exact source revision and build flags remain unverified. |

The audit compares header layouts with 114 size and field offset assertions derived from the device dSYM. It compiles and links C probes using the active Xcode SDK against both images, including direct function references scanned from Swift runtime and tests. The simulator also uses these layout assertions. Its internal layout cannot be independently recovered from a missing dSYM. Link success cannot establish runtime graph placement or numerical parity.

The [2026-12-26 upstream snapshot](https://github.com/ggml-org/llama.cpp/compare/88405c1afe4557e6e90e078650d94d61a3a568aa...c0d851d55b9342d1901bf65512dc97f1d2494f7c) adds a pointer inside `llama_context_params` for experimental sparse KV file offload on Linux and macOS. This moves later fields. It also adds NextN embedding sizing, PTQ1_0, more BF16 norm and RoPE coverage, and a Wuffs link dependency. Upgrade both slices and headers together, update the ABI pin, invalidate serialized KV formats and requalify sampling, projection and context behavior. No newer binary was substituted.

## Kernel and synchronization findings

* [Metal graph matching](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/ggml/src/ggml-metal/ggml-metal-fusion.cpp) checks type, layout, buffer placement and overlapping memory before fusing. Available patterns include F32 norm with multiply and optional add, add chains, gated delta network cache writes, MoE routing and reduction, SSM convolution with SiLU, and selected few-row matrix multiplication plus residuals. These are conditional. They do not imply general pre-norm residual fusion or universal fused RoPE and KV writes.
* [Embedded kernels](https://github.com/ggml-org/llama.cpp/tree/88405c1afe4557e6e90e078650d94d61a3a568aa/ggml/src/ggml-metal/kernels) include tiled quantized matrix/vector multiplication and dequantization, Flash Attention vector and matrix variants, softmax, argmax reductions and sorting. [Device setup](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/ggml/src/ggml-metal/ggml-metal-device.m) already caches pipeline states and uses function constants. [Command encoding](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/ggml/src/ggml-metal/ggml-metal-context.m) groups work and supports concurrent encoding. Fusion counters can alter encoder concurrency. Measure throughput with counters disabled.
* [Context output extraction](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/src/llama-context.cpp#L2468-L2482) schedules a full FP32 logits transfer when the batch requires raw logits. [Backend sampling](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/src/llama-sampler.cpp#L734-L813) can execute a compatible prefix of the chain. Registration alone does not prove a GPU executed every stage. [Auxiliary outputs](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/src/llama-context.cpp#L2577-L2584) can still copy candidate, probability and logit rows. A CPU fallback must keep those outputs when it needs them. The host consumes each sampled token after synchronization.
* One raw output row represents `vocab_size × 4` logical bytes. Unified memory, caching and graph placement determine physical traffic. Hardware dispatch counts, DRAM bytes, register pressure, spilling, occupancy, GPU wait gaps and energy remain unverified until measured on the target device. In Instruments, correlate Metal System Trace with inference signposts, then inspect GPU counters per kernel and stage. Keep the prompt, context, output, seed, precision, model fingerprint and initial thermal state fixed. Record whether the run used a cold or retained session.

## Device-only diagnostics

Launch a Debug lab build on an iPhone with `GGML_METAL_FUSION_DEBUG=1` set **before** Metal backend initialization. The [probe](../../Intelligence/Runtime/MetalFusionProbe.swift) reads the pinned ggml [extension registry](https://github.com/ggml-org/llama.cpp/blob/88405c1afe4557e6e90e078650d94d61a3a568aa/ggml/src/ggml-metal/ggml-metal.cpp#L996-L1064). It requires a single MTL device, ggml 1.2.0, the known revision and both diagnostic entry points. It takes differences of cumulative counters without resetting the shared device. A missing measurement means unverified. An empty map means no observed increments between two valid snapshots. These are combined operator pattern counts across the ggml Metal device. Always isolate the lab run from other ggml workloads. Restart without the switch before measuring latency, throughput or energy. The upstream stats mode changes command-buffer concurrency.

For actual kernel inspection, launch a separate diagnostic run on a connected device using Xcode with `MTL_CAPTURE_ENABLED=1`. Select the inference queue or a device command-buffer boundary, since an unrelated rendered frame can belong to Companion. On hosts with `gpucapture`, inspect available device and boundary IDs before recording.

```bash
gpucapture --list-devices
gpucapture list
gpucapture boundaries --device "$device" --pid "$pid"
gpucapture start --device "$device" --pid "$pid" --boundary "$boundary" --count 1 --output "$out/decode.gputrace"
```

A GPU trace can include weight and prompt buffers. Use synthetic prompts and retain traces only on an approved local volume. The simulator framework lacks a ggml Metal backend. A connected handset is required for this capture.

## Offline validation and staging

Use Xcode command line tools, CMake and Python 3.12 or newer. The first command checks the existing framework offline. Supply the exact archive in `pin.json` to validate the source and configure a rebuild. Only the explicit curl command needs network access.

```bash
tools=Scripts/inference/llama
python3 "$tools/audit.py"
out=$(mktemp -d)
url=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["archive_url"])' "$tools/pin.json")
curl --fail --location "$url" -o "$out/llama.tar.gz"
python3 "$tools/audit.py" --archive "$out/llama.tar.gz"
python3 "$tools/stage.py" "$out/llama.tar.gz" "$out/config" --configure-only
python3 "$tools/stage.py" "$out/llama.tar.gz" "$out/release" --jobs 4
```

The staging script verifies bytes before extraction, requires a new path outside the project and applies [ios.patch](../../Scripts/inference/llama/ios.patch) in that copy. The patch targets arm64 iOS and simulator 18.0+, leaves the SDK load command intact, sets revision metadata and excludes the simulator Metal backend. Both configurations use Accelerate, BLAS and mtmd with native host tuning and OpenMP off. The device configuration embeds Metal sources. The tool writes `build.json`, checks generated revision headers and audits the built candidate. It never installs or signs the candidate for the application.

Both existing slices passed offline link checks and both staged CMake configurations passed with Xcode 27.2. The staged source tree was configured only. Validation of the shipping binary cannot be used to qualify a newly compiled candidate.
