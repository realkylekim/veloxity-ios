#!/usr/bin/env python3
"""Pitch, range, loudness and pace of each rendered feeling, so "flat" is a number.

Usage: python3 Scripts/Companion/measure_delivery.py <folder> [<folder> ...]
"""
import pathlib
import sys

import numpy as np

RATE, HOP, SIZE = 24000, 240, 1200


def pitch(x):
    """Autocorrelation pitch per 10 ms, NaN where unvoiced."""
    n = (len(x) - SIZE) // HOP
    w = np.hanning(SIZE)
    f = np.stack([x[i * HOP:i * HOP + SIZE] * w for i in range(n)])
    r = np.fft.irfft(np.abs(np.fft.rfft(f, 4096)) ** 2)[:, :SIZE]
    r = r / (r[:, :1] + 1e-9) / (np.fft.irfft(np.abs(np.fft.rfft(w, 4096)) ** 2)[:SIZE] / (w @ w))
    a, b = RATE // 500, RATE // 110
    k = r[:, a:b].argmax(1)
    level = 10 * np.log10((f ** 2).mean(1) + 1e-9)
    ok = (r[:, a:b].max(1) > 0.55) & (level > level.max() - 30)
    return np.where(ok, RATE / (k + a), np.nan), level


def describe(path):
    x = np.fromfile(path, "<i2") / 32768
    f0, level = pitch(x)
    loud = np.flatnonzero(level > level.max() - 35)
    st = 12 * np.log2(f0[~np.isnan(f0)] / 100)
    inside = level[loud[0]:loud[-1] + 1]
    return dict(hz=float(np.nanmedian(f0)), range=float(np.percentile(st, 90) - np.percentile(st, 10)),
                db=float(10 * np.log10(np.mean(10 ** (inside / 10)))), sec=(loud[-1] - loud[0]) / 100,
                pause=float(np.mean(inside < level.max() - 35) * len(inside) / 100))


for folder in sys.argv[1:]:
    print(folder)
    groups = {}
    for p in pathlib.Path(folder).glob("*.s16"):
        language, feeling = p.stem.split("-")
        groups.setdefault((language[:2], feeling), []).append(describe(p))
    for (language, feeling), rows in sorted(groups.items()):
        m = {k: np.mean([r[k] for r in rows]) for k in rows[0]}
        print(f"  mean {language} {feeling:8s} pitch {m['hz']:5.0f} Hz  range {m['range']:4.1f} st  level {m['db']:6.1f} dB  length {m['sec']:.2f} s")
    for p in sorted(pathlib.Path(folder).glob("*.s16")):
        d = describe(p)
        print(f"  {p.stem:12s} pitch {d['hz']:5.0f} Hz  range {d['range']:4.1f} st  level {d['db']:6.1f} dB  length {d['sec']:.2f} s  pauses {d['pause']:.2f} s")
