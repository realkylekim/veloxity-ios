#!/bin/bash
# Build against this checkout and keep the original guest disk and its hub untouched.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."
work=$(mktemp -d /private/tmp/doors.XXXXXX)
trap 'rm -rf "$work"' EXIT
obj=build/computer/obj/ish-mac
export PATH=$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/bin/gcc-ld:$PWD/build/computer/venv/bin:$PATH
ninja -C "$obj" libish.a libish_emu.a libfakefs.a
build() {
    clang -Ibuild/computer/src/ish -IComputerCore/include -I"$obj" -DENGINE_ASBESTOS=1 -O2 -Wall -Wno-switch -std=gnu11 \
        "$1" ComputerCore/linux/{VXLinux,VXImport}.c "$obj"/lib{ish,ish_emu,fakefs}.a -lsqlite3 -lz -lresolv -o "$2"
}
build "$here/doors.c" "$work/host"
disk=build/dotos/desktop
if [[ -f $disk/meta.db ]]; then
    cp -c -R "$disk" "$work/desktop"
    if [[ -d $disk.hub ]]; then cp -c -R "$disk.hub" "$work/desktop.hub"; fi
else
    echo "The desktop disk is incomplete. Importing the local desktop archive into the temporary folder."
    build ComputerCore/dotos/host.c "$work/import"
    "$work/import" import build/dotos/dotos-desktop-*-x86.tar.gz "$work/desktop"
fi
python3 -u "$here/doors.py" "$work/host" "$work/desktop" "${1:-$(/sbin/ifconfig en0 | awk '/inet / {print $2; exit}')}"
