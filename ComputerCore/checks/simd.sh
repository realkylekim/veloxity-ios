#!/bin/bash
# Run on a private disk clone with its matching .hub. No SDK or guest headers needed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
disk=${1:?usage: simd.sh /absolute/path/to/private/disk [host]}
host=${2:-$root/build/dotos/host}
lld=$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/bin/rust-lld
work=$(mktemp -d)
trap 'rm -f "$work/test.o" "$work/test"; rmdir "$work"' EXIT
# Keep the oracle scalar (including struct copies). Only explicit asm may use SIMD.
clang -target i686-linux-gnu -O2 -mno-sse -mno-mmx -ffreestanding -fno-pic \
    -fno-stack-protector -mstackrealign -Wall -Werror -c "$here/simd.c" -o "$work/test.o"
"$lld" -flavor gnu -static -m elf_i386 "$work/test.o" -o "$work/test"
"$host" run "$disk" 'set -e; f=$(mktemp); trap '\''rm -f "$f"'\'' EXIT; cat > "$f"; chmod 700 "$f"; "$f"' < "$work/test"
