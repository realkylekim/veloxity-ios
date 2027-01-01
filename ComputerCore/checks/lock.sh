#!/bin/bash
# ./lock.sh [seconds]
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd); ISH=$R/build/computer/src/ish; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
clang -O2 -std=gnu11 -DENGINE_ASBESTOS=1 -I"$ISH" -I"$R/build/computer/obj/ish-mac" -Wl,-undefined,dynamic_lookup "$(dirname "$0")/lock.c" "$ISH/util/sync.c" -o "$W/lock"
"$W/lock" "${1:-10}"
