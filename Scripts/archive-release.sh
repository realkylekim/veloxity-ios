#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
archive="${1:-$HOME/Library/Developer/Xcode/Archives/$(date +%F)/Veloxity-$(date +%H%M%S).xcarchive}"
[[ ! -e "$archive" ]] || { echo "Archive already exists: $archive" >&2; exit 1; }
Scripts/verify-symbols.sh --vendor Vendor/llama.xcframework
options=()
if [[ -n ${DERIVED_DATA_PATH:-} ]]; then options+=(-derivedDataPath "$DERIVED_DATA_PATH"); fi
xcodebuild ${options[@]+"${options[@]}"} -project Veloxity.xcodeproj -scheme Veloxity -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" archive
Scripts/verify-symbols.sh "$archive"
echo "Verified archive: $archive"
