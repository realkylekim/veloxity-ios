#!/bin/sh
# Run before building Veloxity. Pass an existing local ONNX file to install offline.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
dest="$root/Vendor/PrimeTTS"
model=primetts_v21_3voice.onnx
revision=33a014a13160cea3508805fa5b60f9b416ccd070
digest=0cf64ad010a9b92201222533900ece31562a0181e7a8e435e5de83b3d72b4bdf
verify() {
    [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$digest" ]
}
if [ -f "$dest/$model" ] && verify "$dest/$model" && [ "$#" -eq 0 ]; then
    echo "Verified installed PrimeTTS v2.1."
    exit 0
fi
tmp=$(mktemp "$dest/.download.XXXXXXXX")
trap 'rm -f "$tmp"' EXIT HUP INT TERM
if [ "$#" -eq 1 ]; then
    cp "$1" "$tmp"
elif [ "$#" -eq 0 ]; then
    curl --proto '=https' --proto-redir '=https' --fail --location --max-filesize 120000000 \
        --output "$tmp" "https://huggingface.co/Luigi/PrimeTTS/resolve/$revision/v21_mbistft_16k/$model"
else
    echo "Usage: $0 [local-model.onnx]" >&2
    exit 2
fi
verify "$tmp" || { echo "Rejected PrimeTTS v2.1, SHA-256 mismatch." >&2; exit 1; }
chmod 644 "$tmp"
mv -f "$tmp" "$dest/$model"
echo "Verified PrimeTTS v2.1 for the next Veloxity build."
