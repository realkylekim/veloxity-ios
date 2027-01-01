#!/usr/bin/env python3
"""Lists every model-folder file that goes into the app, for the sandboxed
"Copy model resources" build phase. Xcode lets that phase write only to files
that are listed one by one. Run after adding, renaming or removing a file."""
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FOLDERS = [
    ("Features/Companion/App/CompanionAssets", "CompanionAssets"),
    ("Vendor/Zonos/Models", "Models"),
    ("Vendor/Kokoro", "Kokoro"),
    ("Vendor/Mandarin", "Mandarin"),
    ("Vendor/PrimeTTS", "PrimeTTS"),
]
WEIGHTS = (".onnx", ".gguf", ".ktx", ".npy")


def main():
    excluded = [line for line in (ROOT / "Scripts/Models/excluded.txt").read_text().splitlines() if line]
    whole, inside = set(excluded), tuple(path + "/" for path in excluded)
    inputs, outputs, loose = [], [], []
    for source, name in FOLDERS:
        for folder, _, files in os.walk(ROOT / source):
            for file in files:
                path = (Path(folder) / file).relative_to(ROOT / source).as_posix()
                installed = f"{name}/{path}"
                if file == ".DS_Store" or installed in whole or installed.startswith(inside):
                    continue
                if path.endswith(WEIGHTS) or ".mlmodelc/" in path or (Path(folder) / file).stat().st_size > 20 << 20:
                    loose.append(installed)
                inputs.append(f"$(SRCROOT)/{source}/{path}")
                outputs.append(f"$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/{installed}")
    if loose:
        raise SystemExit("Weights missing from excluded.txt. Run package.py and upload.py:\n" + "\n".join(loose))
    for kind, lines in (("inputs", inputs), ("outputs", outputs)):
        (ROOT / f"Scripts/Models/bundled-{kind}.xcfilelist").write_text("\n".join(sorted(lines)) + "\n")
    print(f"{len(inputs)} files")


if __name__ == "__main__":
    main()
