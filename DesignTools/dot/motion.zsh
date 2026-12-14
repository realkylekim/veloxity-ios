#!/bin/zsh
set -eu
stage=$(mktemp -d)
xcrun clang++ -std=c++17 -O3 -ffast-math DesignTools/dot/sculpt.cpp $(pkg-config --cflags --libs libpng) -o "$stage/sculpt"
i=0
for pose in '0.07 0.025 1' '0.15 0.06 1' '0.21 0.08 1' '0.25 0.10 1' '0.28 0.10 1' '-0.07 -0.03 1' '-0.16 -0.05 1' '-0.21 -0.07 1' '-0.23 -0.08 1' '0 0.01 0.68' '0 0.03 0.28' '0 0.04 0.12'; do
  (( ++i ))
  dest="Chat/Assets.xcassets/Glance$i.imageset"
  mkdir -p "$dest"
  (cd "$stage" && ./sculpt 512 2 ${=pose})
  mv "$stage/Dot0.png" "$dest/Glance$i.png"
  sed "s/Dot0/Glance$i/g" Chat/Assets.xcassets/Dot0.imageset/Contents.json >"$dest/Contents.json"
done
