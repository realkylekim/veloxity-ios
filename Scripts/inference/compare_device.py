#!/usr/bin/env python3
"""Validate paired VXProbe short trials. Never convert time or impact scores to energy."""
import argparse
import json
import math
import re
from pathlib import Path
from statistics import median


def require(test, message):
    if not test:
        raise ValueError(message)


def compare(records):
    summaries = []
    identity = None
    expected = {}
    for run in records:
        require(run["status"] == "finished" and not run.get("targetSeconds"), "incomplete or sustained trial")
        digest = run["reportedModelSHA256"]
        require(re.fullmatch("[a-f0-9]{64}", digest), "missing host model digest")
        metadata = tuple(run[k] for k in ("reportedModelSHA256", "modelBytes", "parameters", "os", "metal",
                                         "ggml", "context", "batch", "kv", "threads", "cap", "startThermal"))
        if identity is None:
            identity = metadata
        require(identity == metadata, "workload, device or thermal mismatch")
        order = run["variants"]
        require(len(order) == 3 and set(order) == {"baseline", "cow", "backend"}, "need three arms")
        arms = {}
        turns = run.get("turnsPerCycle", 4)
        require(turns >= 2 and len(run["rows"]) == len(order) * turns, "missing turns")
        for i, arm in enumerate(order):
            rows = run["rows"][i*turns:(i+1)*turns]
            for turn, row in enumerate(rows):
                require(row["turn"] == turn and row["mode"] == arm, "incorrect ordering")
                require(0 <= row["reused"] < row["prompt"] and 0 < row["tokens"] <= run["cap"], "token counts")
                for key in ("ttft", "speed", "elapsed", "prefill"):
                    require(math.isfinite(row[key]) and row[key] > 0, "invalid " + key)
                for k in ("promptSHA256", "sha256"):
                    require(re.fullmatch("[a-f0-9]{64}", row[k]), "missing " + k)
                hashes = tuple(row[k] for k in ("promptSHA256", "sha256", "prompt", "tokens"))
                require(expected.setdefault(turn, hashes) == hashes, "prompt or generated token mismatch")
            warm = rows[1:]
            arms[arm] = dict(
                submitted=sum(r["prompt"]-r["reused"] for r in warm),
                medianTTFT=median(r["ttft"] for r in warm),
                medianPrefill=median(r["prefill"] for r in warm),
                medianTokensPerSecond=median(r["speed"] for r in warm),
                backendSelections=sum(r["backendSelected"] for r in rows),
                thermal=[[r["thermalStart"],r["thermalEnd"]] for r in rows])
        for arm in arms.values():
            for quantity in ("submitted", "medianTTFT"):
                arm[quantity+"Reduction"] = 1 - arm[quantity]/arms["baseline"][quantity]
        summaries.append(dict(order=order, arms=arms, warmTurns=turns-1, tokenHashesMatch=True,
                              thermalDrift=any(r["thermalEnd"] != run["startThermal"] for r in run["rows"]),
                              joulesPerToken=None, dramBytesPerToken=None, watts=None))
    return summaries


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="+")
    args = parser.parse_args()
    try:
        print(json.dumps(compare([json.loads(f.read_text()) for f in args.files]), indent=2))
    except (ValueError, KeyError, TypeError) as err:
        parser.error(str(err))
