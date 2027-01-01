"""Offline aggregation of a completed objective TuningRegistry export. Python 3.10+."""
import collections
import json
import math
import statistics as st
import sys
from pathlib import Path


# Per-split counts in TuningDataset, including the extra long-context case in QA.
# An absent prompt in both arms would otherwise pass a paired key-set check.
CORPORA = {
    "xythera-public-1": dict(math=12, qa=3, factual=2, logic=2, programming=1,
                            completion=1, structured=2, tool=1, multiAgent=1)
}
SPLITS = ("search", "validation", "heldOut", "regression")
COMPUTE = ("batch", "context", "gpuLayers", "threads", "maxOutput", "quantizeKeys")
SAMPLING = ("temperature", "topK", "topP", "minP", "repetition", "sampling", "seed")


def bootstrap_free_contrast(baseline, comparison, trials):
    if not baseline or baseline.keys() != comparison.keys() or trials < 1:
        raise ValueError("Unpaired or missing rows, or invalid comparison count")
    clusters = collections.defaultdict(list)
    for key, base in baseline.items():
        clusters[key[0]].append(comparison[key] - base)
    means = [st.mean(group) for group in clusters.values()]
    wins = sum(v > 1e-12 for v in means)
    losses = sum(v < -1e-12 for v in means)
    non_ties = wins + losses
    p = min(1, 2 * sum(math.comb(non_ties, i) for i in range(min(wins, losses)+1)) / 2**non_ties)
    width = math.sqrt(2*math.log(40*trials)/len(means))
    center = st.mean(means)
    sd = st.stdev(means) if len(means) > 1 else None
    variance = [st.variance(v) for v in clusters.values() if len(v) > 1]
    return dict(n=len(means), matched=len(baseline), win=wins, loss=losses,
                tie=len(means)-non_ties, mean=center, median=st.median(means), sd=sd,
                effect=center/sd if sd and sd > 1e-12 else None,
                seed_variance=st.mean(variance) if variance else None,
                lower=max(-1,center-width), upper=min(1,center+width), p=p, adjusted_p=min(1,p*trials))


def key(row):
    return row["example"]["id"], row["seed"]


def positive(number):
    return type(number) in (int, float) and math.isfinite(number) and number > 0


def scores(rows):
    indexed = {}
    for row in rows:
        value = row["score"].get("value")
        if type(value) not in (int, float) or not 0 <= value <= 1:
            raise ValueError("Expected an objective score in [0,1]")
        if key(row) in indexed:
            raise ValueError("Duplicate trial")
        indexed[key(row)] = 0 if row["score"]["rejected"] else value
    return indexed


def subgroup_scores(rows, field):
    """Describe an arm's observed rows without treating repeated seeds as new cases."""
    groups = collections.defaultdict(list)
    for row in rows:
        groups[field(row["example"])].append(row)
    result = {}
    for label, group in sorted(groups.items()):
        values = scores(group)
        result[str(label)] = dict(n=len(group), cases=len({k[0] for k in values}),
                                  correct=sum(values.values()), mean=st.mean(values.values()),
                                  rejected=sum(r["score"]["rejected"] for r in group))
    return result


def aggregate(rows):
    runs = [r["run"] for r in rows]
    speed = [r["speed"] for r in runs if positive(r.get("speed"))]
    peaks = [r["peakBytes"] for r in runs if positive(r.get("peakBytes"))]
    if not runs or not all(positive(r.get("seconds")) for r in runs):
        raise ValueError("Missing or invalid first-token measurement")
    return dict(n=len(rows), correct=sum(scores(rows).values()),
                rejected=sum(r["score"]["rejected"] for r in rows),
                ttft_mean=st.mean(r["seconds"] for r in runs),
                ttft_median=st.median(r["seconds"] for r in runs),
                speed_mean=st.mean(speed) if speed else None, speed_n=len(speed),
                peak_bytes=max(peaks, default=None), peak_n=len(peaks),
                by_language=subgroup_scores(rows, lambda x: x["language"]),
                by_history_messages=subgroup_scores(rows, lambda x: len(x["history"])))


