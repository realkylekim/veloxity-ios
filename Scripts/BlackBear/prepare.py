#!/usr/bin/env python3
"""Prepare BlackBear for an iOS build, never invoked by the app.

After the model owner accepts OpenFormosa's terms on the model page, use an
authenticated Hugging Face CLI session on the build host. Run --fetch or pass
--checkpoint for an authorized local snapshot. --source can specify the
upstream git checkout, --exported accepts an existing INT8 export directory.
For export use a Python 3.10+ environment with torch, tokenizers, safetensors,
huggingface-hub, numpy, scipy, soundfile, onnx and onnxruntime. --verify only
needs the standard library.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODEL = "OpenFormosa/blackbear-flash-asr"
SOURCE = "093daca8dead58a745c62c57f6e38db6e12dd088"
BUNDLE = Path(__file__).resolve().parents[2] / "Vendor" / "BlackBear"
FILES = ("flash.int8.onnx", "tokenizer.json")
CONTRACT = dict(model=MODEL, sampleRate=24000, language="zh", quantization="int8", vocabulary=8192)


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def digest(path, algorithm="sha256", prefix=b""):
    h = hashlib.new(algorithm)
    h.update(prefix)
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def verify(directory):
    manifest = directory / "manifest.json"
    require(manifest.is_file(), "BlackBear INT8 package is not installed")
    meta = json.loads(manifest.read_text())
    require(all(meta.get(k) == v for k, v in CONTRACT.items()), "Unexpected ASR package")
    for name in FILES:
        path = directory / name
        require(path.is_file() and digest(path) == meta.get("sha256", {}).get(name), f"Bad checksum for {name}")
    print(f"Verified {MODEL} at {directory}")


def fetch():
    from huggingface_hub import HfApi, snapshot_download
    files = ("config.json", "model.safetensors", "tokenizer.json")
    try:
        info = HfApi().model_info(MODEL, token=True, files_metadata=True)
        folder = Path(snapshot_download(MODEL, revision=info.sha, allow_patterns=list(files), token=True))
    except Exception as exc:
        raise SystemExit(f"Authorized snapshot required. Check your Hugging Face login and access at https://huggingface.co/{MODEL}") from exc
    entries = {entry.rfilename: entry for entry in info.siblings}
    for name in files:
        path, entry = folder / name, entries[name]
        if entry.lfs:
            valid = digest(path) == entry.lfs.sha256
        else:
            prefix = f"blob {path.stat().st_size}\0".encode()
            valid = digest(path, "sha1", prefix) == entry.blob_id
        require(valid, f"Invalid snapshot file {name}")
    return folder, info.sha


def export(work, args):
    checkpoint, revision = fetch() if args.fetch else (args.checkpoint.resolve(), "local")
    source = args.source
    if source is None:
        source = work / "upstream"
        subprocess.run(["git", "clone", "--no-checkout", f"https://github.com/{MODEL}.git", str(source)], check=True)
        subprocess.run(["git", "-C", str(source), "checkout", "--detach", SOURCE], check=True)
    head = subprocess.check_output(["git", "-C", str(source), "rev-parse", "HEAD"], text=True).strip()
    require(head == SOURCE, f"Expected upstream export revision {SOURCE}")
    subprocess.run(["git", "-C", str(source), "diff", "--exit-code", "HEAD", "--", "scripts", "src"], check=True)
    destination = work / "export"
    command = [sys.executable, str(source / "scripts/export_onnx.py"), "--model", str(checkpoint),
               "--out", str(destination), "--language", "zh", "--quantize", "int8"]
    if args.check_audio:
        command.extend(["--check-audio", str(args.check_audio)])
    subprocess.run(command, check=True)
    shutil.copyfile(checkpoint / "tokenizer.json", destination / "tokenizer.json")
    return destination, revision


def package(folder, revision, bundle):
    import onnx
    graph = onnx.load(str(folder / FILES[0]), load_external_data=False)
    require(all(not t.external_data for t in graph.graph.initializer), "Expected a single-file graph")
    onnx.checker.check_model(graph)
    require(any(op.op_type == "MatMulInteger" for op in graph.graph.node), "Missing INT8 matrix products")
    require(any(op.op_type == "MatMul" and "mel" in op.input for op in graph.graph.node),
            "Expected upstream float mel projection")
    require([v.name for v in graph.graph.input] == ["audio"] and
            [v.name for v in graph.graph.output] == ["logits"], "Unexpected graph inputs/outputs")
    require(graph.graph.output[0].type.tensor_type.shape.dim[-1].dim_value == 8192, "Wrong CTC output width")
    tokenizer = json.loads((folder / FILES[1]).read_text())
    require(tokenizer["model"]["type"] == "BPE" and
            set(tokenizer["model"]["vocab"].values()) == set(range(8192)), "Unexpected CTC vocabulary")
    require(45_000_000 <= (folder / FILES[0]).stat().st_size <= 60_000_000,
            "Unexpected BlackBear INT8 graph size")
    meta = dict(CONTRACT, checkpointRevision=revision, exporter=SOURCE if revision != "exported" else "external",
                sha256={name: digest(folder / name) for name in FILES})
    bundle.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=bundle.parent) as staging:
        staging = Path(staging)
        for name in FILES:
            shutil.copyfile(folder / name, staging / name)
        (staging / "manifest.json").write_text(json.dumps(meta, indent=2) + "\n")
        for name in (*FILES, "manifest.json"):
            (staging / name).replace(bundle / name)
    verify(bundle)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--verify", action="store_true")
    mode.add_argument("--fetch", action="store_true")
    mode.add_argument("--checkpoint", type=Path)
    mode.add_argument("--exported", type=Path)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--check-audio", type=Path)
    parser.add_argument("--bundle", type=Path, default=BUNDLE)
    args = parser.parse_args()
    if args.verify:
        return verify(args.bundle)
    with tempfile.TemporaryDirectory() as work:
        folder, revision = (args.exported, "exported") if args.exported else export(Path(work), args)
        package(folder, revision, args.bundle)


if __name__ == "__main__":
    main()
