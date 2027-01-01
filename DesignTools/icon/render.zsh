#!/bin/zsh
# Export directly from the app's layered Icon Composer source. No simulator required.
set -euo pipefail
cd "${0:A:h}/../.."
output=${1:-docs/verification/glass/icons}
mkdir -p "$output"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tool="/Applications/Icon Composer.app/Contents/Executables/ictool"
styles=(Default Dark ClearLight ClearDark TintedLight TintedDark)
for style in $styles; do
  tintFlags=()
  [[ $style == Tinted* ]] && tintFlags=(--tint-color 0.25 --tint-strength 0.75)
  for size in 224 60 32; do
    "$tool" Resources/Assets/TideMark.icon --export-image --output-file "$tmp/$style-$size.png" \
        --platform iOS --rendition "$style" --width "$size" --height "$size" --scale 1 "${tintFlags[@]}" >/dev/null
  done
done
swift DesignTools/icon/board.swift "$tmp" "$output/appearances.png" $styles
