#!/bin/bash
set -euo pipefail
export LC_ALL=C
fail() { echo "error: $*" >&2; exit 1; }
uuids() {
    xcrun dwarfdump --uuid "$1" | awk '/^UUID: / {print $2, $3}' | sort -u
}
check() {
    local binary="$1" dwarf="$2" expected actual
    [[ -f "$binary" ]] || fail "Missing binary $binary"
    expected=$(uuids "$binary")
    [[ -n "$expected" ]] || fail "No Mach-O UUID in $binary"
    [[ -f "$dwarf" ]] || fail "Missing dSYM for $binary ($expected): $dwarf"
    actual=$(uuids "$dwarf")
    [[ "$expected" == "$actual" ]] || fail "UUID mismatch for $binary: expected $expected, found $actual in $dwarf"
    xcrun otool -l "$dwarf" | awk '$2=="__debug_info" {info=1} $2=="__debug_line" {line=1} END {exit !(info && line)}' || fail "Missing DWARF sections: $dwarf"
    echo "Verified $(basename "$binary"): $expected"
}
if [[ ${1:-} == --vendor ]]; then
    index=0
    while id=$(plutil -extract "AvailableLibraries.$index.LibraryIdentifier" raw "$2/Info.plist" 2>/dev/null); do
        if [[ $id == ios-arm64 ]]; then break; fi
        index=$((index+1))
    done
    [[ $(plutil -extract "AvailableLibraries.$index.DebugSymbolsPath" raw "$2/Info.plist") == dSYMs ]] || fail "Missing iOS DebugSymbolsPath in $2"
    slice="$2/ios-arm64"
    check "$slice/llama.framework/llama" "$slice/dSYMs/llama.framework.dSYM/Contents/Resources/DWARF/llama"
    exit 0
fi
archive="${1:?Provide an xcarchive path}"
root="$archive/Products/Applications"
[[ -d "$root" && -d "$archive/dSYMs" ]] || fail "Invalid archive: $archive"
found=0
while IFS= read -r -d '' bundle; do
    exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Info.plist")
    check "$bundle/$exe" "$archive/dSYMs/${bundle##*/}.dSYM/Contents/Resources/DWARF/$exe"
    if [[ $exe == llama ]]; then found=1; fi
done < <(find "$root" -type d \( -name '*.framework' -o -name '*.app' -o -name '*.appex' \) -print0)
[[ $found == 1 ]] || fail "Expected embedded llama.framework"
