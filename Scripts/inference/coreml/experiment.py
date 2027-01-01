"""Offline, non-installable compression study. The app accepts only schema 1."""
import argparse
import json
import tempfile
from pathlib import Path

import coremltools as ct
from coremltools.optimize import coreml as opt
from validate import sha


def compress(artifact, output, variant):
    original = json.loads((artifact / "manifest.json").read_text())
    if original["schema"] != 1 or original["precision"] != "fp16" or output.exists():
        raise ValueError("Expected an FP16 production package and a new output directory")
    for name, expected in original["files"].items():
        file = (artifact / name).resolve()
        if not file.is_relative_to(artifact.resolve()) or sha(file) != expected:
            raise ValueError("Package checksum mismatch")
    if variant == "sparse2of4":
        transform = opt.prune_weights
        settings = opt.OpMagnitudePrunerConfig(n_m_ratio=(2, 4), dim=1)
    elif variant == "lut6":
        transform = opt.palettize_weights
        settings = opt.OpPalettizerConfig(mode="uniform", nbits=6)
    else:
        transform = opt.linear_quantize_weights
        settings = opt.OpLinearQuantizerConfig(mode="linear_symmetric", dtype=variant, granularity="per_block",
                                               block_size=32)
    model = ct.models.MLModel(str(artifact / "Decoder.mlpackage"), skip_model_load=True)
    main = model.get_spec().mlProgram.functions["main"]
    ops = next(iter(main.block_specializations.values())).operations
    # The final projection may share the embedding table. Exclude it, the RoPE
    # tables, norm scales and the entire KV and activation paths.
    targets = [op.attributes["name"].immediateValue.tensor.strings.values[0] for op in ops if op.type == "linear"][:-1]
    if len(targets) != 7 * original["layers"]:
        raise ValueError("Unrecognized transformer layout")
    result = transform(model, opt.OptimizationConfig(op_name_configs=dict.fromkeys(targets, settings)))
    ops = next(iter(result.get_spec().mlProgram.functions["main"].block_specializations.values())).operations
    converted = sum(op.type.startswith("constexpr_") for op in ops)
    if converted == 0:
        raise RuntimeError("No weights transformed")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        root = Path(tmp)
        result.save(str(root / "Decoder.mlpackage"))
        manifest = {**original, "schema": 0, "precision": variant, "convertedOps": converted,
                    "baseManifest": sha(artifact / "manifest.json")}
        manifest["files"] = {file.relative_to(root).as_posix(): sha(file)
                             for file in sorted(root.rglob("*")) if file.is_file()}
        (root / "manifest.json").write_text(json.dumps(manifest, sort_keys=True, indent=2) + "\n")
        root.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--variant", required=True, choices=["int4", "int8", "lut6", "sparse2of4"])
    args = parser.parse_args()
    compress(args.artifact, args.output, args.variant)
