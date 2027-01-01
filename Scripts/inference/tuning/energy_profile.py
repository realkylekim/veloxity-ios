#!/usr/bin/env python3
"""Build an importable EnergyProfile from held-out LocalRuns and calibrated device readings."""
from __future__ import annotations

import argparse
from collections import defaultdict
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import re
import statistics
import sys

NATIVE = {"metal", "cpu"}
CORE = {"coreML", "coreMLCPU", "coreMLGPU", "neuralEngine"}
WORK = {"companion", "motion", "tts", "asr", "embedding", "retrieval"}
HEAT = ("Nominal", "Fair", "Serious", "Critical")
KEYS = ("digest", "hardware", "os", "version", "coreArtifact", "context", "batch",
        "requestedMicrobatch", "threads", "gpuLayers", "quantized", "thermalStart", "lowPowerMode", "contention")
POLICY = ("temperature", "topP", "minP", "topK", "repetition", "maxOutput", "sampling",
          "seed", "lookupEnabled", "backendSampling")
OBJECTIVES = ("joulesPerToken", "tokensPerSecond", "ttft", "p95", "loadSeconds", "peakBytes")


def check(condition, message):
    if not condition:
        raise ValueError(message)


def unique(pairs):
    result = {}
    for key, value in pairs:
        check(key not in result, "Duplicate JSON key")
        result[key] = value
    return result


def decode(raw):
    def reject(_):
        raise ValueError("Non-finite JSON number")
    return json.loads(raw, object_pairs_hook=unique, parse_constant=reject)


def number(value, low=0, high=math.inf):
    return type(value) in (int, float) and math.isfinite(value) and low < value <= high


def integer(value, low=1, high=2**63 - 1):
    return type(value) is int and low <= value <= high


def digest(value):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value)


def validate_study(s):
    check(integer(s["schema"], 1, 1) and s["target"] == "Veloxity" and s["physicalDevice"] is True
          and s["heldOut"] is True, "Need a held-out physical Veloxity study")
    check(re.fullmatch(r"iPhone\d+,\d+", s["hardware"]) and s["os"].strip()
          and s["version"].strip() and "unknown" not in s["version"].lower(), "Missing hardware/OS/runtime")
    check(digest(s["digest"]) and (s["coreArtifact"] is None or digest(s["coreArtifact"])),
          "Invalid GGUF or Core ML manifest hash")
    check(integer(s["context"], 512, 16384) and s["context"] % 512 == 0 and s["batch"] in (32, 64, 128, 256, 512)
          and integer(s["batch"]) and integer(s["threads"]) and integer(s["gpuLayers"], 0, 128)
          and (s["requestedMicrobatch"] is None or integer(s["requestedMicrobatch"], 32, s["batch"])),
          "Outside RuntimeTuning bounds")
    check(type(s["quantized"]) is bool and type(s["lowPowerMode"]) is bool and integer(s["thermalStart"], 0, 1),
          "Invalid KV, power mode or initial thermal state")
    check(s["contention"] == sorted(set(s["contention"])) and set(s["contention"]) <= WORK,
          "Invalid contention signature")
    arms = [s["baseline"], *s["candidates"]]
    check(s["baseline"] == ("metal" if s["gpuLayers"] else "cpu") and len(set(arms)) == len(arms) > 1
          and set(arms) <= NATIVE | CORE, "Select native baseline and distinct concrete candidates")
    check(s["precision"] not in ("F32", "BF16") and re.fullmatch("[A-Z0-9_.-]+", s["precision"]),
          "Unsupported source precision")
    if CORE.intersection(arms):
        check(s["coreArtifact"] and s["precision"] == "F16" and not s["quantized"],
              "Core ML comparisons need the same FP16 source, FP16 KV and a pinned artifact")
    check(s["energySource"] in ("calibrated-joules", "calibrated-watts") and digest(s["calibrationSHA256"])
          and number(s["relativeUncertainty"], 0, 1) and s["relativeUncertainty"] < 1,
          "Missing calibrated energy source or relative uncertainty bound")
    check(integer(s["expectedPairs"], 1, 100000), "Specify the predeclared paired run count")
    return arms


