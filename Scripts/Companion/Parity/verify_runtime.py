"""Compare production Swift + compiled Core ML against OpenANI-1 PyTorch.

Example (the checkout must include openani_producer.py and all of openani/):
    python3 verify_runtime.py --upstream /path/to/models/openani-1 \
        --weights /path/to/checkpoints --models /path/to/CompanionAssets/OpenANI

No fixture, model or checkpoint is synthesized if required files are missing.
The Swift executable sends its own exact starting noise to PyTorch. The reference
then supplies the same last four *unnormalized* frames to each runtime on each
window, isolating conversion error from cumulative autoregressive drift.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import torch


def compile_runner(tmp):
    here = Path(__file__).resolve().parent
    source = here.parents[2] / "Features/Companion/App"
    sources = [source / f"OpenANI{name}.swift" for name in ("Audio", "Flow", "Models")]
    cli = tmp / "RuntimeParity"
    subprocess.run(["swiftc", "-O", "-swift-version", "6", "-module-cache-path", str(tmp / "cache"),
                    *sources, here / "RuntimeParity.swift", "-o", cli], check=True)
    return cli


def tensor(x):
    return torch.as_tensor(x, dtype=torch.float32)


def flat(t):
    return tensor(t).reshape(-1).tolist()


@torch.inference_mode()
def reference(upstream, weights, cli, tmp):
    sys.path.insert(0, str(upstream.resolve()))
    stdout = sys.stdout
    import openani_producer as original
    sys.stdout = stdout
    from openani import garment
    from openani.generate import strength

    body = original.load_checkpoint(weights / "openani-1-body.safetensors")
    face = original.load_checkpoint(weights / "openani-1-face.safetensors")
    net = original.Body(body, face, "cpu", None, 0, 0)
    stats, fs = net.stats, net.face_stats
    x, y = tensor(net.rest).reshape(1, 4, 370), tensor(net.face_rest).reshape(1, 4, 52)

    # Broadband PCM plus a voiced tone, an internal pause and an unvoiced tail.
    pcm = np.random.default_rng(20261217).normal(0, .015, 56 * 800).astype(np.float32)
    pcm += .1 * np.sin(np.arange(len(pcm)) * 232 * 2 * np.pi / 24000)
    pcm[26 * 800:34 * 800] = 0
    pcm[49 * 800:] = 0
    pcm_path = tmp / "input.f32"
    pcm.tofile(pcm_path)
    net.audio.add(0, pcm)
    empty = original.AudioTimeline(stats["mel_mean"], stats["mel_std"])
    outfit = garment.none()
    outfit[0, 6:14] = tensor([-.17, .17, -.14, .13, .16, .16, .15, .16])
    gesture = int(bool(net.gestures))
    cases = [
        # name, speech frame, style, gesture id, listening, (x,z,yaw)
        ("listening", None, 18, 0, True, (0, 0, 0)),
        ("guided speech", 0, 18, 0, False, (0, 0, 0)),
        ("calm speech", 12, 54, 0, False, (.1, -.02, .04)),
        ("pause + gesture", 24, 41, gesture, False, (.3, .1, -.1)),
        ("speech + steering", 36, 18, 0, False, (.71, .06, .48)),
        ("facial release", 54, 18, 0, False, (.7, .06, .43)),
        ("silent gesture", None, 18, gesture, False, (.62, .06, .34)),
        ("tail", 72, 18, 0, False, (.53, .03, .2)),
    ]
    seeds = [21739 + i for i in range(len(cases))]
    noise = json.loads(subprocess.check_output([cli, "--noise", *map(str, seeds)]))
    requests, expected = [], []
    for i, (name, frame, style, gesture_id, listening, root) in enumerate(cases):
        style = style if style < net.unnamed_style else 0
        first = frame if frame is not None else 0
        timeline = net.audio if frame is not None else empty
        mel, turn, remaining, speaking = timeline.window_conditioning(first, "cpu")
        if listening:
            turn.fill_(original.model.LISTENING)
        style_id = torch.tensor([style])
        gesture_input = torch.tensor([gesture_id])
        cue = tensor([[-.05, .45] if gesture_id else [0., 0.]])
        a, b, heading = root
        anchor = tensor([[np.sin(heading), 1 - np.cos(heading), 3 * a, 3 * b]])
        command = tensor(net.steering.command(*root))[None]
        profile = outfit if i >= 2 else garment.none()
        requests.append(dict(name=name, first=i * 12, voiceFrame=frame, history=flat(x), faceHistory=flat(y),
                             garment=flat(profile), anchor=flat(anchor), cue=flat(cue), root=root,
                             goal=[0, 0, 0], style=style, gesture=gesture_id, listening=listening, seed=seeds[i]))
        sg, ag = strength(style, 1.5, 1.5) if speaking else (1., 1.5 if gesture_id else 1.)
        history = (x - stats["mean"]) / stats["std"]
        latent = net.flow.sample(history, mel, turn, remaining, style_id, gesture_input, cue, anchor,
                                 steps=4, guidance=ag, style_guidance=sg, null_style=net.unnamed_style,
                                 noise=tensor(noise[i][0]).reshape(1, 6, 32),
                                 garment=garment.describe(profile), command=command)
        motion = net.ae.decode(history, latent * stats["latent_std"]) * stats["std"] + stats["mean"]
        expression = torch.zeros(1, 12, 52)
        face_active = speaking or timeline.speech_envelope(first + 6, fade_out=12.0) > 0.005
        if face_active:
            fmel = mel
            if "mel_mean" in fs and "mel_std" in fs:
                fmel = (mel * stats["mel_std"] + stats["mel_mean"] - fs["mel_mean"]) / fs["mel_std"]
            fstyle = style_id if style < net.face_flow.condition.style.num_embeddings else torch.zeros_like(style_id)
            fac = net.face_flow.sample((y - fs["face_mean"]) / fs["face_std"], fmel, turn, remaining, fstyle,
                                       torch.zeros_like(gesture_input), torch.zeros_like(cue), anchor,
                                       steps=4, noise=tensor(noise[i][1]).reshape(1, 12, 52))
            expression = (fac * fs["face_std"] + fs["face_mean"]).clamp(0, 1)
        x = motion[:, -4:]
        y = expression[:, -4:] if face_active else tensor(net.face_rest).reshape(1, 4, 52)
        expected.append(dict(name=name, body=flat(motion), face=flat(expression),
                             command=flat(command), voiced=bool(face_active)))
    return dict(pcm=str(pcm_path), cases=requests), expected


def check(actual, expected, args):
    failures = []
    if len(actual) != len(expected):
        raise ValueError("Wrong window count")
    for pred, truth in zip(actual, expected):
        name = truth["name"]
        if pred["name"] != name or pred["voiced"] != truth["voiced"]:
            raise ValueError(f"{name} window identity or voice gate mismatch")
        np.testing.assert_allclose(pred["command"], truth["command"], rtol=0, atol=1e-6)
        for key in ("body", "face"):
            result = np.array(pred[key])
            target = np.array(truth[key])
            if result.shape != target.shape or not np.isfinite(result).all() or not np.isfinite(target).all():
                raise ValueError(f"{name} {key} invalid tensor")
            error = result - target
            peak = abs(error).max()
            rms = np.sqrt(np.mean(error ** 2))
            print(f"{name:20} {key}   max abs {peak:.7g}   RMS {rms:.7g}")
            if peak > args.max_abs or rms > args.max_rms:
                failures.append(f"{name}/{key}")
    if failures:
        raise ValueError("Outside comparison tolerances: " + ", ".join(failures))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--weights", type=Path, required=True)
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--max-abs", type=float, default=.05)
    parser.add_argument("--max-rms", type=float, default=.005)
    args = parser.parse_args()
    if not all(np.isfinite(x) and x >= 0 for x in (args.max_abs, args.max_rms)):
        parser.error("Tolerances must be finite and nonnegative")
    required = [args.upstream / "openani_producer.py", args.models / "metadata.json"]
    required += [args.weights / f"openani-1-{name}.safetensors" for name in ("body", "face")]
    required += [args.models / f"{name}.mlmodelc" for name in ("BodyFlow", "MotionDecoder", "FaceFlow")]
    missing = [str(p) for p in required if not p.exists()]
    if missing:
        parser.error("Missing runtime input(s): " + ", ".join(missing))
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        cli = compile_runner(tmp)
        fixture, expected = reference(args.upstream, args.weights, cli, tmp)
        path = tmp / "inputs.json"
        path.write_text(json.dumps(fixture, allow_nan=False))
        actual = json.loads(subprocess.check_output([cli, args.models.resolve(), path]))
        check(actual, expected, args)


if __name__ == "__main__":
    main()
