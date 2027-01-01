"""Compare a packaged decoder to its independent Hugging Face FP32 reference."""
import argparse
import hashlib
import json
import math
import platform
from pathlib import Path
from collections import Counter
import time

import coremltools as ct
import numpy as np
import torch
from tokenizers import Tokenizer
from transformers import AutoModelForCausalLM

CASES = {
    "english": ("What is the capital of France?", "The capital of France is Paris."),
    "chinese": ("請用繁體中文介紹月球。", "月球是地球唯一的天然衛星。"),
    "code": ("Complete the Python function.\ndef square(x):", "\n    return x * x\n"),
    "tool": ('Call weather(city) for Taipei. Return JSON only.', '{"name":"weather","arguments":{"city":"Taipei"}}'),
    "thinking": ("Find the sum of 19 and 23.", "<think>19 + 23 = 42</think>\n42"),
}
UNITS = {"cpu": ct.ComputeUnit.CPU_ONLY, "all": ct.ComputeUnit.ALL,
         "gpu": ct.ComputeUnit.CPU_AND_GPU, "ane": ct.ComputeUnit.CPU_AND_NE}


def sha(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def score(ref, actual, target):
    actual = torch.from_numpy(actual)
    if ref.shape != actual.shape or not torch.isfinite(actual).all() or not torch.isfinite(ref).all():
        raise ValueError("Non-finite or mismatched logits")
    a = ref.double().log_softmax(0)
    b = actual.double().log_softmax(0)
    overlap = len(set(a.topk(5).indices.tolist()).intersection(b.topk(5).indices.tolist()))
    return {"mae": (ref - actual).abs().mean().item(), "max_abs": (ref - actual).abs().max().item(),
            "kl": torch.dot(a.exp(), a - b).item(), "top5_overlap": overlap / 5,
            "top1_match": int(a.argmax() == b.argmax()), "ref_nll": -a[target].item(), "ml_nll": -b[target].item()}


def summary(rows):
    average = {k: sum(x[k] for x in rows) / len(rows) for k in rows[0]}
    average["max_abs"] = max(x["max_abs"] for x in rows)
    for engine in ("ref", "ml"):
        average[f"{engine}_ppl"] = math.exp(average.pop(f"{engine}_nll"))
    return {"evaluated_tokens": len(rows), **average}


class Predictor:
    def __init__(self, model, batch):
        self.model = model
        self.batch = batch
        self.state = model.make_state()
        self.position = 0

    def run(self, ids):
        for offset in range(0, len(ids), self.batch):
            tokens = ids[offset:offset + self.batch]
            q = len(tokens)
            k = self.position + q
            mask = np.triu(np.full((1, 1, q, k), -65504, dtype=np.float16), k - q + 1)
            y = self.model.predict({"inputIds": np.asarray([tokens], np.int32), "causalMask": mask}, state=self.state)
            self.position = k
        return y["logits"].reshape(-1)


@torch.inference_mode()
def compare(args):
    manifest = json.loads((args.artifact / "manifest.json").read_text())
    for parent, files in ((args.source, manifest["source"]), (args.artifact, manifest["files"])):
        for name, expected in files.items():
            path = (parent / name).resolve()
            if not path.is_relative_to(parent.resolve()) or sha(path) != expected:
                raise ValueError(f"Checksum mismatch {name}")
    reference = AutoModelForCausalLM.from_pretrained(
        args.source, local_files_only=True, use_safetensors=True, trust_remote_code=False, dtype=torch.float32
    ).eval()
    tokenizer = Tokenizer.from_file(str(args.source / "tokenizer.json"))
    model = ct.models.MLModel(str(args.artifact / "Decoder.mlpackage"), compute_units=UNITS[args.units])
    graph = model.get_spec().mlProgram.functions["main"]
    ops = Counter(op.type for block in graph.block_specializations.values() for op in block.operations)
    if ops["write_state"] != manifest["layers"] * 2 or ops["softmax"] != manifest["layers"] or ops["scaled_dot_product_attention"] != 0:
        raise ValueError("Unexpected KV or attention lowering")
    report = {"model_sha": sha(args.artifact / "manifest.json"), "os": platform.platform(),
              "requested": args.units, "observed_placement": None, "coremltools": ct.__version__, "torch": torch.__version__,
              "state_writes": ops["write_state"], "softmax": ops["softmax"], "sdpa": ops["scaled_dot_product_attention"], "cases": {}}
    batch = manifest["batch"]
    rows = []
    encode = lambda text: tokenizer.encode(text, add_special_tokens=False).ids
    for name, (question, answer) in CASES.items():
        # Identical pre-tokenized inputs for both paths. ChatML delimiters are literals for non-ChatML models.
        prompt = encode(f"<|im_start|>user\n{question}<|im_end|>\n<|im_start|>assistant\n")
        tail = encode(answer)
        ref = reference(torch.tensor([prompt + tail[:-1]]), use_cache=False).logits[0, -len(tail):]
        live = Predictor(model, batch)
        case = []
        scores = live.run(prompt)
        for i, expected in enumerate(tail):
            if i:
                scores = live.run([tail[i-1]])
            case.append(score(ref[i], scores, expected))
        rows.extend(case)
        live.position = len(prompt) // 2
        restored = live.run(prompt[live.position:])
        rollback_error = np.abs(restored - Predictor(model, batch).run(prompt)).max()
        live = Predictor(model, batch)
        greedy = []
        ml_tokens = []
        for i in range(args.steps):
            y = live.run(prompt if i == 0 else ml_tokens[-1:])
            logits = reference(torch.tensor([prompt + greedy]), use_cache=False, logits_to_keep=1).logits[0, -1]
            ml_tokens.append(int(y.argmax()))
            greedy.append(int(logits.argmax()))
        common = next((i for i in range(args.steps) if greedy[i] != ml_tokens[i]), args.steps)
        report["cases"][name] = {**summary(case), "rollback_max_abs": float(rollback_error),
            "greedy_prefix": common, "greedy_steps": args.steps, "ml_greedy": ml_tokens, "ref_greedy": greedy}
        del live
    report["teacher_forced"] = summary(rows)
    if args.long:
        length = min(args.long, manifest["context"])
        if length < 2:
            raise ValueError("Long sequence must contain >= 2 tokens")
        base = encode("Veloxity 測試 0123456789, function(x) { return 2 * x }\n")
        ids = (base * (1 + length // len(base)))[:length]
        live = Predictor(model, batch)
        cache = None
        positions = {}
        checkpoints = sorted({min(length, x) for x in (512, 2048, 4096, length)})
        for end in checkpoints:
            start = live.position
            y = live.run(ids[start:end])
            for offset in range(start, end, 256):
                chunk = torch.tensor([ids[offset:min(end, offset + 256)]])
                out = reference(chunk, use_cache=True, past_key_values=cache, logits_to_keep=1)
                cache = out.past_key_values
            positions[str(end)] = score(out.logits[0, -1], y, base[end % len(base)])
        report["long_context"] = positions
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("artifact", type=Path)
    parser.add_argument("--units", choices=UNITS, default="cpu")
    parser.add_argument("--steps", type=int, default=12)
    parser.add_argument("--long", type=int, default=0, help="Validate through this many context positions")
    parser.add_argument("--report", type=Path)
    parser.add_argument("--max-mean-kl", type=float)
    parser.add_argument("--min-top1", type=float)
    args = parser.parse_args()
    torch.set_num_threads(4)
    started = time.monotonic()
    report = compare(args)
    report["validation_seconds"] = time.monotonic() - started
    encoded = json.dumps(report, indent=2, allow_nan=False)
    if args.report:
        args.report.write_text(encoded + "\n")
    print(encoded)
    avg = report["teacher_forced"]
    if ((args.max_mean_kl is not None and avg["kl"] > args.max_mean_kl)
            or (args.min_top1 is not None and avg["top1_match"] < args.min_top1)):
        raise SystemExit("Numerical acceptance threshold exceeded")
