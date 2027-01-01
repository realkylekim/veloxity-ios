#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out="${1:?Specify a new or empty output directory}"
app="$out/VXProbe.app"
mkdir -p "$out"
mkdir "$app"
mkdir "$app/Frameworks"
framework=Vendor/llama.xcframework/ios-arm64
cp -R "$framework/llama.framework" "$app/Frameworks/"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>xythera.veloxity.runtimeprobe26</string>
<key>CFBundleExecutable</key><string>VXProbe</string>
<key>CFBundleName</key><string>VXProbe</string>
<key>CFBundleDisplayName</key><string>VX Probe</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>MinimumOSVersion</key><string>18.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>LSRequiresIPhoneOS</key><true/>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
  <key>UIApplicationSupportsMultipleScenes</key><false/>
  <key>UISceneConfigurations</key><dict>
    <key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Probe</string>
      <key>UISceneDelegateClassName</key><string>VXProbe.ProbeScene</string>
    </dict></array>
  </dict>
</dict>
</dict></plist>
PLIST
plutil -lint "$app/Info.plist"
xcrun xcstringstool compile Scripts/inference/device/Probe.xcstrings --output-directory "$app"
xcrun --sdk iphoneos swiftc -swift-version 5 -O -whole-module-optimization -g \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target arm64-apple-ios18.0 \
  -parse-as-library -module-name VXProbe -F "$framework" -framework llama \
  -Xlinker -rpath -Xlinker '@executable_path/Frameworks' \
  Core/Memory/MemoryGovernor.swift Intelligence/Runtime/CoreMLDecoder.swift \
  Intelligence/Runtime/InferenceSession.swift Scripts/inference/device/ProbePlan.swift \
  Scripts/inference/device/CoreMLProbe.swift Scripts/inference/device/Probe.swift -o "$app/VXProbe"
if [[ -d "$app/VXProbe.dSYM" ]]; then mv "$app/VXProbe.dSYM" "$out/VXProbe.dSYM"; fi
echo "$app"
