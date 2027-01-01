#!/bin/zsh
# Create the shareable offline kit. Usage: zsh kit.sh [folder with .smfw files]
set -euo pipefail
here=${0:a:h}
to=$here/../Resources/StationKit
made=${1:-$here/build}
export PYTHONDONTWRITEBYTECODE=1
python3 "$here/tool/station.py" check-kit "$made"

# Assemble alongside the destination. Even a missing file or full disk must
# leave the previous kit intact. Never copy local credentials or IDF build trees.
work=$(mktemp -d "${to:h}/.StationKit.XXXXXXXX")
cleanup() {
    if [[ -d $work/previous && ! -e $to ]]; then
        mv "$work/previous" "$to" || return 1
    fi
    if [[ -d $work ]]; then find "$work" -depth -delete; fi
}
trap cleanup EXIT
kit=$work/new
mkdir -p "$kit"/{build,core,firmware/main,tests,tool}
for chip in esp32 esp32c3 esp32c6 esp32s3 esp32s31; do
    images=("$made"/starmesh-station-${chip}-*.smfw(N))
    [[ ${#images} == 1 ]] || { echo "Expected one firmware image for $chip in $made" >&2; exit 1; }
    cp "${images[1]}" "$kit/build/"
done
cp "$here"/{build.sh,README.md} "$kit/"
cp "$here"/core/*.{c,h} "$kit/core/"
cp "$here"/firmware/{CMakeLists.txt,partitions_*.csv,sdkconfig.defaults*} "$kit/firmware/"
cp "$here"/firmware/main/{CMakeLists.txt,Kconfig.projbuild,board.h,*.c} "$kit/firmware/main/"
cp "$here"/tests/{core_test.c,run.sh} "$kit/tests/"
cp "$here/tool/station.py" "$kit/tool/"
if [[ -f $here/keys/release.pub ]]; then
    mkdir "$kit/keys"
    cp "$here/keys/release.pub" "$kit/keys/"
fi
python3 "$kit/tool/station.py" check-kit "$kit/build" >/dev/null
if [[ -e $to ]]; then mv "$to" "$work/previous"; fi
mv "$kit" "$to"
du -sh "$to"