def cohorts(e, split):
    count = CORPORA.get(e["dataset"], {}).get(e["task"])
    seeds = e["seeds"][:1] if split == "search" else e["seeds"]
    if not count or not seeds or len(set(seeds)) != len(seeds):
        raise ValueError("Unsupported objective corpus or invalid seed set")
    expected = {(f"{e['task']}.{split}.{i:02d}", seed)
                for i in range(1, count + 1) for seed in seeds}
    grouped = collections.defaultdict(list)
    for r in e["records"]:
        if r["example"]["split"] == split:
            grouped[r["candidate"]].append(r)
    finalist = e.get("finalist")
    required = {0} if split == "search" and finalist is None else {0, finalist}
    if not required <= grouped.keys():
        raise ValueError(f"Missing baseline or finalist in {split}")
    if split != "search" and len(grouped) != 2:
        raise ValueError("Unexpected arm outside search")
    baseline = {key(r): r for r in grouped[0]}
    matched = {}
    for arm, rows in grouped.items():
        if not 0 <= arm < len(e["candidates"]):
            raise ValueError("Unknown candidate")
        keys = scores(rows).keys()
        if keys != expected:
            # Partial halving rungs are ineligible for the full search frontier.
            if split == "search" and arm not in required and keys < expected:
                continue
            raise ValueError(f"Wrong case or seed coverage in {split}, arm {arm}")
        for row in rows:
            base = baseline[key(row)]
            example, run = row["example"], row["run"]
            if (example != base["example"] or example["version"] != e["dataset"]
                    or example["task"] != e["task"] or run["machine"] != e["device"]):
                raise ValueError("Input, dataset or device mismatch")
            if any(run.get(k) != base["run"].get(k) for k in
                   ("engine", "tokenizerFingerprint", "parameterCount", "promptTokens", "coldStart")):
                raise ValueError("Inconsistent runtime or prefill across arms")
            requested = dict(e["candidates"][arm], seed=row["seed"])
            effective = run["tuning"]
            if row["tuning"] != requested or any(effective.get(k) != requested.get(k) for k in SAMPLING):
                raise ValueError("Unmatched sampler configuration or seed")
            if any(effective[k] != base["run"]["tuning"][k] for k in COMPUTE):
                raise ValueError("Unmatched effective compute configuration")
        matched[arm] = rows
    return matched


def search_summary(e):
    arms = {k: aggregate(v) for k, v in cohorts(e, "search").items()}
    complete = {k: v for k, v in arms.items() if not v["rejected"]}
    use_speed = bool(complete) and all(a["speed_n"] == a["n"] for a in complete.values())
    use_memory = bool(complete) and all(a["peak_n"] == a["n"] for a in complete.values())

    def objectives(a):
        return ([a["correct"] / a["n"], -a["ttft_mean"]]
                + ([a["speed_mean"]] if use_speed else [])
                + ([-a["peak_bytes"]] if use_memory else []))

    def dominates(a, b):
        return a != b and all(x >= y for x, y in zip(a, b))

    vectors = {k: objectives(a) for k, a in complete.items()}
    frontier = [i for i, v in vectors.items() if not any(dominates(w, v) for w in vectors.values())]
    metrics = ["accuracy", "mean_ttft"] + (["speed"] if use_speed else []) + (["peak_bytes"] if use_memory else [])
    return dict(search=arms, frontier=frontier, frontier_metrics=metrics)


def summarize(e):
    no_eligible = e.get("stopReason") == "noEligible"
    finalist = e.get("finalist")
    if e["status"] != "completed" or (not no_eligible and not finalist):
        raise ValueError("Need a completed objective study with a finalist or noEligible result")
    if no_eligible and (finalist is not None or any(r["example"]["split"] != "search" for r in e["records"])):
        raise ValueError("A noEligible study must contain only search records and no finalist")
    if len({row["id"] for row in e["records"]}) != len(e["records"]):
        raise ValueError("Duplicate trial ID")
    if any(row["example"]["split"] not in SPLITS for row in e["records"]):
        raise ValueError("Unexpected split")
    report = dict(experiment=e["id"], weight=e["model"]["digest"], finalist=finalist,
                  runtime=e["runtime"], dataset=e["dataset"], evaluator=e["evaluator"],
                  device=e["device"], task=e["task"], traced=e["trace"], **search_summary(e))
    if no_eligible:
        report["stopReason"] = "noEligible"
        return report
    comparisons = max(e["search"]["budget"], len(e["candidates"])-1)
    for split in SPLITS[1:]:
        arms = cohorts(e, split)
        a, b = arms[0], arms[e["finalist"]]
        report[split] = dict(baseline=aggregate(a), candidate=aggregate(b),
                             comparison=bootstrap_free_contrast(scores(a), scores(b), comparisons))
    return report


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/inference/summarize.py experiment.json")
    try:
        export = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
        print(json.dumps(summarize(export), indent=2, allow_nan=False))
    except (OSError, KeyError, TypeError, ValueError, IndexError) as error:
        sys.exit(f"Cannot summarize experiment: {error}")