def meter(path, study):
    """Input covers the full request including load and final decoding. No battery proxies."""
    groups = defaultdict(list)
    watts = study["energySource"] == "calibrated-watts"
    with path.open(newline="", encoding="utf-8") as file:
        reader = csv.reader(file)
        check(next(reader, []) == ["sample", "seconds", "watts" if watts else "joules"], "Wrong meter header")
        for i, fields in enumerate(reader, 2):
            check(len(fields) == 3 and fields[0].strip(), f"Malformed meter row {i}")
            t, value = map(float, fields[1:])
            check(math.isfinite(t) and t >= 0 and math.isfinite(value) and value >= 0, "Invalid meter reading")
            groups[fields[0]].append((t, value))
    result = {}
    for key, readings in groups.items():
        duration, energy = readings[-1]
        if watts:
            check(readings[0][0] == 0 and duration > 0, "Incomplete power series")
            energy = 0.0
            for (a, x), (b, y) in zip(readings, readings[1:]):
                check(0 < b - a <= min(0.1, duration * .05) + 1e-9, "Unordered or sparse power series")
                energy += (b - a) * (x + y) / 2
        else:
            check(len(readings) == 1, "Duplicate Joule reading")
        check(number(duration) and number(energy), "Missing measured joules or duration")
        result[key] = (duration, energy)
    return result


def validate_run(s, item, readings):
    run = item["run"]
    tuning, metric = run["tuning"], run["measurement"]
    arm = metric["backend"]
    check(metric["requested"] == arm and not metric.get("fallback"), "Fallback or ambiguous backend")
    check(item["digest"] == s["digest"] and run["machine"] == s["hardware"] and metric["system"] == s["os"]
          and item["lowPowerMode"] is s["lowPowerMode"], "Hardware, model, OS or power mode mismatch")
    core = arm in CORE
    check(metric.get("artifact") == (s["coreArtifact"] if core else None)
          and metric["version"] == (s["coreArtifact"] if core else s["version"])
          and run["engine"] == ("Core ML" if core else "Metal" if arm == "metal" else "CPU"),
          "Wrong runtime, artifact or execution path")
    check(sorted(set(metric["concurrent"]) - {"llm"}) == s["contention"], "Contention mismatch")
    check(tuning["context"] == run["context"] == s["context"] and tuning["quantizeKeys"] is s["quantized"]
          and tuning.get("microbatch") == s["requestedMicrobatch"], "Context, microbatch request or KV mismatch")
    check(tuning["batch"] == metric["logicalBatch"] and integer(tuning["batch"], 1, s["batch"])
          and integer(metric["microbatch"]) and integer(tuning["threads"], 1, s["threads"])
          and integer(tuning["gpuLayers"], 0, 128) and (tuning["gpuLayers"] > 0) == (arm == "metal"),
          "Invalid execution configuration")
    check(type(run["coldStart"]) is bool and run["thermalStart"] == HEAT[s["thermalStart"]]
          and run["thermal"] in HEAT, "Cold-start or thermal mismatch")
    temperatures = [s["thermalStart"], HEAT.index(run["thermal"])]
    for event in metric["thermalChanges"]:
        check(re.fullmatch("[0-9]+:[0-3]", event), "Malformed thermal event")
        temperatures.append(int(event.split(":")[1]))
    check(item["qualityPassed"] is True and digest(item["outputDigest"]) and digest(item["promptDigest"])
          and run["truncated"] is False, "Unverified quality, missing digests or truncated answer")
    check(integer(item["promptBytes"]) and integer(run["tokens"], 2) and integer(run["promptTokens"])
          and integer(run["peakBytes"]) and integer(tuning["seed"], 0, 2**31 - 1), "Invalid sizes or random seed")
    check(all(number(run[k]) for k in ("speed", "seconds", "elapsed", "firstVisibleSeconds"))
          and run["seconds"] <= run["firstVisibleSeconds"] <= run["elapsed"]
          and (number(run["loadSeconds"], 0, run["seconds"]) if run["coldStart"] else run["loadSeconds"] == 0),
          "Missing or inconsistent timing")
    check(item["sample"] in readings, "Duplicate trial or missing meter reading")
    elapsed, joules = readings.pop(item["sample"])
    check(abs(elapsed - run["elapsed"]) <= .01 * run["elapsed"], "Meter window differs from request by over 1%")
    if metric.get("joules") is not None:
        check(math.isclose(metric["joules"], joules, rel_tol=.01), "Conflicting measured energy")
    dram = metric.get("dramBytes")
    check(dram is None or integer(dram), "Invalid observed DRAM traffic")
    return dict(arm=arm, run=run, joules=joules, dram=dram, heat=max(temperatures),
                config=(tuning["batch"], metric["microbatch"], tuning["threads"], tuning["gpuLayers"]))


