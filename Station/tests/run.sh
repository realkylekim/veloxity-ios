#!/bin/zsh
# Tests the station's own code on this machine. PSA=<built tf-psa-crypto> IDF=<esp-idf> zsh run.sh
set -e
here=${0:a:h}; IDF=${IDF:-$HOME/esp/esp-idf-v6.1.1}; psa=$IDF/components/mbedtls/mbedtls/tf-psa-crypto; out=$(mktemp -d)
clang -std=gnu11 -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all -Wall -Wno-misleading-indentation -Wno-sign-compare $here/core_test.c $here/../core/*.c -I $psa/include -I $psa/drivers/builtin/include $PSA/core/libtfpsacrypto.a -o $out/core_test
$out/core_test $out
rm -rf $out
