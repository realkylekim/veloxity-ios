"""Fetch exact upstream sources and checkpoints without executing remote installers."""
import argparse
import hashlib
from pathlib import Path
import tempfile
import urllib.request

REVISION = "ebaf1e3a3b4b00e7f8663549106d9bb928a11d88"
WEIGHTS = "8e2d10e43d4991cb364c48a1cedb2f8d77518f3b"
SOURCES = {
    "LICENSE": "3051010fd4655051939c3327cf4a7fbcca280452e19fee707a09eb1ab5ce6a81",
    "NOTICE": "89ebd518e46f1bf6cf8b20e2e4971061b74f375ad2d6486241c1cf78ef8aad02",
    "openani/model.py": "a417745d083cafce60eeec8cc952905440ebf53bf5e9a9c4224a0d08a96a1cfe",
    "openani/__init__.py": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    "openani/checkpoint.py": "694c1843702d6fe068c4292c6e0cd51ae84f02a28c1708921325be886f41726e",
    "openani/features.py": "fdacf5376587b2c8610d43464b88a4c86dd21809bfa261a26e6892558249bcd3",
    "openani/garment.py": "7f2e55fc95102fa3853973c0ceee12d7d1a68318ea152ad2330dea8ecc50c6f2",
    "openani/data.py": "6024fce3421e4f66463d7f85e02d348d1b71d8bc085c8b64116302a6d12b8f7f",
    "openani/generate.py": "cc6ffdd10324a79bf24d38e21b033a81b7cc49dbe74e601dcfc69a529f90ec56",
    "openani/live.py": "7e35cc4dbe71848ebba07349f15768a56b8622b176965db2f3d6166888c05f51",
    "rig.py": "8925dbd339e5c69e394011a310a1368c6aaddb54834c1950ee684f7100aa9e09",
    "openani_producer.py": "9808869ed86273a923f70d5ebf18d61018a9645e7313057e579bc17899e3655f",
    "benchmark.py": "890698b51e043ae73f7ee3caa08ab5f3c0f066da88e68649efc3313c2fe3e103",
    "openani/gestures.py": "bfaafab4136ced4945f05b56d727dd471705a4caf63b788d4dacbfd618db8685"
}
CHECKPOINTS = {
    "openani-1-body.safetensors": "9a330733a98e15427b430688c38ff455b664f8596bc8fffde66400d9f8a0cb9d",
    "openani-1-face.safetensors": "39acb93f580b53bbc3a4aee5ab0da9f5581f546c28b16de183697d751866b43c",
}
CACHE = Path.home() / "Library/Caches/Xythera/OpenANI-1" / WEIGHTS


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1 << 20), b""):
            sha.update(chunk)
    return sha.hexdigest()


def fetch(path, url, expected, offline):
    def verify(local):
        if digest(local) != expected:
            raise ValueError(f"SHA-256 mismatch: {path.name}")
    if path.is_file():
        verify(path)
        return
    if offline:
        raise FileNotFoundError(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    print("Fetching", url, flush=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as stage:
        local = Path(stage) / path.name
        with urllib.request.urlopen(url, timeout=120) as src, local.open("wb") as dst:
            for chunk in iter(lambda: src.read(1 << 20), b""):
                dst.write(chunk)
        verify(local)
        local.replace(path)


def prepare(cache, offline=False, sources_only=False):
    for name, sha in SOURCES.items():
        url = f"https://raw.githubusercontent.com/howdeploy/OpenANImates/{REVISION}/models/openani-1/{name}"
        fetch(cache / name, url, sha, offline)
    if not sources_only:
        for name, sha in CHECKPOINTS.items():
            url = f"https://huggingface.co/howdeploy/OpenANI-1/resolve/{WEIGHTS}/{name}"
            fetch(cache / name, url, sha, offline)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--sources-only", action="store_true")
    args = parser.parse_args()
    prepare(args.cache, args.offline, args.sources_only)
    print("Verified", args.cache)
