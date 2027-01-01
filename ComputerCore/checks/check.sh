# check.sh <vector|integer>: the emulator against Rosetta. Prints the instructions that differ.
set -e; cd "$(dirname "$0")"; H=$PWD; R=$(cd ../..; pwd); W=$(mktemp -d); S=~/.rustup/toolchains/stable-aarch64-apple-darwin/lib/rustlib; L=$S/i686-unknown-linux-musl/lib/self-contained
(cd $W; python3 $H/$1.py $W/t.c >/dev/null); clang -arch x86_64 -O1 -w $W/t.c -o $W/mac; $W/mac > $W/x.txt
(echo 'int printf(const char*,...);int puts(const char*);int fflush(void*);void*memcpy(void*,const void*,unsigned);void*memset(void*,int,unsigned);'; grep -v '^#include' $W/t.c) > $W/l.c
clang -target i686-linux-musl -msse2 -O1 -w -ffreestanding -fno-stack-protector -fno-pic -c $W/l.c -o $W/l.o
$S/aarch64-apple-darwin/bin/rust-lld -flavor gnu -static -m elf_i386 $L/crt1.o $L/crti.o $W/l.o $L/libc.a $L/libunwind.a $S/i686-unknown-linux-musl/lib/libcompiler_builtins*.rlib $L/crtn.o -o $W/linux
perl -e 'alarm shift; exec @ARGV' ${2:-30} $R/build/dotos/host run $R/build/dotos/core 'cat > /tmp/t; chmod 755 /tmp/t; /tmp/t; rm /tmp/t' < $W/linux > $W/l.txt 2>$W/err || true
python3 $H/compare.py $W/x.txt $W/l.txt; rm -r $W
