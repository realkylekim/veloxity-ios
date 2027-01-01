#!/usr/bin/env python3
"""Describe the model weights the app downloads on first use.

Writes Resources/Models/ModelManifest.json (shipped with the app) and
Scripts/Models/excluded.txt (weights the build must leave out of the bundle).
Objects are stored by content hash, in parts, so a changed model gets new
addresses and an old app keeps working. Upload with Scripts/Models/upload.py.
"""
import hashlib, json, pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
BASE = "https://static.veloxity.si/models/"
PART = 64 << 20
# Installed path prefix -> source folder. ModelFiles.source mirrors this list.
SOURCES = {
    "CompanionAssets/": "Features/Companion/App/CompanionAssets",
    "Models/": "Vendor/Zonos/Models",
    "Kokoro/": "Vendor/Kokoro",
    "Mandarin/": "Vendor/Mandarin",
    "PrimeTTS/": "Vendor/PrimeTTS",
    "": "Vendor/CoreML",
}
CHARACTER = ["Rig.json", "Vertex.bin", "Index.bin", "Delta.bin", "FaceTargets.bin", "Maps/*"]
PACKS = {
    "companion": ["CompanionAssets/SOMA/*.onnx", "CompanionAssets/EMAGE/*.onnx", "CompanionAssets/Claire/*.onnx",
                  "CompanionAssets/OpenANI/metadata.json",
                  "CompanionAssets/OpenANI/*.mlmodelc/**/*"],
    "listening": ["CompanionAssets/CompanionWhisper.bin", "WhisperAffect.mlmodelc/**/*"],
    "voice": ["Models/*.gguf", "Models/*.npy"],
    "speech": ["Kokoro/*.onnx", "Kokoro/*.bin", "Mandarin/*.onnx", "PrimeTTS/*.onnx"],
    "depth": ["DepthAnythingV2SmallF16P6.mlmodelc/**/*"],
    **{name: [f"CompanionAssets/Characters/{name}/{item}" for item in CHARACTER]
       for name in ("lumine", "ribbon")},
}
# Small enough to keep in the bundle too: the roster reads rigs before any download.
BUNDLED = {"CompanionAssets/OpenANI/metadata.json"} | {f"CompanionAssets/Characters/{name}/Rig.json" for name in PACKS}


def files(pattern):
    prefix = next(p for p in SOURCES if pattern.startswith(p))
    folder = ROOT / SOURCES[prefix]
    found = sorted(p for p in folder.glob(pattern[len(prefix):]) if p.is_file() and p.name != ".DS_Store")
    assert found, f"nothing matches {pattern}"
    return [(prefix + p.relative_to(folder).as_posix(), p) for p in found]


def parts(path):
    with path.open("rb") as file:
        while block := file.read(PART):
            yield {"sha256": hashlib.sha256(block).hexdigest(), "size": len(block)}


def objects():
    """(hash, size, source, offset) for every stored part."""
    seen = {}
    for patterns in PACKS.values():
        for pattern in patterns:
            for _, path in files(pattern):
                offset = 0
                for part in parts(path):
                    seen.setdefault(part["sha256"], (part["size"], path, offset))
                    offset += part["size"]
    return seen


def main():
    packs, excluded = {}, []
    for name, patterns in PACKS.items():
        packs[name] = []
        for pattern in patterns:
            for path, source in files(pattern):
                packs[name].append({"path": path, "size": source.stat().st_size, "parts": list(parts(source))})
                if path not in BUNDLED:
                    excluded.append(path)
    target = ROOT / "Resources/Models/ModelManifest.json"
    target.parent.mkdir(exist_ok=True)
    target.write_text(json.dumps({"base": BASE, "packs": packs}, indent=1) + "\n")
    (ROOT / "Scripts/Models/excluded.txt").write_text("\n".join(sorted(excluded)) + "\n")
    for name, items in packs.items():
        print(f"{name:10} {len(items):4} files {sum(i['size'] for i in items) / 1e6:8.1f} MB")


if __name__ == "__main__":
    main()
