# Release symbols

Run `Scripts/archive-release.sh` from the iOS project for a signed Release archive in Organizer. An optional argument selects a new archive path. Use `Scripts/verify-symbols.sh "/path/to/Veloxity.xcarchive"` before distributing an archive created with Product → Archive. The wrapper checks every embedded framework, app, Watch app and extension for matching UUID and architecture sets and DWARF sections.

Veloxity embeds a precompiled llama.cpp dynamic framework via the Xcode project. The arm64 device executable uses Metal and Accelerate. The arm64 simulator framework is separate and does not ship. The device binary in the original reduced package matched the upstream build, but the device dSYMs directory and DebugSymbolsPath had been omitted. Release dwarf-with-dsym only generates symbols for locally linked targets.

## Current iOS artifact

- UUID C232D720-C97A-3B33-88C0-9FC7A65AA4CB
- Vendor binary SHA-256 2355a26c9085fb898ba0259a02faf6da71f3ac6188ed8edddbbf1df26fdd2871
- DWARF SHA-256 36d31e5b38f52a4226f6d53ce44eaed6a1a22a57a8e3d9e7e218a66a040a6b84

## Updating llama.cpp

Keep the matching original device dSYM with its binary. Package from absolute paths into a fresh staging directory using the canonical bundle name llama.framework.dSYM. Preserve the simulator slice and its headers.

```sh
xcodebuild -create-xcframework \
  -framework "$SIMULATOR/llama.framework" \
  -framework "$DEVICE/llama.framework" \
  -debug-symbols "$DEVICE/llama.framework.dSYM" \
  -output "$STAGE/llama.xcframework"
Scripts/verify-symbols.sh --vendor "$STAGE/llama.xcframework"
xcrun dwarfdump --verify "$STAGE/llama.xcframework/ios-arm64/dSYMs/llama.framework.dSYM"
```

Replace Vendor/llama.xcframework as a unit after validation. Keep the sandboxed archive phase's input paths in sync with any change to slice layout. Xcode processes DebugSymbolsPath and places symbols in the archive outside the signed app. A different build requires its own matching symbols.
