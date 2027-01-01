#!/bin/bash
set -eu
cd "$(dirname "$0")/../../.."
sandbox="$(mktemp -d /private/tmp/vx-coreml-XXXXXXXX)"
trap 'rm -rf "$sandbox"' EXIT
swiftc -O Intelligence/Runtime/CoreMLDecoder.swift Scripts/inference/coreml/Smoke.swift -o "$sandbox/smoke"
HOME="$sandbox" CFFIXED_USER_HOME="$sandbox" "$sandbox/smoke" "$@"