def paired(s, items, readings, fingerprint):
    arms = validate_study(s)
    measurements = dict(readings)
    pairs = defaultdict(dict)
    configs = defaultdict(set)
    for item in items:
        check(item["studySHA256"] == fingerprint, "Study fingerprint mismatch")
        check(isinstance(item["pair"], str) and item["pair"].strip() and integer(item["order"], 0, len(arms)-1),
              "Missing pair or order")
        row = validate_run(s, item, measurements)
        arm, run = row["arm"], row["run"]
        check(arm in arms and arm not in pairs[item["pair"]], "Unexpected or duplicated backend")
        configs[arm].add(row["config"])
        policy = {k: run["tuning"].get(k) for k in POLICY}
        check(all(policy[k] is not None for k in POLICY[:6]), "Missing sampling policy")
        row["match"] = (item["promptDigest"], item["promptBytes"], item["outputDigest"], run["tokens"],
                        run["promptTokens"], run["coldStart"], policy)
        row["order"] = item["order"]
        pairs[item["pair"]][arm] = row
    check(not measurements and len(pairs) == s["expectedPairs"], "Unexpected meter rows or incomplete study")
    check(all(len(group) == 1 for group in configs.values()), "Effective execution configuration drifted within an arm")
    for group in pairs.values():
        check(group.keys() == set(arms) and len({r["order"] for r in group.values()}) == len(arms),
              "Missing arm or repeated order")
        check(all(r["match"] == group[arms[0]]["match"] for r in group.values()),
              "Prompt, warm state, output, sampling or seed mismatch")
    return {arm: [pair[arm] for pair in pairs.values()] for arm in arms}


def p95(values):
    return sorted(values)[math.ceil(.95 * len(values)) - 1]


def summarize(rows):
    runs = [r["run"] for r in rows]
    count = sum(run["tokens"] for run in runs)
    duration = math.fsum((r["tokens"] - 1) / r["speed"] for r in runs)
    loads = [r["loadSeconds"] for r in runs if r["coldStart"]]
    joules = math.fsum(r["joules"] for r in rows)
    return dict(joulesPerToken=joules / count, joulesPerRequest=joules / len(rows),
                meanWatts=joules / math.fsum(r["elapsed"] for r in runs),
                tokensPerSecond=(count - len(rows)) / duration,
                ttft=statistics.median(r["seconds"] for r in runs),
                p95=p95([r["elapsed"] for r in runs]),
                loadSeconds=p95(loads) if loads else 0,
                peakBytes=max(r["peakBytes"] for r in runs),
                visibleTTFT=statistics.median(r["firstVisibleSeconds"] for r in runs),
                peakThermal=max(r["heat"] for r in rows),
                dramBytesPerToken=sum(r["dram"] for r in rows) / count if all(r["dram"] for r in rows) else None)


def sign_p(wins, n):
    # Exact one-sided upper tail. Treat non-strict improvements as failures.
    if wins <= n // 2:
        return 1.0
    term = total = 1
    for i in range(n - wins):
        term = term * (n - i) // (i + 1)
        total += term
    return total / (1 << n)


def frontier(metrics):
    names = [*OBJECTIVES, "visibleTTFT", "peakThermal"]
    if all(m["dramBytesPerToken"] is not None for m in metrics.values()):
        names.append("dramBytesPerToken")
    vectors = {arm: [m[k] * (-1 if k == "tokensPerSecond" else 1) for k in names]
               for arm, m in metrics.items()}
    return sorted(arm for arm, v in vectors.items() if not any(
        w != v and all(a <= b for a, b in zip(w, v)) for w in vectors.values()))


