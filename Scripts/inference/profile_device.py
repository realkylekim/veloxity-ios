#!/usr/bin/env python3
"""Inspect traces and attach one Instruments template to a running Veloxity on an explicit iPhone."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
from xml.etree import ElementTree as ET

TARGETS = {"Veloxity": "org.xythera.veloxity", "VXProbe": "xythera.veloxity.runtimeprobe26"}
PROFILES = {
    "power": ("Power Profiler", ()),
    "cpu": ("Time Profiler", ()),
    "system": ("System Trace", ()),
    "metal": ("Metal System Trace", ()),
    "counters": ("Metal System Trace", ("Metal GPU Counters",)),
    "coreml": ("Core ML", ()),
    "allocations": ("Allocations", ()),
    "vm": ("Allocations", ()),  # VM Tracker is bundled. Enable snapshots below.
    "leaks": ("Leaks", ()),
}


def run(*command):
    return subprocess.run(command, stdout=subprocess.PIPE, text=True, check=True).stdout


def trace(*args):
    return run("xcrun", "xctrace", *args)


def inventory():
    devices = json.loads(run("xcrun", "xcdevice", "list", "--timeout", "4"))
    # xcdevice can report a trusted network phone available while Instruments
    # still lists it offline. Never accept a simulator with a matching name.
    online = set()
    segment = None
    for line in trace("list", "devices").splitlines():
        if line.startswith("=="):
            segment = line.strip()
        if segment == "== Devices ==" and (match := re.search(r"\(([A-Fa-f0-9-]+)\)\s*$", line)):
            online.add(match[1].upper())
    return [dict(d, instruments=d["identifier"].upper() in online)
            for d in devices if d.get("simulator") is False
            and d.get("platform") == "com.apple.platform.iphoneos"
            and d.get("modelCode", "").startswith("iPhone")]


def select(phones, key):
    found = [d for d in phones if d.get("name") == key or d["identifier"].upper() == key.upper()]
    if len(found) != 1:
        raise ValueError("Use an exact physical iPhone UDID or unique name from the list command.")
    return found[0]


def available():
    return tuple({line.strip() for line in trace("list", kind).splitlines()
                  if line.strip() and not line.startswith("==")} for kind in ("templates", "instruments"))


def options(profile, target):
    template, extra = PROFILES[profile]
    templates, instruments = available()
    if template not in templates:
        raise ValueError(f"Template not installed in current Xcode: {template}")
    args = ["--template", template]
    for inst in (*extra, "os_signpost"):
        if inst not in instruments:
            raise ValueError(f"Instrument not installed in current Xcode: {inst}")
        args += ["--instrument", inst]
    settings = json.loads(trace("record", *args, "--show-recording-options"))
    signposts = settings.get("os_signpost", {})
    if "dynamicTracingEnabledSubsystems" in signposts:
        signposts["dynamicTracingEnabledSubsystems"] = [TARGETS[target]]
    if "recordAllProcessesInSingleProcessMode" in signposts:
        signposts["recordAllProcessesInSingleProcessMode"] = False
    if profile == "vm":
        tracker = settings.get("VM Tracker", {})
        if "automaticSnapshotEnabled" not in tracker:
            raise ValueError("Allocations has no configurable VM Tracker in this Xcode.")
        tracker.update(automaticSnapshotEnabled=True, snapshotIntervalInSeconds=5)
    return args, settings


def duration(text):
    match = re.fullmatch(r"([1-9][0-9]*)(s|m|h)", text)
    if not match:
        raise argparse.ArgumentTypeError("Use a positive duration like 60s, 15m or 30m.")
    return int(match[1]) * {"s": 1, "m": 60, "h": 3600}[match[2]]


def export_file(path, query, destination):
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(f"Export already exists: {destination}")
    trace("export", "--input", str(path), "--xpath", query, "--output", str(destination))


def describe(path, number, output=None, expected=None, target=None):
    toc = trace("export", "--input", str(path), "--toc")
    if output:
        (output / "toc.xml").write_text(toc)
    node = ET.fromstring(toc).find(f"./run[@number='{number}']")
    if node is None:
        raise ValueError(f"Run {number} missing in trace.")
    device = node.find("info/target/device")
    processes = node.findall("info/target/process")
    if device is None:
        raise ValueError("No target device in trace.")
    names = [p.get("name") for p in processes]
    if expected:
        allowed = {"VXProbe","VX Probe"} if target == "VXProbe" else {target}
        if device.get("uuid", "").upper() != expected["identifier"].upper() or not allowed.intersection(names):
            raise ValueError("Target in trace differs from the explicitly selected device or process.")
    schemas = sorted({e.get("schema") for e in node.findall("data/table") if e.get("schema")})
    result = {
        "platform": device.get("platform"), "model": device.get("model"),
        "os": device.get("os-version"), "processes": names,
        "template": node.findtext("info/summary/template-name"),
        "instrumentsVersion": node.findtext("info/summary/instruments-version"),
        "durationSeconds": float(node.findtext("info/summary/duration") or 0) or None,
        "endReason": node.findtext("info/summary/end-reason"),
        "tracks": [e.get("name") for e in node.findall("tracks/track")],
        "schemas": schemas,
        # Recording success never establishes any of these measurements.
        "joulesPerToken": None, "watts": None, "dramBytesPerToken": None,
        "observedComputePlacement": None,
    }
    if node.find("tracks/track[@name='Allocations']/details/detail[@name='Statistics']") is not None:
        query = f'/trace-toc/run[@number="{number}"]/tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]'
        stats = trace("export", "--input", str(path), "--xpath", query)
        if output:
            (output / "allocations.xml").write_text(stats)
        heap = ET.fromstring(stats).find(".//row[@category='All Heap Allocations']")
        if heap is not None:
            result["processHeap"] = {key: int(heap.get(key)) for key in
                                     ("count-total", "total-bytes", "persistent-bytes") if heap.get(key)}
    return result


def record(args):
    phone = select(inventory(), args.device)
    ready = phone["instruments"] and phone.get("available") and not phone.get("ignored")
    if not ready and not args.dry_run:
        raise ValueError("Physical iPhone is offline or unavailable to Instruments. No trace started.")
    flags, settings = options(args.profile, args.target)
    output = args.out.absolute()
    path = output / "run.trace"
    command = ["xcrun", "xctrace", "record", "--no-prompt", "--device", phone["identifier"],
               *flags, "--time-limit", f"{args.duration}s", "--output", str(path),
               "--recording-options", str(output / "options.json")]
    if args.launch_probe:
        if args.target != "VXProbe" or not 1 <= args.tokens <= 512:
            raise ValueError("Launch requires --target VXProbe and 1 to 512 benchmark tokens.")
        command += ["--launch", "--", TARGETS["VXProbe"], "--variants", args.launch_probe,
                    "--tokens", str(args.tokens)]
    else:
        command += ["--attach", "VX Probe" if args.target == "VXProbe" else args.target]
    print("Profiling changes timing and memory use. Use synthetic data. Keep traces private.", file=sys.stderr)
    if args.profile == "power":
        print("Record wirelessly, disconnected from chargers. Power impact is not joules.", file=sys.stderr)
    if args.profile in ("allocations", "vm", "leaks", "system", "counters") and args.duration > 120:
        print("Long detailed recordings can consume substantial memory and disk space.", file=sys.stderr)
    if args.dry_run:
        print(f"Preview only. Online in both tools: {bool(ready)}")
        print(shlex.join(command))
        print(json.dumps(settings, indent=2))
        return
    output.mkdir(parents=True, exist_ok=False)
    metadata = {
        "status": "started", "target": args.target, "profile": args.profile, "requestedSeconds": args.duration,
        "probeOrder": args.launch_probe, "probeTokens": args.tokens if args.launch_probe else None,
        "hardware": phone.get("modelCode"), "interface": phone.get("interface"),
        "xcode": run("xcodebuild", "-version").strip(),
        "scenario": args.scenario, "variant": args.variant, "reportedModelSHA256": args.model_sha256,
    }
    def save():
        (output / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n")
    save()
    try:
        (output / "options.json").write_text(json.dumps(settings, indent=2) + "\n")
        subprocess.run(command, check=True)
        info = describe(path, 1, output, phone, args.target)
        metadata["recorded"] = info
        if (info["durationSeconds"] or 0) < args.duration - min(1, args.duration * 0.05):
            raise ValueError("Trace ended early. Retain for diagnosis only.")
        metadata["status"] = "recorded-needs-inspection"
    except BaseException:
        metadata["status"] = "incomplete"
        raise
    finally:
        save()
    print(output / "manifest.json")


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("list", help="Show installed templates, instruments and physical iPhone availability.")
    capture = actions.add_parser("record", help="Attach to an already-running app or isolated probe.")
    capture.add_argument("--target", choices=TARGETS, default="Veloxity")
    capture.add_argument("--launch-probe", choices=["baseline","cow","backend","baseline,cow,backend","backend,cow,baseline"],
                         help="Launch the isolated test bundle with the selected order. No other app can be launched.")
    capture.add_argument("--tokens",type=int,default=32,help="Per-turn test length in the isolated probe.")
    capture.add_argument("--device", required=True, help="Exact physical iPhone UDID or unique name.")
    capture.add_argument("--duration", required=True, type=duration)
    capture.add_argument("--profile", choices=PROFILES, required=True)
    capture.add_argument("--out", type=Path, required=True, help="New local directory.")
    capture.add_argument("--scenario", help="Workload label only. Never provide chat text.")
    capture.add_argument("--variant", help="Build or experiment label.")
    capture.add_argument("--model-sha256", type=str.lower)
    capture.add_argument("--dry-run", action="store_true", help="Check template and print plan without attaching.")
    inspect = actions.add_parser("inspect", help="Summarize an existing local trace and optionally export one schema.")
    inspect.add_argument("path", type=Path)
    inspect.add_argument("--run", type=int, default=1)
    inspect.add_argument("--schema")
    inspect.add_argument("--export", type=Path)
    args = parser.parse_args()
    if args.action == "list":
        templates, instruments = available()
        for key, (template, extra) in PROFILES.items():
            ok = template in templates and set((*extra, "os_signpost")) <= instruments
            print(f"{key:12} {template:20} {', '.join(extra):20} {'installed' if ok else 'missing'}")
        for phone in inventory():
            ready = phone["instruments"] and phone.get("available") and not phone.get("ignored")
            print("online " if ready else "offline", phone["identifier"], phone["name"], phone["modelCode"])
    elif args.action == "record":
        if args.model_sha256 is not None and not re.fullmatch("[0-9a-f]{64}", args.model_sha256):
            parser.error("Model SHA256 must be 64 hex digits.")
        record(args)
    else:
        info = describe(args.path, args.run)
        print(json.dumps(info, indent=2))
        if args.schema is not None or args.export is not None:
            if not args.export or args.schema not in info["schemas"] or not re.fullmatch(r"[\w.-]+", args.schema):
                parser.error("Specify a schema present in this run and a new export path.")
            query = f'/trace-toc/run[@number="{args.run}"]/data/table[@schema="{args.schema}"]'
            export_file(args.path, query, args.export)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ET.ParseError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
