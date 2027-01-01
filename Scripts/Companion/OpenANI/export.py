#!/usr/bin/env python3
"""Download, trace, convert, validate and install the three OpenANI-1 ML Programs."""
import argparse
import ast
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import upstream

HERE = Path(__file__).resolve().parent
OUTPUT = HERE.parents[2] / "Features/Companion/App/CompanionAssets/OpenANI"


def channels(cache):
    # Avoid importing the NDJSON producer, which redirects the process's stdout.
    tree = ast.parse((cache / "openani_producer.py").read_text(encoding="utf8"))
    for node in tree.body:
        if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", None) == "ARKIT_52":
            names = ast.literal_eval(node.value)
            if len(names) == len(set(names)) == 52:
                return names
    raise ValueError("Upstream facial channel order not found")


def load(cache):
    import torch
    import graphs
    from openani import model
    from openani.checkpoint import load_checkpoint
    pack = load_checkpoint(cache / "openani-1-body.safetensors")
    fp = load_checkpoint(cache / "openani-1-face.safetensors")
    bp = pack["body"]
    gestures = list(bp["gestures"])
    ae = model.MotionAutoencoder(**pack["ae"]["options"]).eval()
    body = model.body_flow(**bp["options"], gestures=max(1, len(gestures))).eval()
    face_opts = dict(fp["options"], gestures=max(1, len(fp["gestures"])))
    face = model.face_flow(**face_opts).eval()
    ae.load_state_dict(pack["ae"]["weights"])
    body.load_state_dict(bp["weights"])
    # Legacy face pack can omit the projections never called by FaceFlow.
    missing, extra = face.load_state_dict(fp["ema"], strict=False)
    unused = {f"condition.{item}.{param}" for item in ("garment", "command") for param in ("weight", "bias")}
    if extra or not set(missing).issubset(unused):
        raise ValueError(f"Face EMA keys mismatch, missing={missing}, extra={extra}")
    for blocks, width, count, heads in ((ae.decoder, 384, 4, 6), (ae.encoder, 384, 4, 6),
                                        (body.blocks, 384, 8, 6), (face.blocks, 256, 5, 4)):
        if len(blocks) != count or any((b.attention.embed_dim, b.attention.num_heads) !=
                                       (width, heads) for b in blocks):
            raise ValueError("Unexpected OpenANI-1 transformer layout")
    models = graphs.modules(ae, body, face, bp["stats"], fp["stats"])
    rest = graphs.statistic(pack["rest"], 4 * 370).reshape(1, 4, 370)
    b, f = models["BodyFlow"], models["FaceFlow"]
    metadata = dict(
        version=1, sourceRevision=upstream.REVISION, weightsRevision=upstream.WEIGHTS,
        checksums=upstream.CHECKPOINTS, rest=rest.flatten().tolist(),
        offsets=graphs.statistic(bp["offsets"], 61 * 3).flatten().tolist(),
        faceMean=f.mean.flatten().tolist(), faceStd=f.std.flatten().tolist(),
        bodyStyles=body.condition.style.num_embeddings, faceStyles=face.condition.style.num_embeddings,
        gestures=gestures, faceChannels=channels(cache),
        bodyMelMean=b.mel_mean.item(), bodyMelStd=b.mel_std.item(),
        faceMelMean=f.mel_mean.item(), faceMelStd=f.mel_std.item()
    )
    if metadata["bodyStyles"] != 84 or len(gestures) != len(set(gestures)):
        raise ValueError("Unexpected style/gesture vocabulary")
    torch.set_num_threads(min(4, torch.get_num_threads()))
    return models, rest, metadata


