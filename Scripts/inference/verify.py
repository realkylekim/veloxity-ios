"""Verify a local evidence directory against its JSON, CSV and paired summaries."""
import csv
import json
import math
import sys
from pathlib import Path

from calibration import analyze
from summarize import summarize


def check(condition, problem):
    if not condition:
        raise ValueError(problem)


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def verify_study(folder):
    study = load(folder / "experiment.json")
    rows = study["records"]
    check(study["candidates"] == load(folder / "configurations.json"), "Configuration mismatch")
    check(study["candidates"][0] == study["baseline"], "Baseline mismatch")
    keys = {(r["candidate"], r["example"]["id"], r["seed"]) for r in rows}
    check(len(keys) == len(rows) == len({r["id"] for r in rows}), "Repeated trial")
    with (folder / "evaluation.csv").open(encoding="utf-8", newline="") as stream:
        table = list(csv.DictReader(stream))
    check(len(table) == len(rows), "CSV length mismatch")
    for record, line in zip(rows, table):
        run, case = record["run"], record["example"]
        required = dict(trial=record["id"], case=case["id"], split=case["split"],
                        candidate=str(record["candidate"]), seed=str(record["seed"]),
                        tokens=str(run["tokens"]), language=case["language"],
                        rejected=str(record["score"]["rejected"]).lower())
        check(all(line[k] == v for k, v in required.items()), "CSV identity or verdict mismatch")
        for key, value in (("score", record["score"].get("value")), ("ttft_s", run["seconds"]),
                           ("peak_bytes", run.get("peakBytes")), ("tok_s", run.get("speed"))):
            check(line[key] == "" if value is None else float(line[key]) == value, "CSV metric mismatch")
        settings = study["candidates"][record["candidate"]] | {"seed":record["seed"]}
        check(settings == record["tuning"], "Unexpected sampling proposal")
        check(case["version"] == study["dataset"] and case["task"] == study["task"], "Corpus mismatch")
    if any(r["score"].get("value") is not None for r in rows):
        report = json.loads(json.dumps(summarize(study), allow_nan=False))
        check(report == load(folder / "summary.json"), "Objective analysis mismatch")
        if (folder / "effects.json").exists():
            effects = load(folder / "effects.json")
            check(set(report["frontier"]) == set(effects["pareto"]), "Frontier mismatch")
    else:
        check(not study["votes"] and "finalist" not in study, "Unexpected blind choice")
        check(study.get("stopReason") in ("review", "noEligible"), "Check subjective status")
    print(folder.name, study["status"], len(keys))
    return len(keys)


def verify(root):
    total = sum(verify_study(path.parent) for path in sorted(root.glob("*/experiment.json")))
    pair = root / "paired"
    traces = load(pair / "traces.json")
    check(analyze(traces) == load(pair / "calibration.json"), "Calibration mismatch")
    base = load(root / "math" / "experiment.json")
    untraced = {r["example"]["id"]: r for r in base["records"] if r["candidate"] == 0}
    for row in traces[0]:
        other = untraced[row["example"]["id"]]
        check(row["output"] == other["output"] and row["seed"] == other["seed"], "Observer changed output")
    report = load(pair / "comparison.json")
    check(report["pairs"] == len(traces[0]) == len(traces[1]), "Incomplete pairs")
    stats = []
    for left, right in zip(*traces):
        check(left["example"] == right["example"], "Prompt mismatch")
        a, b = [r["run"]["trace"][0] for r in (left,right)]
        check(a["stage"] == b["stage"] == "raw" and a["tokenIndex"] == b["tokenIndex"] == 0, "Wrong stage")
        tokens = [{t["id"]:t["probability"] for t in side["top"]} for side in (a,b)]
        intersection = sorted(tokens[0].keys() & tokens[1].keys())
        distributions = []
        for side in tokens:
            ps = [side[k] for k in intersection]
            distributions.append(ps + [max(0,1-sum(ps))])
        js = sum(v * math.log(2*v/(x+y))/2 for x,y in zip(*distributions) for v in (x,y) if v > 0)
        stats.append(dict(topAgreement=a["top"][0]["id"] == b["top"][0]["id"],
                          meanRankOverlap=len(intersection)/len(tokens[0]), meanCollapsedJSD=js,
                          meanEntropyDelta=a["entropy"]-b["entropy"],
                          meanTopProbabilityDelta=a["topProbability"]-b["topProbability"]))
    for name in stats[0]:
        check(math.isclose(report[name], sum(s[name] for s in stats)/len(stats), abs_tol=1e-10), name)
    print("Recorded generations excluding warm-ups:", total + sum(map(len,traces)))


if __name__ == "__main__":
    verify(Path(sys.argv[1]) if len(sys.argv) == 2 else Path(__file__).resolve().parents[2] / "docs/verification/inference")
