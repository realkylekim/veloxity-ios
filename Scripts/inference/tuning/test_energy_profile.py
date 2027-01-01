"""Deterministic contract checks. All input vectors are synthetic and transient."""
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import energy_profile as ep


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def vectors(n=6, arms=("metal", "cpu")):
    s = dict(schema=1, target="Veloxity", physicalDevice=True, heldOut=True, digest=sha("unit-test"),
             hardware="iPhone999,999", os="unit-test-os", version="unit-test-version", coreArtifact=None,
             context=4096, batch=256, requestedMicrobatch=None, threads=4, gpuLayers=128,
             thermalStart=0, quantized=False, lowPowerMode=False, contention=[],
             baseline=arms[0], candidates=list(arms[1:]), expectedPairs=2*n, precision="F16",
             energySource="calibrated-joules", calibrationSHA256=sha("unit-test-calibration"),
             relativeUncertainty=.01)
    if set(arms) & ep.CORE:
        s["coreArtifact"] = sha("unit-test-manifest")
    study_hash = sha(json.dumps(s))
    rows, readings = [], {}
    for i in range(n):
        for cold in (False, True):
            pair = f"{i}-{cold}"
            for j, arm in enumerate(arms):
                sample = pair + arm
                core = arm in ep.CORE
                artifact = s["coreArtifact"] if core else None
                t = dict(context=4096, batch=256, gpuLayers=32 if arm == "metal" else 0, threads=2,
                         maxOutput=64, quantizeKeys=False, temperature=.7, topK=40, topP=.9, minP=.05,
                         repetition=1.08, seed=42)
                m = dict(requested=arm, backend=arm, system=s["os"], version=artifact or s["version"],
                         artifact=artifact, logicalBatch=256, microbatch=256, thermalChanges=[], concurrent=["llm"])
                seconds = 1.5 if j == 0 else 1
                run = dict(machine=s["hardware"], engine="Core ML" if core else "Metal" if arm == "metal" else "CPU",
                           tuning=t, measurement=m, context=4096, thermal="Nominal", thermalStart="Nominal",
                           coldStart=cold, truncated=False, peakBytes=1000, promptTokens=64, tokens=31,
                           speed=10 if j == 0 else 12, seconds=seconds, firstVisibleSeconds=seconds,
                           loadSeconds=.1 if cold else 0, elapsed=5 if j == 0 else 4)
                rows.append(dict(studySHA256=study_hash, digest=s["digest"], pair=pair, sample=sample,
                                 order=(j+i) % len(arms), lowPowerMode=False, promptDigest=sha(str(i)),
                                 qualityPassed=True, outputDigest=sha(str(100+i)), promptBytes=32+i, run=run))
                readings[sample] = (run["elapsed"], 10 if j == 0 else 6+j)
    return s, rows, readings, study_hash


def analyze(data):
    return ep.evaluate(data[0], ep.paired(*data))