def convert(name, traced, cases, options, destination, cache):
    import coremltools as ct
    import numpy as np
    import torch
    features = cases[0][0]
    inputs = [ct.TensorType(name=key, shape=tuple(t.shape),
                            dtype=np.int32 if t.dtype == torch.int32 else np.float32)
              for key, t in features.items()]
    label = "motion" if name == "MotionDecoder" else "velocity"
    # Preserve frequency, normalization and attention reductions when pure
    # float16 drifts. Keep the Swift API unchanged regardless of precision.
    # Compute the sinusoidal time argument in Float32. A float16 rounding
    # near t * 1000 creates a phase error before the first projection.
    def fp16_safe(op):
        if op.op_type in {"sin", "cos", "exp"}:
            return False
        if op.op_type == "mul" and tuple(op.outputs[0].shape) in {(1, 192), (1, 128)}:
            return False
        return True

    precision = ct.transform.FP16ComputePrecision(op_selector=fp16_safe)
    if options.precision == "mixed" and name != "MotionDecoder":
        # The earlier flow projections magnify rounding before the Euler
        # update. Keep reductions and conditioning in float32, and move only
        # the final two blocks' dense projections to float16.
        first = 6 if name == "BodyFlow" else 3
        prefixes = tuple(f"net.blocks.{i}." for i in (first, first + 1))
        def late_projection(op):
            return op.op_type == "linear" and op.weight.name.startswith(prefixes)
        precision = ct.transform.FP16ComputePrecision(op_selector=late_projection)
    elif options.precision == "fp32":
        precision = ct.precision.FLOAT32
    program = ct.convert(
        traced, source="pytorch", convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
        compute_units=ct.ComputeUnit.CPU_ONLY, compute_precision=precision, inputs=inputs,
        skip_model_load=True,
        outputs=[ct.TensorType(name=label, dtype=np.float32)])
    if options.precision == "int8":
        from coremltools.optimize import coreml
        config = coreml.OptimizationConfig(global_config=coreml.OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=4096))
        program = coreml.linear_quantize_weights(program, config=config)
    program.author = "OpenANImates contributors"
    program.short_description = f"OpenANI-1 {name}, converted to ML Program for Xythera"
    program.license = "Apache-2.0 (see accompanying LICENSE and NOTICE)"
    path = cache / f"{name}.mlpackage"
    program.save(str(path))
    subprocess.run(["xcrun", "coremlcompiler", "compile", path, destination], check=True)
    if not (destination / f"{name}.mlmodelc").is_dir():
        raise FileNotFoundError(f"Compiled resource missing for {name}")
    # Run the same compiled artifact that ships to iOS. The Python proxy's
    # implicit compiler also requires a second writable Core ML scratch area.
    compiled = ct.models.CompiledMLModel(str(destination / f"{name}.mlmodelc"),
                                         compute_units=ct.ComputeUnit.CPU_ONLY)
    errors = []
    for features, reference in cases:
        predicted = compiled.predict({key: tensor.numpy() for key, tensor in features.items()})[label]
        if predicted.shape != tuple(reference.shape) or predicted.dtype != np.float32:
            raise ValueError(f"{name} Core ML output has unexpected shape or dtype")
        residual = predicted.astype(np.float64) - reference.numpy()
        peak = float(np.abs(residual).max())
        rms = float(np.sqrt(np.mean(residual**2)))
        print(f"{name} {options.precision}   max abs {peak:.8g}   RMS {rms:.8g}")
        if not np.isfinite(residual).all() or peak > .05 or rms > .005:
            raise ValueError(f"{name} exceeds conversion tolerance; try --precision mixed or fp32")
        errors.append(dict(peak=peak, rms=rms))
    return errors


def install(source, output, replace):
    if not output.exists():
        source.rename(output)
        return
    if not replace or not output.is_dir() or output.is_symlink():
        raise FileExistsError(f"Output exists: {output}")
    allowed = {"BodyFlow.mlmodelc", "MotionDecoder.mlmodelc", "FaceFlow.mlmodelc",
               "metadata.json", "NOTICE", "LICENSE", ".DS_Store"}
    if set(p.name for p in output.iterdir()) - allowed:
        raise ValueError("Refusing to replace a directory containing unrelated files")
    backup = source.parent / "prior"
    output.rename(backup)
    try:
        source.rename(output)
    except BaseException:
        backup.rename(output)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=upstream.CACHE)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--precision", choices=["fp16", "mixed", "fp32", "int8"], default="mixed")
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--replace", action="store_true", help="Replace a previously exported bundle after parity checks")
    args = parser.parse_args()
    cache, output = args.cache.resolve(), args.output.absolute()
    if output.exists() and not args.replace:
        parser.error("Bundle exists, specify another --output or use --replace")
    upstream.prepare(cache, offline=args.offline)
    sys.path.insert(1, str(cache))
    import graphs
    models, rest, metadata = load(cache)
    metadata.update(precision=args.precision, errors={})
    output.parent.mkdir(parents=True, exist_ok=True)
    staging_parent = output.parent.parent if output.parent == OUTPUT.parent else output.parent
    with tempfile.TemporaryDirectory(dir=staging_parent, prefix=".openani-") as work:
        stage = Path(work) / "OpenANI"
        stage.mkdir()
        for name, net in models.items():
            trace, cases = graphs.trace(name, net, rest)
            metadata["errors"][name] = convert(name, trace, cases, args, stage, Path(work))
        (stage / "metadata.json").write_text(json.dumps(metadata, allow_nan=False), encoding="utf8")
        for path in ("LICENSE", "NOTICE"):
            shutil.copyfile(cache / path, stage / path)
        with (stage / "NOTICE").open("a", encoding="utf8") as notice:
            notice.write("\nXythera uses OpenANI-1 weights from OpenANImates, adapted to Core ML.\n"
                         "https://huggingface.co/howdeploy/OpenANI-1\nhttps://github.com/howdeploy/OpenANImates\n")
        subprocess.run([sys.executable, HERE.parent / "Parity/verify_runtime.py",
                        "--upstream", cache, "--weights", cache, "--models", stage], check=True)
        install(stage, output, args.replace)
    print(f"Installed verified {args.precision} bundle at {output}")


if __name__ == "__main__":
    main()
