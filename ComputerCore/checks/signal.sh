#!/bin/bash
# Registers and flags across signals. Run on a private disk clone with its matching .hub. No SDK or guest headers needed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
disk=${1:?usage: signal.sh /absolute/path/to/private/disk [host]}
host=${2:-$root/build/dotos/host}
lld=$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/bin/rust-lld
work=$(mktemp -d)
trap 'rm -f "$work/test.o" "$work/test"; rmdir "$work"' EXIT
clang -target i686-linux-gnu -O1 -mno-sse -mno-mmx -ffreestanding -fno-pic \
    -fno-stack-protector -mstackrealign -Wall -Werror -c "$here/signal.c" -o "$work/test.o"
"$lld" -flavor gnu -static -m elf_i386 "$work/test.o" -o "$work/test"
"$host" run "$disk" 'set -e; f=$(mktemp); trap '\''rm -f "$f"'\'' EXIT; cat > "$f"; chmod 700 "$f"; "$f"' < "$work/test"
