"""Offline paired top-support temperature diagnostic. No changes to any model or profile."""

import json
import math
import statistics
import sys
from pathlib import Path


def index(rows):
    by_case = {}
    for row in rows:
        case = row["example"]
        if case["split"] != "search" or case["id"] in by_case:
            raise ValueError("Use one search draw per independent prompt")
        by_case[case["id"]] = row
    return by_case


def raw(run):
    stages = [s for s in run["trace"] if s["tokenIndex"] == 0 and s["stage"] == "raw"]
    if len(stages) != 1:
        raise ValueError("Expected one unfiltered first-token stage")
    tokens = {item["id"]: item["probability"] for item in stages[0]["top"]}
    if not all(0 < p <= 1 for p in tokens.values()) or sum(tokens.values()) > 1 + 1e-9:
        raise ValueError("Invalid probability mass")
    return tokens


def pairs(traces):
    low, reference = map(index, traces)
    if low.keys() != reference.keys() or len(low) < 3:
        raise ValueError("Unpaired or insufficient data")
    fields = ("engine", "machine", "promptTokens", "tokenizerFingerprint", "parameterCount", "tuning")
    tokenizer = low[next(iter(low))]["run"]["tokenizerFingerprint"]
    for key in sorted(low):
        a, b = low[key], reference[key]
        if a["example"] != b["example"] or a["seed"] != b["seed"]:
            raise ValueError("Prompt or seed mismatch")
        if any(a["run"][name] != b["run"][name] for name in fields):
            raise ValueError("Runtime or tokenizer mismatch")
        if not tokenizer or a["run"]["tokenizerFingerprint"] != tokenizer:
            raise ValueError("Mixed tokenizer")
        p, q = raw(a["run"]), raw(b["run"])
        common = sorted(p.keys() & q.keys())
        if len(common) >= 2:
            yield key, [p[i] for i in common], [q[i] for i in common]


def conditioned(weights, scale):
    transformed = [p ** (1 / scale) for p in weights]
    total = sum(transformed)
    return [p / total for p in transformed]


def divergence(p, q, scale):
    # Jensen-Shannon divergence on the observed intersection, conditional on membership.
    x, y = conditioned(p, scale), conditioned(q, 1)
    return sum((a * math.log(2*a/(a+b)) + b * math.log(2*b/(a+b))) / 2 for a, b in zip(x, y))


def analyze(traces):
    rows = list(pairs(traces))
    if len(rows) < 3:
        raise ValueError("Insufficient common support")
    grid = [i / 20 for i in range(10, 41)]
    losses = {s: [divergence(p, q, s) for _, p, q in rows] for s in grid}
    folds = []
    for i, (key, p, q) in enumerate(rows):
        def objective(s):
            return sum(losses[s][:i] + losses[s][i+1:]), abs(s-1)
        selected = min(grid, key=objective)
        folds.append(dict(case=key, common=len(p), low_mass=sum(p), reference_mass=sum(q),
                          fit_scale=selected, original=losses[1][i], scaled=losses[selected][i]))
    return dict(method="leave-one-prompt-out conditional top-intersection JSD, nats",
                excluded=len(traces[0])-len(rows), folds=folds,
                original_mean=statistics.mean(f["original"] for f in folds),
                scaled_mean=statistics.mean(f["scaled"] for f in folds),
                improved=sum(f["scaled"] < f["original"] for f in folds))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 calibration.py traces.json")
    print(json.dumps(analyze(json.loads(Path(sys.argv[1]).read_text())), indent=2, allow_nan=False))