def evaluate(study, rows):
    baseline = study["baseline"]
    metrics = {arm: summarize(group) for arm, group in rows.items()}
    raw = metrics[baseline]
    report = dict(metrics=metrics, frontier=frontier(metrics), comparisons={},
                  effective={name: dict(zip(("batch", "microbatch", "threads", "gpuLayers"), arm[0]["config"]))
                             for name, arm in rows.items()})
    eligible = {baseline: raw}
    samples = len({r["match"][0] for r in rows[baseline]})
    uncertainty = study["relativeUncertainty"]
    for name in study["candidates"]:
        arm = metrics[name]
        reasons = []
        # Swift uses stricter admission for an existing session. Require evidence
        # for that threshold too whenever the aggregated metrics would activate it.
        affinity = arm["joulesPerToken"] < raw["joulesPerToken"] * .80 and arm["ttft"] + arm["loadSeconds"] <= raw["ttft"]
        threshold = .80 if affinity else .95
        if arm["joulesPerToken"] * (1 + uncertainty) >= raw["joulesPerToken"] * threshold * (1 - uncertainty):
            reasons.append("energyMargin")
        blocks = defaultdict(list)
        orders = set()
        for a, b in zip(rows[baseline], rows[name]):
            orders.add(a["order"] < b["order"])
            blocks[a["match"][0]].append((a["run"]["coldStart"],
                 b["joules"] * (1 + uncertainty) < a["joules"] * (1 - uncertainty) * threshold))
        if max(arm["peakThermal"], raw["peakThermal"]) >= 2:
            reasons.append("thermalProtection")
        if len(orders) < 2:
            reasons.append("unbalancedOrder")
        if any({cold for cold, _ in cluster} != {True, False} for cluster in blocks.values()):
            reasons.append("coldWarmCoverage")
        wins = sum(all(win for _, win in cluster) for cluster in blocks.values())
        adjusted = min(1, sign_p(wins, samples) * 2 * len(study["candidates"]))
        if samples < 3 or adjusted > .05:
            reasons.append("confidence")
        for cold in (None, False, True):
            subset = lambda side: [row for row in rows[side] if cold is None or row["run"]["coldStart"] == cold]
            if not subset(baseline):
                continue
            a, b = summarize(subset(baseline)), summarize(subset(name))
            for key in ("tokensPerSecond", "ttft", "visibleTTFT", "p95", "peakBytes", "peakThermal"):
                if (b[key] < a[key] if key == "tokensPerSecond" else b[key] > a[key]):
                    reasons.append(key)
            if b["joulesPerToken"] * (1 + uncertainty) >= a["joulesPerToken"] * threshold * (1 - uncertainty):
                reasons.append("energyMargin")
        report["comparisons"][name] = dict(clusters=samples, wins=wins, adjustedP=adjusted,
                                           affinity=affinity, reasons=sorted(set(reasons)))
        if not reasons:
            eligible[name] = arm
    accepted = sorted(set(frontier(eligible)) - {baseline})
    report["eligibleFrontier"] = accepted
    if not accepted:
        return report, None
    def pack(name):
        confidence = min(1 - report["comparisons"][key]["adjustedP"] for key in
                         (accepted if name == baseline else [name]))
        return dict(backend=name, qualityPassed=True, measured=True, n=samples, confidence=confidence,
                    **{k: metrics[name][k] for k in OBJECTIVES})
    sizes = [r["match"][1] for r in rows[baseline]]
    profile = {k: study[k] for k in KEYS}
    profile.update(promptMinBytes=min(sizes), promptMaxBytes=max(sizes), baseline=pack(baseline),
                   candidates=[pack(k) for k in accepted])
    return report, profile


def build(study_file, runs_file, meter_file):
    raw = study_file.read_bytes()
    study = decode(raw)
    fingerprint = hashlib.sha256(raw).hexdigest()
    validate_study(study)
    readings = meter(meter_file, study)
    with runs_file.open(encoding="utf-8") as rows:
        paired_rows = paired(study, (decode(line) for line in rows), readings, fingerprint)
    report, profile = evaluate(study, paired_rows)
    report["studySHA256"] = fingerprint
    report["calibrationSHA256"] = study["calibrationSHA256"]
    report["scope"] = {key: study[key] for key in KEYS}
    for key, path in (("runsSHA256", runs_file), ("meterSHA256", meter_file)):
        hasher = hashlib.sha256()
        with path.open("rb") as file:
            while block := file.read(1024 * 1024):
                hasher.update(block)
        report[key] = hasher.hexdigest()
    return report, profile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("study", "runs", "meter", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    report, profile = build(args.study, args.runs, args.meter)
    summary = json.dumps(report, indent=2, allow_nan=False)
    payload = json.dumps(profile, indent=2, allow_nan=False)
    check(len(payload.encode()) + 1 <= 131072, "Profile exceeds import limit")
    args.out.mkdir(parents=True, exist_ok=False)
    (args.out / "report.json").write_text(summary + "\n")
    if profile is None:
        sys.exit("No admissible backend. See report.json. No profile was generated.")
    (args.out / "profile.json").write_text(payload + "\n")
    print(args.out / "profile.json")


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError, ArithmeticError, csv.Error) as error:
        sys.exit(f"Rejected study: {error}")
