# GGML for ZONOS3 Mini

This arm64 static library is built from [ggml v0.27.0](https://github.com/ggml-org/ggml/tree/a05c9922613c6a2230dbb1d0de679519ecafb4f0) at the gitlink pinned by [Zyphra/ZONOS3-Mini](https://github.com/Zyphra/ZONOS3-Mini/tree/77a3bafdeb2eb2b99d1c15d2bf3339b6062bfc74/servers/ggml). The build applies the release's ordered patches, including the implicit convolution operator and Metal precision fixes. Both upstream MIT licenses are included.

## Linking

Use `-I<ggml>/include -include <ggml>/include/zggml-prefix.h` only when compiling the ZONOS bridge and runtime sources. Use `ios/libZGGML.a` for devices or `sim/libZGGML.a` for the simulator. Link libc++, Foundation, Accelerate, Metal and MetalKit. Both iOS builds target iOS 18 or later.

The prefix header renames public C symbols. The build also renames embedded MSL payloads, gives the Objective-C helper its own runtime name and localizes C++ implementation symbols in a relocatable object. This lets the app continue using the separate GGML ABI provided by llama. Keep the prefix header out of the app bridging header and the main target's global compiler flags.

The device and macOS builds include CPU and Metal. Metal kernels are embedded as source and compiled by the system at runtime. The simulator includes only CPU and Accelerate so backend enumeration cannot compile Metal kernels during startup.

## Rebuild

Run `./build.sh` on an Apple Silicon Mac with Xcode and CMake. The script verifies the GGML archive and the ordered patch digest. It checks the final exported names and rejects unresolved GGML imports. To add a host library for smoke tests, set `ZGGML_MAC_OUTPUT` to an absolute directory. The host target requires macOS 14 or later.

For a local rebuild with previously fetched sources, use absolute paths.

```sh
ZONOS_SOURCE=/path/to/ZONOS3-Mini \
GGML_ARCHIVE=/path/to/ggml.tar.gz \
ZGGML_OUTPUT=/tmp/zonos-apple \
ZGGML_MAC_OUTPUT=/tmp/zonos-host \
./build.sh
```

The script uses a fresh temporary source tree. It does not patch an existing checkout or require Python, Rust or a running service.
