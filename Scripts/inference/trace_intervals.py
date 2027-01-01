#!/usr/bin/env python3
"""Export only numeric VXProbe intervals from one locally recorded device trace."""
from pathlib import Path
import argparse
import json
import math
from xml.etree import ElementTree as ET
from profile_device import trace, describe, TARGETS


def records(path, schema):
    query = f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'
    result = ET.fromstring(trace("export", "--input", str(path), "--xpath", query))
    for node in result.findall("./node"):
        columns = [x.text for x in node.findall("./schema/col/mnemonic")]
        by_id = {x.get("id"): x for x in node.iter() if x.get("id")}
        for row in node.findall("./row"):
            yield dict(zip(columns, (by_id[x.get("ref")] if x.get("ref") else x for x in row), strict=True))


def value(row, key):
    x = float(row[key].text)
    if not math.isfinite(x):
        raise ValueError(f"invalid {key}")
    return x


def timing(row):
    return {"start": value(row, "start")/1e9, "duration": value(row, "duration")/1e9}


def extract(path):
    data = describe(path, 1)
    if data["platform"] != "iOS" or {"VX Probe", "VXProbe"}.isdisjoint(data["processes"]):
        raise ValueError("Expected an iPhone VXProbe recording")
    report = {k: data[k] for k in ("model", "os", "template", "durationSeconds", "endReason",
                                   "joulesPerToken", "watts", "dramBytesPerToken", "observedComputePlacement")}
    rows = []
    for r in records(path, "OSSignpostIntervals"):
        event = r["name"].get("fmt")
        if (r["subsystem"].get("fmt") == TARGETS["VXProbe"] and event in ("Prefill", "Decode")
                and r["process"].get("fmt", "").startswith(("VX Probe (", "VXProbe ("))):
            rows.append(dict(timing(r), phase=event))
    report["phases"] = rows
    if not rows or len(rows) % 2 or any(row["phase"] != ("Prefill", "Decode")[i % 2] or
                                      row["duration"] <= 0 for i, row in enumerate(rows)):
        raise ValueError("Missing or unpaired signpost intervals")
    if "device-thermal-state-intervals" in data["schemas"]:
        report["thermal"] = [dict(timing(r), state=r["thermal-state"].get("fmt")) for r in
                             records(path, "device-thermal-state-intervals")]
    if "ProcessSubsystemPowerImpact" in data["schemas"]:
        # Different subsystems can have different reporting windows. Do not
        # sum scores, treat them as watts or attribute partial bins to a token.
        report["relativeImpact"] = [dict(timing(r), rowKind=int(value(r, "row-kind")),
            cpu=value(r, "cpu-impact"), gpu=value(r, "gpu-impact"), cpuInstructions=int(value(r, "cpu-instructions")))
            for r in records(path, "ProcessSubsystemPowerImpact") if r["process-name"].get("fmt") == "VXProbe"]
    return report


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("path", type=Path)
    args = p.parse_args()
    print(json.dumps(extract(args.path), indent=2, allow_nan=False))
