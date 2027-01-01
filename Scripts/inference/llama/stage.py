#!/usr/bin/env python3
"""Build a candidate in a new external directory. Never install or overwrite Vendor."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile

sys.dont_write_bytecode = True
from audit import HERE, PIN, ROOT, audit, check_archive, require, sha

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("archive", type=Path, help="Local codeload archive specified by pin.json")
parser.add_argument("output", type=Path, help="New directory outside the project")
parser.add_argument("--configure-only", action="store_true")
parser.add_argument("--jobs", type=int, default=4)
args = parser.parse_args()
require(1 <= args.jobs <= 32, "Expected between 1 and 32 jobs")
check_archive(args.archive)
output = args.output.resolve()
require(output != ROOT and ROOT not in output.parents, "Staging must be outside the project")
require(not output.exists(), "Staging path already exists")
output.mkdir(parents=True, exist_ok=False)
with tarfile.open(args.archive) as source:
    source.extractall(output, filter="data")
folder = output / ("llama.cpp-" + PIN["commit"])
patch = HERE / "ios.patch"
env = dict(os.environ, VX_COMMIT=PIN["commit"], VX_JOBS=str(args.jobs),
           VX_CONFIGURE_ONLY=str(int(args.configure_only)), GGML_METAL_EMBED_LIBRARY="ON",
           GIT_CEILING_DIRECTORIES=str(output))
subprocess.run(["git", "apply", "--check", patch], cwd=folder, env=env, check=True)
subprocess.run(["git", "apply", patch], cwd=folder, env=env, check=True)
subprocess.run(["bash", "build-xcframework.sh", "ios-device", "ios-sim"], cwd=folder, env=env, check=True)
report = {"pin": PIN["commit"], "archive": PIN["archive_sha256"], "patch": sha(patch.read_bytes()),
          "configure_only": args.configure_only,
          "toolchain": subprocess.check_output(["xcodebuild", "-version"], text=True).splitlines()}
for target, metal in (("build-ios-device", "ON"), ("build-ios-sim", "OFF")):
    cache = (folder / target / "CMakeCache.txt").read_text()
    actual = {line.split(":")[0]:line.split("=", 1)[1] for line in cache.splitlines()
              if "=" in line and not line.startswith(("#", "//"))}
    required = {"CMAKE_OSX_ARCHITECTURES":"arm64", "GGML_METAL":metal, "GGML_NATIVE":"OFF",
                "GGML_BUILD_COMMIT":PIN["commit"], "GGML_BLAS":"ON", "GGML_ACCELERATE":"ON",
                "LLAMA_BUILD_MTMD":"ON", "LLAMA_BUILD_COMMIT":PIN["commit"], "GGML_OPENMP":"OFF"}
    if metal == "ON":
        required["GGML_METAL_EMBED_LIBRARY"] = "ON"
    for key, value in required.items():
        require(actual.get(key) == value, f"{target} has unexpected {key}={actual.get(key)}")
    for name in ("src/llama-version.h", "ggml/src/ggml-version.h"):
        require(PIN["commit"] in (folder / target / name).read_text(), f"{target} missing revision in {name}")
    report[target] = required
if not args.configure_only:
    candidate = folder / "build-apple" / "llama.xcframework"
    report["audit"] = audit(candidate, staged=True)
    print(f"Audited candidate at {candidate}")
(output / "build.json").write_text(json.dumps(report, indent=2) + "\n")
