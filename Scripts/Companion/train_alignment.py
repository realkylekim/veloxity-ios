#!/usr/bin/env python3
"""Train the phone aligner used for Companion lip sync.

Input: folders written by SpeechAlignmentCorpusTests (index.json + s16 PCM).
Kokoro reports the duration of every phone it renders, so its audio is labelled.
Output: diagonal Gaussians for two sub-states per phone, as one small JSON file.

  train_alignment.py CORPUS_DIR OUTPUT.json
"""
import json, sys, pathlib
import numpy as np

RATE, HOP, WIN, FFT, MELS, CEPS = 24000, 240, 600, 1024, 24, 13
STRESS = set("ˈˌ")
LENGTH = set("12345ː\u0303ʰ")
# Kokoro's durations lag the sound it renders. Measured against vowel energy and, on
# Zonos, against lip closures and hiss. Every label moves earlier by this much.
LAG = .06
POOL, SCALE = 200, .35
SPREAD, LENGTHS, GAP, LONGEST = .3, 2, 3, 45
FLOOR, QUIET = -45, -35   # c0 below the loud frames; 7 units are 4.3 dB

def filters():
    mel = lambda f: 2595 * np.log10(1 + f / 700)
    edges = 700 * (10 ** (np.linspace(mel(80), mel(8000), MELS + 2) / 2595) - 1) / RATE * FFT
    k = np.arange(FFT // 2)
    bank = np.array([np.maximum(0, np.minimum((k - a) / (b - a), (c - k) / (c - b)))
                     for a, b, c in zip(edges, edges[1:], edges[2:])])
    dct = np.array([[np.cos(np.pi * n * (m + .5) / MELS) for m in range(MELS)] for n in range(CEPS)]) * np.sqrt(2 / MELS)
    return bank, dct
BANK, DCT = filters()
WINDOW = .5 - .5 * np.cos(2 * np.pi * np.arange(WIN) / WIN)

def cepstra(pcm):
    n = len(pcm) // HOP
    x = np.concatenate([np.zeros(WIN // 2 - HOP // 2), pcm, np.zeros(WIN)])
    f = np.stack([x[i * HOP:i * HOP + WIN] * WINDOW for i in range(n)])
    p = np.abs(np.fft.rfft(f, FFT)[:, :FFT // 2]) ** 2
    return np.log(p @ BANK.T + 1e-5) @ DCT.T

def features(c, prior=None, weight=100):
    """Level relative to the loud frames. Timbre relative to the voiced mean."""
    c = c.copy()
    top = np.sort(c[:, 0])[int(.95 * (len(c) - 1))]
    if prior is not None: top = max(top, prior[0] - 12)
    loud = c[:, 0] > top - 12
    mean = c[loud, 1:].mean(0) if loud.any() else np.zeros(CEPS - 1)
    if prior is not None:
        n = loud.sum(); mean = (mean * n + np.array(prior[1:]) * weight) / (n + weight)
    raw = np.concatenate([[top], mean])
    c[:, 0] = np.maximum(c[:, 0] - top, FLOOR); c[:, 1:] -= mean
    i = np.arange(len(c)); d = c[np.minimum(i + 2, len(c) - 1)] - c[np.maximum(i - 2, 0)]
    return np.hstack([c, d]), raw

def merge(phones, frames=None):
    """Collapse tokens into acoustic units: stress joins the next phone, tone and length the previous."""
    out, carry = [], 0
    for i, p in enumerate(phones):
        n = frames[i] if frames is not None else 0
        if p in STRESS: carry += n; continue
        if p in LENGTH and out and out[-1][0] != "sil": out[-1][1] += n; continue
        unit = p if p and (p.isalpha() or p in "ʦʨʥʣʧʤᵻ") else "sil"
        if unit == "sil" and out and out[-1][0] == "sil": out[-1][1] += n + carry; carry = 0; continue
        out.append([unit, n + carry]); carry = 0
    return out

def load(folder):
    for item in json.load(open(folder / "index.json")):
        yield item, np.fromfile(folder / item["file"], "<i2").astype(float) / 32768

def train(sets):
    data = []
    for folder in sets:
        for item, pcm in load(folder):
            x, raw = features(cepstra(pcm)); t, seg = -LAG * RATE, []
            for u, n in merge(item["phones"], item["frames"]):
                seg.append((u, round(max(0, t) / HOP), round(max(0, t + n) / HOP))); t += n
            data.append((x, raw, seg))
    bins, dur = {}, {}
    for x, _, seg in data:
        for u, a, b in seg:
            b = min(b, len(x))
            if b - a < 1: continue
            if u == "sil":
                # A word gap is only silence where the sound really stops.
                still = x[a:b][x[a:b, 0] < QUIET]
                if len(still): bins.setdefault((u, 0), []).append(still); bins.setdefault((u, 1), []).append(still)
                continue
            dur.setdefault(u, []).append(b - a); m = (a + b + 1) // 2
            for k, (s, e) in enumerate(((a, m), (m, b) if b > m else (a, b))): bins.setdefault((u, k), []).append(x[s:e])
    # Rare phones borrow the spread of the common ones, or they would win every tie.
    joined = [np.concatenate(b) for b in bins.values()]
    gv = sum(((v - v.mean(0)) ** 2).sum(0) for v in joined) / sum(len(v) for v in joined)
    model = {}
    for (u, k), v in bins.items():
        v = np.concatenate(v); n = len(v)
        var = (v.var(0) * n + gv * POOL) / (n + POOL)
        model.setdefault(u, [None, None])[k] = (v.mean(0), np.maximum(var, gv * .2))
    return dict(model=model, dur={u: float(np.mean(d)) for u, d in dur.items()}, prior=np.mean([r for _, r, _ in data], 0))

def align(net, units, x, final):
    """Explicit-duration Viterbi. Each phone is one segment whose halves have their own
    spectrum and whose length follows that phone's spread. Silence may be skipped."""
    M = net["model"]; units = list(units)
    if not units or units[0] != "sil": units.insert(0, "sil")
    if units[-1] != "sil": units.append("sil")
    n, T = len(units), len(x); cache = {}
    def sums(u):
        if u not in cache:
            cache[u] = [np.concatenate([[0], np.cumsum(-.5 * ((x - m) ** 2 / v + np.log(v)).sum(1) * SCALE)])
                        for m, v in (M[u] if u in M else [(np.zeros(26), np.ones(26) * 9)] * 2)]
        return cache[u]
    V = np.full((n + 1, T + 1), -1e9); V[0, 0] = 0; back = np.zeros((n + 1, T + 1), np.int32)
    tail = np.full((n, 2), -1e9)
    for i, u in enumerate(units):
        a, b = sums(u); quiet = u == "sil"
        if quiet: V[i + 1] = V[i] - (GAP if 0 < i < n - 1 else 0)
        mean = net["dur"].get(u, 9)
        for d in range(1, min(T, 150 if quiet else LONGEST) + 1):
            m = (d + 1) // 2
            got = V[i, :T + 1 - d] + a[m:T + 1 - d + m] - a[:T + 1 - d] + b[d:] - b[m:T + 1 - d + m]
            cost = 0 if quiet else LENGTHS * (np.log(d / mean) / SPREAD) ** 2 / 2
            if not final:
                # The last sound may still be going on.
                open_ = got[-1] - (cost if d > mean else 0)
                if open_ > tail[i, 0]: tail[i] = open_, d
            got = got - cost
            w = got > V[i + 1, d:]
            V[i + 1, d:][w] = got[w]; back[i + 1, d:][w] = d
    seg, e = [], T
    if final: i = n
    else:
        k = int(np.argmax(tail[:, 0])); d = int(tail[k, 1]); seg.append((units[k], T - d, T)); e = T - d; i = k
    while i > 0:
        d = int(back[i, e])
        if d: seg.append((units[i - 1], e - d, e)); e -= d
        i -= 1
    return seg[::-1]

def score(net, folder, stream=False):
    starts, hit, total = [], 0, 0
    for item, pcm in load(folder):
        units = merge(item["phones"], item["frames"]); truth, t = [], -LAG * RATE
        for u, n in units:
            if u != "sil": truth.append((u, t / HOP, (t + n) / HOP))
            t += n
        c = cepstra(pcm); x, _ = features(c, net["prior"])
        if not stream: got = [s for s in align(net, [u for u, _ in units], x, True) if s[0] != "sil"]
        else:
            # What the listener sees: every packet re-aligns only what has arrived.
            got = {}
            for end in range(24, len(c) + 24, 24):
                y, _ = features(c[:end], net["prior"])
                idx = 0
                seg = [s for s in align(net, [u for u, _ in units], y, end >= len(c)) if s[0] != "sil"]
                for i, s in enumerate(seg):
                    if s[2] > end - 24 or i not in got: got[i] = s
            got = [got[i] for i in sorted(got)]
        for a, b in zip(truth, got): starts.append((b[1] - a[1]) * 10)
        lab = lambda s, t: next((u for u, p, q in s if p <= t < q), "sil")
        for t in range(0, len(c), 2):
            a = lab(truth, t)
            if a != "sil": total += 1; hit += a == lab(got, t)
    e = np.array(starts)
    return f"onset error ms: median {np.median(abs(e)):.0f}, p90 {np.percentile(abs(e), 90):.0f}, bias {e.mean():+.0f}; frames on the right phone {100 * hit / total:.0f}%"

if __name__ == "__main__":
    root = pathlib.Path(sys.argv[1]); a, b = root / "kokoro0", root / "kokoro1"
    for tr, te in ((a, b), (b, a)):
        net = train([tr]); print(f"train {tr.name}, unseen voice {te.name}:", score(net, te)); print("   as streamed:", score(net, te, True))
    net = train([a, b]); r = lambda v: [round(float(q), 3) for q in v]
    json.dump(dict(version=1, prior=r(net["prior"]), duration={u: round(d, 2) for u, d in net["dur"].items()},
        phones={u: [dict(m=r(s[0]), v=r(s[1])) for s in m] for u, m in net["model"].items()}),
        open(sys.argv[2], "w"), ensure_ascii=False, separators=(",", ":"))
    print(len(net["model"]), "phones")
