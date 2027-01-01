#!/bin/bash
# From a local checkout of https://github.com/Zyphra/ZONOS3-Mini at
# 77a3bafdeb2eb2b99d1c15d2bf3339b6062bfc74, after building ../ggml.
# Usage: bash build.sh <checkout> ios|sim|mac [output-folder]
# Build GGUF inference, steering, SuperBPE, LACI and ZAC. Normalization is
# provided by Xythera, so the HTTP server and Rust textnorm are unnecessary.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "${1:?ZONOS3-Mini source directory}" && pwd)
target=${2:?ios, sim or mac}
case "$target" in
  ios) sdk=iphoneos; triple=arm64-apple-ios18.0 ;;
  sim) sdk=iphonesimulator; triple=arm64-apple-ios18.0-simulator ;;
  mac) sdk=macosx; triple=arm64-apple-macos14 ;;
  *) exit 2 ;;
esac
dst=${3:-"$here/$target"}
mkdir -p "$dst"
build=$(mktemp -d "${TMPDIR:-/tmp}/xyzonos.XXXXXX")
trap 'rm -rf "$build"' EXIT
export build here triple
export ggml="$here/../ggml/include"
export runtime="$root/servers/ggml"
export clang=$(xcrun --sdk "$sdk" -f clang++)
export sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
(cd "$root" && shasum -a 256 --check --quiet "$here/sources.sha256")
for registry in generation short_text; do
  name="zonos3_${registry}_json"
  {
    echo '#include <cstddef>'
    echo "static const unsigned char $name[] = {"
    xxd -i < "$root/model/src/zonos3/registries/$registry.json"
    echo '};'
    echo "static const size_t ${name}_len = sizeof($name);"
  } > "$build/zonos3-${registry//_/-}-json.h"
done
# Embed only the pinned alignment heads. A short-text request cannot use
# unverified on-disk assets or depend on the app bundle's resource layout.
{
  echo 'static const char *alignmentJSON(const std::string &language) {'
  while read -r hash file; do
    [[ "$file" == assets/laci_heads/zonos3_mini_heads*.json ]] || continue
    language=${file#assets/laci_heads/zonos3_mini_heads}
    language=${language%.json}
    language=${language#_}
    echo "if (language == \"${language:-en}\") return R\"HEAD("
    cat "$root/$file"
    echo ')HEAD";'
  done < "$here/sources.sha256"
  echo 'return nullptr; }'
} > "$build/xy-alignment.h"
sources=(zonos3 zonos3-text zonos3-generation zonos3-graph zonos3-prompt zonos3-tokenizer zonos3-sampler zonos3-steer
         zonos3-short-text zonos3-laci zonos3-span-follow zac)
files=()
for file in "${sources[@]}"; do
  # Keep upstream's CUDA and Metal CLI-wide environment overrides out of
  # the app process. Other GGML users own their own backend configuration.
  if [[ "$file" == zonos3 || "$file" == zac || "$file" == zonos3-graph ]]; then
    # Preflight native graph dispatch. An unsupported Metal op would abort
    # the host process inside upstream's direct graph compute path.
    sed -E -e '/setenv\("(NVIDIA_TF32_OVERRIDE|GGML_METAL_NCB)"/d' \
      -e 's/ggml_backend_graph_compute\(/xyz_checked_graph_compute(/g' \
      "$runtime/src/$file.cpp" > "$build/$file.cpp"
    files+=("$build/$file.cpp")
  else
    files+=("$runtime/src/$file.cpp")
  fi
done
files+=("$here/XyZonos.cpp")
printf '%s\0' "${files[@]}" | xargs -0 -P "${JOBS:-4}" -n1 /bin/bash -ec '
  file=$1
  "$clang" -std=c++17 -O3 -DNDEBUG -fvisibility=hidden -fvisibility-inlines-hidden \
    -target "$triple" -isysroot "$sysroot" -ffile-prefix-map="$runtime"=ZONOS3 \
    -ffile-prefix-map="$build"=ZONOS3/generated -ffile-prefix-map="$here"=Xythera -ffile-prefix-map="$ggml"=ZGGML \
    -include "$ggml/zggml-prefix.h" -include "$here/XyZonosGraph.h" -I"$ggml" -I"$runtime/src" -I"$runtime/vendor" -I"$build" \
    -c "$file" -o "$build/$(basename "$file" .cpp).o"
' _
ZERO_AR_DATE=1 xcrun libtool -static "$build"/*.o -o "$build/libZonos.a"
cp "$build/libZonos.a" "$dst/libZonos.a"
