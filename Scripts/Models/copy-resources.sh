#!/bin/bash
# Copies the model-folder files listed in bundled-*.xcfilelist into the app.
# Weights are left out and downloaded on first use: docs/companion/ModelDownloads.md.
# The build sandbox permits writing only to the listed files.
set -euo pipefail
out="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
here="$SRCROOT/Scripts/Models"
listed=$'\n'
copy() { # source folder, installed name
    local source file
    while IFS= read -r source; do
        [[ "$source" == "\$(SRCROOT)/$1/"* ]] || continue
        file="${source#"\$(SRCROOT)/$1/"}"
        mkdir -p "$(dirname "$out/$2/$file")"
        /bin/cp -fX "$SRCROOT/$1/$file" "$out/$2/$file"
        listed+="$2/$file"$'\n'
    done < "$here/bundled-inputs.xcfilelist"
    # A new file must be listed, or left out as a weight, before it can ship.
    while IFS= read -r source; do
        file="$2/${source#"$SRCROOT/$1/"}"
        [[ "$listed" == *$'\n'"$file"$'\n'* ]] && continue
        while IFS= read -r source; do
            [[ "$file" == "$source" || "$file" == "$source/"* ]] && continue 2
        done < "$here/excluded.txt"
        echo "error: $file is not listed for the app. Run python3 Scripts/Models/bundled.py" >&2
        exit 1
    done < <(find "$SRCROOT/$1" -type f ! -name .DS_Store)
}
copy Features/Companion/App/CompanionAssets CompanionAssets
copy Vendor/Zonos/Models Models
copy Vendor/Kokoro Kokoro
copy Vendor/Mandarin Mandarin
copy Vendor/PrimeTTS PrimeTTS
