# OpenANI-1 model build

Run on a Mac with Xcode and the current iOS toolchain selected. This is an
offline-capable build tool. No Python interpreter, checkpoint, network client or
third-party inference service is linked into the app.

From the repository root, use a separate Python environment on the build host.

```sh
python3.13 -m venv /tmp/xythera-model-build
source /tmp/xythera-model-build/bin/activate
python -m pip install 'torch==2.11.0' numpy scipy 'coremltools==9.0'
python Scripts/Companion/OpenANI/export.py --replace
```

The default cache is `~/Library/Caches/Xythera/OpenANI-1/<weights revision>`.
Use `--cache DIR` to choose a cache. The original upstream files are downloaded
from [OpenANImates](https://github.com/howdeploy/OpenANImates/tree/ebaf1e3a3b4b00e7f8663549106d9bb928a11d88/models/openani-1)
and [OpenANI-1](https://huggingface.co/howdeploy/OpenANI-1/tree/8e2d10e43d4991cb364c48a1cedb2f8d77518f3b).
The files, including LICENSE, NOTICE and both safetensors, are SHA-256 checked
before import. A valid source cache mirrors the upstream directory, with
`openani-1-body.safetensors` and `openani-1-face.safetensors` next to
`openani_producer.py`. Use `upstream.py --cache DIR` to prepare this on another
machine, then `export.py --cache DIR --offline` on the Mac.

## Verification

```sh
python Scripts/Companion/OpenANI/upstream.py --sources-only
python Scripts/Companion/OpenANI/test_graphs.py
```

These two commands need no model weights. They test decomposed PyTorch attention
against each original module at four timesteps using explicitly untrained,
seeded parameters. No model bundle is created by this test.

The full export loads the original checkpoints and requires the following checks
before installing any resources.

1. Trace all three PyTorch graphs and compare each with the original
   implementation. This uses batch size one and fixed shapes.
2. Convert to ML Programs, compile with `xcrun coremlcompiler`, evaluate four
   deterministic cases per compiled graph on the CPU, and check
   the returned type, shape and finite values. The initial numeric gate is a
   peak absolute difference of 0.05 and RMS of 0.005 per tensor. These are
   engineering thresholds, not measurements of animation quality.
3. Automatically run `../Parity/verify_runtime.py` to
   compare the Swift audio frontend, steering and four Euler steps against
   upstream PyTorch, with identical input noise for both paths.

The destination is `Features/Companion/App/CompanionAssets/OpenANI/`, inside
the existing folder resource. It contains `BodyFlow.mlmodelc`,
`MotionDecoder.mlmodelc`, `FaceFlow.mlmodelc`, `metadata.json`, LICENSE and
NOTICE. The metadata carries the raw history, rig offsets, channel order,
vocabulary, mel and face statistics, revision IDs, precision and measured
per-graph differences. Use `--replace` to update a previously verified set.
Failed validation leaves the old set intact. Rebuild the iOS target to embed a
new set and check hardware latency separately.

## Precision and tensor conventions

The shipped default is `--precision mixed`. The FP16 conversion of BodyFlow
exceeded both error thresholds. Mixed precision uses FP16 for the decoder and
the dense projections in the last two transformer blocks of each flow. Earlier
projections, flow conditioning and reductions stay in FP32. The
[validation results](../../../docs/companion/validation/README.md) cover the
installed pack. Use `--precision fp32` as a reference. Evaluate
`--precision int8 --output /tmp/xythera-int8` separately. This uses per-channel
weight compression on large tensors with float computation. The same comparison
thresholds apply. Package size and measured device time are separate criteria.

The body and face flows take raw mel magnitudes after the natural logarithm in
`[1,80,72]` order and raw four-frame histories. They apply their own checkpoint
normalization. The body graph consumes the garment's original 18×8 profile.
The graph constructs the eighteen presence flags and 144 scaled bounds.
Both flows return velocity. Swift advances noise in four steps of 0.25. The
motion decoder applies the checkpoint latent scale and returns 12 raw
370-channel frames. Swift denormalizes and clamps the 52 facial channels.
