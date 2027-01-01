#!/bin/bash
# Builds Vendor/Computer from the sources in build/computer/src. Needs Xcode, Rust, CMake, meson and ninja.
# Sources: iSH 35bf43d with patches/ish.patch, FreeRDP 3.35.0, OpenSSL 3.5.10; the crates of ssh/Cargo.lock come from crates.io.
#   ./build.sh            all three parts for the iPhone and the simulator (OpenSSL and FreeRDP must have been built already)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(dirname "$HERE"); W=$ROOT/build/computer; OUT=$ROOT/Vendor/Computer
export CARGO_TARGET_DIR=$W/obj/ssh IPHONEOS_DEPLOYMENT_TARGET=18.0
export PATH=$HOME/.cargo/bin:$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/bin/gcc-ld:$W/venv/bin:$PATH

one() {
    local k=$1 sdk=$2 target=$3 rust=$4 platform=$5 SDK
    SDK=$(xcrun --sdk "$sdk" --show-sdk-path)
    local T=$W/obj/link-$k R=$W/obj/rdp-$k CC="clang -c -target $target -isysroot $SDK -O2 -g0 -std=gnu11 -Wall -Wno-switch -I$HERE/include"
    mkdir -p "$T" "$OUT/$k"
    # Every part becomes one object that shows nothing but its own VX functions: Tor brings another OpenSSL.
    join() { # name, inputs
        local name=$1; shift
        nm -gU "$T/$name.o" "$T/$name-2.o" 2>/dev/null | awk '/ T _VX/{print $3}' | sort -u > "$T/$name.txt" || true
        if [ "$name" = ssh ]; then grep -oE '\bVXShell[A-Z][A-Za-z]*\(' "$HERE/include/VXShell.h" | tr -d '(' | sort -u | sed 's/^/_/' > "$T/ssh.txt"; fi
        local roots=(); while read -r s; do roots+=(-u "$s"); done < "$T/$name.txt"
        ld -r -arch arm64 -platform_version "$platform" 18.0 18.0 -syslibroot "$SDK" "${roots[@]}" -exported_symbols_list "$T/$name.txt" -o "$T/computer-$name.o" "$@" 2> "$T/$name.log" || { cat "$T/$name.log"; exit 1; }
    }
    ninja -C "$W/obj/ish-$k" libish.a libish_emu.a libfakefs.a > "$T/ish.log"
    $CC -DENGINE_ASBESTOS=1 -I"$W/src/ish" -I"$W/obj/ish-$k" "$HERE/linux/VXLinux.c" -o "$T/linux.o"
    $CC -DENGINE_ASBESTOS=1 -I"$W/src/ish" -I"$W/obj/ish-$k" "$HERE/linux/VXImport.c" -o "$T/linux-2.o"
    join linux "$T/linux.o" "$T/linux-2.o" "$W/obj/ish-$k"/lib{ish,ish_emu,fakefs}.a
    $CC -I"$W/src/freerdp/include" -I"$W/src/freerdp/winpr/include" -I"$R/include" -I"$R/winpr/include" "$HERE/desk/VXDesk.c" -o "$T/desk.o"
    $CC -I"$W/out/$k/include" "$HERE/desk/VXView.c" -o "$T/desk-2.o"
    join desk "$T/desk.o" "$T/desk-2.o" "$R/client/common/libfreerdp-client3.a" "$R/libfreerdp/libfreerdp3.a" "$R/channels/rdpsnd/common/librdpsnd-common.a" "$R/channels/remdesk/common/libremdesk-common.a" "$R/winpr/libwinpr/libwinpr3.a" "$W/out/$k/lib/libssl.a" "$W/out/$k/lib/libcrypto.a"
    (cd "$HERE/ssh" && SDKROOT=$SDK cargo build --release --locked --lib --target "$rust" 2> "$T/cargo.log") || { tail -30 "$T/cargo.log"; exit 1; }
    join ssh "$CARGO_TARGET_DIR/$rust/release/libvxssh.a"
    rm -f "$OUT/$k/libcomputer.a"
    libtool -static -o "$OUT/$k/libcomputer.a" "$T"/computer-{linux,desk,ssh}.o 2>/dev/null
    ls -la "$OUT/$k/libcomputer.a"
}
one ios iphoneos arm64-apple-ios18.0 aarch64-apple-ios ios & A=$!
one sim iphonesimulator arm64-apple-ios18.0-simulator aarch64-apple-ios-sim ios-simulator & B=$!
wait $A && wait $B
cp "$HERE"/include/*.h "$OUT/"
