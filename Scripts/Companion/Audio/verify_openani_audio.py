"""Compare Xythera's native streaming frontend with OpenANI-1's PyTorch AudioTimeline.

Run with the upstream models/openani-1 path as the only argument. The upstream
checkout must include openani/gestures.py, rig.py and openani_producer.py.
The test exercises raw input to the two checkpoint normalization wrappers.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np


def signals():
    rng = np.random.default_rng(749)
    signal = rng.normal(0, 0.03, 800 * 92 + 57).astype(np.float32)
    signal += 0.1 * np.sin(np.arange(len(signal)) * 220 * 2 * np.pi / 24000)
    signal[12 * 800:17 * 800] = 0  # shorter than a pause
    signal[23 * 800:30 * 800] = 0
    signal[39 * 800:45 * 800] = 0
    signal[73 * 800:] = 0
    yield signal, [0, 7, 12, 18, 24, 33, 36, 48, 60, 67, 72, 84, 96, 108]
    yield np.zeros(24037, dtype=np.float32), [0, 12, 24, 36]
    pulse = np.zeros(18224, dtype=np.float32)
    pulse[[0, 511, 1023, 9923, 18223]] = 0.25
    yield pulse, [-12, 0, 1, 12, 24]
    yield rng.normal(0, 0.01, 831).astype(np.float32), [0, 1, 12]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream", type=Path)
    args = parser.parse_args()
    sys.path.insert(0, str(args.upstream.resolve()))
    # The producer normally reserves stdout for a live JSON protocol.
    stdout = sys.stdout
    from openani_producer import AudioTimeline
    sys.stdout = stdout

    here = Path(__file__).resolve().parent
    source = here.parents[2] / "Features/Companion/App/OpenANIAudio.swift"
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        executable = tmp / "AudioParity"
        subprocess.run(["swiftc", "-O", "-swift-version", "6", "-module-cache-path", str(tmp / "cache"),
                        str(source), str(here / "AudioParity.swift"), "-o", str(executable)], check=True)
        expected, requests = [], []
        for index, (pcm, frames) in enumerate(signals()):
            file = tmp / f"pcm-{index}.bin"
            pcm.tofile(file)
            ref = AudioTimeline(0, 1)
            ref.add(0, pcm)
            for cuts in ([], [x for x in (1, 793, 837, 8197, 14001, 18131, 24802, 47377) if x < pcm.size]):
                requests.append(dict(pcm=str(file), breaks=cuts, frames=frames))
                for f in frames:
                    mel, turn, left, speaking = ref.window_conditioning(f, "cpu")
                    complete = (f * 800 + 18224 <= pcm.size)
                    face = speaking or ref.speech_envelope(f + 6, fade_out=12.0) > 0.005
                    meta = [int(turn[0]), float(left[0, 0]), float(left[0, 1]), int(speaking), int(complete), int(face)]
                    expected.append(np.concatenate((np.asarray(meta, dtype=np.float32), mel.numpy().ravel())))
        data = subprocess.check_output([str(executable)], input=json.dumps(requests).encode())
        actual = np.frombuffer(data, dtype=np.float32).reshape(len(expected), 5766)
        expected = np.asarray(expected)
        np.testing.assert_allclose(actual[:, :6], expected[:, :6], rtol=0, atol=1e-6)
        error = np.abs(actual[:, 6:] - expected[:, 6:])
        print(f"Windows {len(expected)}, log-mel elements {error.size}, "
              f"max abs {error.max():.8g}, mean abs {error.mean():.8g}")
        np.testing.assert_allclose(actual[:, 6:], expected[:, 6:], rtol=0, atol=2e-4)


if __name__ == "__main__":
    main()