class Tests(unittest.TestCase):
    def test_full_pipeline_and_swift_wire_keys(self):
        study, rows, readings, _ = vectors()
        with tempfile.TemporaryDirectory() as d:
            directory = Path(d)
            files = [directory / key for key in ("study", "runs", "meter")]
            files[0].write_text(json.dumps(study))
            files[1].write_text("".join(json.dumps(r)+"\n" for r in rows))
            files[2].write_text("sample,seconds,joules\n" + "".join(
                f"{k},{v[0]},{v[1]}\n" for k,v in readings.items()))
            report, profile = ep.build(*files)
        self.assertEqual(report["eligibleFrontier"], ["cpu"])
        self.assertEqual(set(profile), set(ep.KEYS) | {"promptMinBytes", "promptMaxBytes", "baseline", "candidates"})
        self.assertEqual(profile["promptMaxBytes"], 37)
        self.assertTrue(profile["candidates"][0]["measured"])
        self.assertEqual(profile["candidates"][0]["n"], 6)
        self.assertEqual(set(profile["baseline"]), set(ep.OBJECTIVES) | {
            "backend", "qualityPassed", "measured", "confidence", "n"})
        self.assertEqual(profile["baseline"]["confidence"], 1 - 2 / 64)
        self.assertNotIn("promptDigest", json.dumps(profile))

    def test_exact_tail_and_cluster_correction(self):
        self.assertEqual(ep.sign_p(7, 8), 9 / 256)
        self.assertIsNone(analyze(vectors(5))[1])
        data = vectors(12)
        for row in data[1]:
            row["promptDigest"] = sha("same")
        self.assertIsNone(analyze(data)[1])
        data = vectors(6, ("metal", "cpu", "coreML"))
        self.assertIsNone(analyze(data)[1])

    def test_pareto_and_core_artifact_gate(self):
        data = vectors(7, ("metal", "cpu", "neuralEngine"))
        report, profile = analyze(data)
        self.assertEqual(report["frontier"], ["cpu"])
        self.assertEqual(len(profile["candidates"]), 1)
        data[1][2]["run"]["measurement"]["artifact"] = sha("different")
        with self.assertRaises(ValueError):
            analyze(data)

    def test_order_unpaired_duplicates_and_missing_power(self):
        for what in ("order", "duplicate", "omit", "power", "extraPower"):
            data = vectors()
            _, rows, meter, _ = data
            if what == "order": rows[1]["order"] = rows[0]["order"]
            if what == "duplicate": rows.append(rows[0])
            if what == "omit": rows.pop()
            if what == "power": meter.clear()
            if what == "extraPower": meter["extra"] = (1, 1)
            with self.subTest(what=what), self.assertRaises(ValueError):
                analyze(data)

    def test_mismatch_is_fatal(self):
        s, rows, meter, key = vectors()
        for path, bad in [
            ("studySHA256", sha("stale")), ("outputDigest", sha("wrong")), ("qualityPassed", False),
            ("promptBytes", 900), ("lowPowerMode", True), ("run.thermalStart", "Fair"),
            ("run.machine", "arm64"), ("run.tuning.temperature", .1), ("run.tokens", 32),
            ("run.tuning.seed", -1), ("run.tuning.quantizeKeys", True), ("run.truncated", True),
            ("run.peakBytes", 0), ("run.loadSeconds", float("nan")), ("run.elapsed", 9),
            ("run.measurement.fallback", "memory"), ("run.measurement.system", "stale"),
            ("run.measurement.version", "stale"), ("run.measurement.concurrent", ["companion"]),
            ("run.measurement.joules", 2000)]:
            copy = deepcopy(rows)
            target = copy[1]
            *parents, keyname = path.split(".")
            for field in parents:
                target = target[field]
            target[keyname] = bad
            with self.subTest(path=path), self.assertRaises(ValueError):
                analyze((s, copy, meter, key))

    def test_scope_and_calibration(self):
        for key, bad in [("target", "VXProbe"), ("physicalDevice", False), ("hardware", "arm64"),
                         ("heldOut", False), ("version", "unknown/vx3"), ("thermalStart", 2),
                         ("batch", 12), ("requestedMicrobatch", 512), ("quantized", 1),
                         ("candidates", ["automatic"]), ("energySource", "power-impact"),
                         ("relativeUncertainty", 0), ("calibrationSHA256", "")]:
            study = vectors()[0]
            study[key] = bad
            with self.subTest(key=key), self.assertRaises(ValueError):
                ep.validate_study(study)

    def test_regressions_never_activate(self):
        for key, value in [("seconds", 1.6), ("firstVisibleSeconds", 2), ("speed", 9), ("thermal", "Fair"),
                           ("peakBytes", 1001)]:
            data = vectors()
            for row in data[1]:
                if row["run"]["measurement"]["backend"] == "cpu":
                    row["run"][key] = value
                    if key == "seconds":
                        row["run"]["firstVisibleSeconds"] = value
            with self.subTest(key=key):
                self.assertIsNone(analyze(data)[1])

    def test_meter_uncertainty_and_thresholds(self):
        for joules, allowed in [(9.5, False), (9.45, False), (9.2, True), (7.99, False), (7, True)]:
            data = vectors()
            for k, (duration, _) in data[2].items():
                if k.endswith("cpu"):
                    data[2][k] = duration, joules
            with self.subTest(joules=joules):
                self.assertEqual(analyze(data)[1] is not None, allowed)

    def test_watts_integrates_trapezoids_and_rejects_gaps(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "power.csv"
            study = {"energySource": "calibrated-watts"}
            lines = ["sample,seconds,watts"] + [f"trial,{i/20},{1+i/20}" for i in range(21)]
            path.write_text("\n".join(lines))
            self.assertAlmostEqual(ep.meter(path, study)["trial"][1], 1.5)
            del lines[7]
            path.write_text("\n".join(lines))
            with self.assertRaises(ValueError):
                ep.meter(path, study)

    def test_json_duplicates_and_nonfinite(self):
        for value in ('{"a":1,"a":2}', '[NaN]', '[Infinity]'):
            with self.assertRaises(ValueError):
                ep.decode(value)


if __name__ == "__main__":
    unittest.main()
