#!/bin/zsh
# Builds the bench that the app is tested against. PSA=<built tf-psa-crypto> zsh host.sh <where the program goes>
set -e
here=${0:a:h}; IDF=${IDF:-$HOME/esp/esp-idf-v6.1.1}; psa=$IDF/components/mbedtls/mbedtls/tf-psa-crypto
clang -std=gnu11 -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all -Wall -Wno-misleading-indentation -Wno-sign-compare $here/host.c $here/../core/*.c -I $psa/include -I $psa/drivers/builtin/include $PSA/core/libtfpsacrypto.a -o $1
