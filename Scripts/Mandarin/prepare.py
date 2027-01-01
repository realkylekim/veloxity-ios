#!/usr/bin/env python3
"""Prepare immutable Taiwanese Mandarin resources before the iOS build.

The iOS app never invokes Python or fetches these assets. Run --fetch once on
a connected build host, or use --model /path/to/g2pw_int8.onnx offline. Run
--verify against the finished app's Mandarin folder to check the packaged set.
The lexicon is tracked. Rebuild with --rebuild-lexicon, optionally specifying
--source-dir pointing at the pinned McBopomofo checkout's Source/Data directory.
"""
import argparse
from collections import defaultdict
import hashlib
import math
from pathlib import Path
import re
import tempfile
from urllib.request import urlopen

BUNDLE = Path(__file__).resolve().parents[2] / "Vendor" / "Mandarin"
MC_COMMIT = "77dd797f7b33fcc4ec5e2c0b007f1d200f5d51ba"
MC_URL = f"https://raw.githubusercontent.com/openvanilla/McBopomofo/{MC_COMMIT}/Source/Data/"
MC_SOURCES = {
    "BPMFBase.txt": "0acea11158afb2d4bf6e81729b427c3807c377c9656f6438221ac510ccae29bd",
    "BPMFMappings.txt": "2ea24ccca4c425b8a9e8002ce6cf076d6c0ddb77a3c7e63793df28725a1378ab",
    "phrase.occ": "49c21712500f63bbf742bc745fa5c40da36fdd8e8f95a2351bfe03c4e76928fc",
    "exclusion.txt": "d0d72eb220d31d5800658de8d788a9e2531b504e9f05ffe633fb11d43d217a3d",
    "heterophony1.list": "dd56ab4cdfc2980dcb239d3a1bf20d0017cffe49276bf06b4fd33d696942fcd5",
    "heterophony2.list": "164e7ed74d9cfbcf68f024c94d62b19fae7ae9a99665584f387b03a6bb852a53",
    "heterophony3.list": "8be3f37fe419744c3792df1bdfc67a0abdb215dbbb759c92204d4f8d68a32cd9",
}
TABLES = {
    "NOTICE.txt": "0a2c0c53bebf2921b0315c0bce254fb255a1412611255f7250ff9c2a910f5d69",
    "vocab.txt": "45bbac6b341c319adc98a532532882e91a9cefc0329aa57bac9ae761c27b291c",
    "POLYPHONIC_CHARS.txt": "b63cd02d842dbaea32ca55b3fbbdef986a617854967cc2fb9ec1f2126715b747",
    "MONOPHONIC_CHARS.txt": "e46c9190330e95757573159eef921a577849426728e72c0e6a427f9e4c00b31e",
    "LICENSE-Apache-2.0.txt": "43070e2d4e532684de521b885f385d0841030efa2b1a20bafb76133a5e1379c1",
    "LICENSE-McBopomofo.txt": "72ed32193b0c629def66df63791b2fb125946b593a3251380e6b949488f47b72",
    "mcbopomofo.tsv": "b92f09f3fe8f90f3a7c45ee2c5a9ceb2f238dcbbcbcb6798f4be78bf1c9ca734",
}
MODEL = "g2pw_int8.onnx"
MODEL_SIZE = 159708997
MODEL_SHA256 = "17336326863533531945c17b6085806b74cf7b9f302b896613e99cbe89266d9b"
MODEL_URL = ("https://huggingface.co/Luigi/PrimeTTS/resolve/"
             "7c47a46121d7006b2fc3cf7c49349fe5a86a9c5d/g2pw_int8/" + MODEL)
HAN = re.compile(r"[〇㐀-䶿一-鿿豈-﫿\U00020000-\U0002EE5F\U00030000-\U000323AF]+")
SYLLABLE = re.compile(r"[ㄅ-ㄩ]{1,3}[ˊˇˋ˙]?")


def verify(path, expected):
    digest = hashlib.sha256()
    with path.open("rb") as src:
        for chunk in iter(lambda: src.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch for {path.name}, got {digest.hexdigest()}")


def copy_verified(source, dest, expected, limit):
    """Keep the previous file intact on network errors and bad or partial data."""
    with tempfile.TemporaryDirectory(dir=dest.parent) as temp:
        staged = Path(temp) / dest.name
        with staged.open("wb") as out:
            while chunk := source.read(1024 * 1024):
                if out.tell() + len(chunk) > limit:
                    raise ValueError(f"{dest.name} exceeds expected size")
                out.write(chunk)
        verify(staged, expected)
        staged.replace(dest)


def rows(path):
    with path.open(encoding="utf-8") as src:
        for line in src:
            if line.strip() and not line.startswith("#"):
                yield line.split()


def compile_lexicon(source, output):
    """McBopomofo frequency_builder length prior and heterophony penalties.

    Keep text-to-reading rows only. Preserve editing order for equally likely
    readings of one word. Every token has exactly one syllable per Han scalar.
    """
    counts = {word: int(n) for word, n in rows(source / "phrase.occ")}
    for word, longer in rows(source / "exclusion.txt"):
        if word in longer and word in counts:
            counts[word] -= counts.get(longer, 0)
    norm = math.fsum(2.7 ** (len(word) - 1) * n for word, n in counts.items())
    ranks = [set(tuple(row) for row in rows(source / f"heterophony{rank}.list"))
             for rank in (1, 2, 3)]
    preferred = {word for word, _ in ranks[0]}
    readings = defaultdict(dict)
    for filename in ("BPMFBase.txt", "BPMFMappings.txt"):
        for word, *parts in rows(source / filename):
            if not HAN.fullmatch(word):
                continue
            if filename == "BPMFBase.txt":
                parts = parts[:1]
            if len(parts) != len(word) or not all(SYLLABLE.fullmatch(x) for x in parts):
                raise ValueError(f"Unaligned reading for {word} in {filename}")
            score = math.log10(2.7 ** (len(word) - 1) * max(0.5, counts.get(word, 0)) / norm)
            if word in preferred:
                pair = (word, parts[0])
                rank = next((i for i, entries in enumerate(ranks) if pair in entries), None)
                if rank is None:
                    score = min(score, -6.8)
                elif rank:
                    score = min(score, max(-6.8, score - rank * math.log(2)))
            reading = " ".join("˙" + p[:-1] if p.endswith("˙") else p for p in parts)
            readings[word][reading] = score
    with output.open("wb") as dest:
        for word in sorted(readings, key=str.encode):
            for reading, score in sorted(readings[word].items(), key=lambda r: -r[1]):
                dest.write(f"{word}\t{reading}\t{score:.8f}\n".encode())
    print(f"{len(readings):,} Han words, {sum(map(len, readings.values())):,} readings")


def rebuild_lexicon(bundle, source):
    with tempfile.TemporaryDirectory(dir=bundle.parent) as temp:
        staged = Path(temp)
        for name, expected in MC_SOURCES.items():
            if source is None:
                with urlopen(MC_URL + name, timeout=45) as response:
                    copy_verified(response, staged / name, expected, 8 * 1024 * 1024)
            else:
                verify(source / name, expected)
        output = staged / "mcbopomofo.tsv"
        compile_lexicon(source or staged, output)
        verify(output, TABLES[output.name])
        output.replace(bundle / output.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--verify", action="store_true", help="check all files, including the ONNX model")
    action.add_argument("--verify-tables", action="store_true", help="check the text resources only")
    action.add_argument("--fetch", action="store_true", help="download the pinned INT8 ONNX if absent")
    action.add_argument("--model", type=Path, help="install a local copy of the pinned INT8 ONNX")
    action.add_argument("--rebuild-lexicon", action="store_true", help="regenerate the pinned Taiwanese lexicon")
    parser.add_argument("--source-dir", type=Path, help="local McBopomofo Source/Data for --rebuild-lexicon")
    parser.add_argument("--bundle", type=Path, default=BUNDLE, help="Mandarin resource folder")
    args = parser.parse_args()
    if args.source_dir and not args.rebuild_lexicon:
        parser.error("--source-dir requires --rebuild-lexicon")
    if args.rebuild_lexicon:
        rebuild_lexicon(args.bundle, args.source_dir)
    for name, digest in TABLES.items():
        verify(args.bundle / name, digest)
    if args.verify_tables or args.rebuild_lexicon:
        print("Mandarin tables verified. Model was not checked.")
        return
    model = args.bundle / MODEL
    if args.model:
        with args.model.open("rb") as src:
            copy_verified(src, model, MODEL_SHA256, MODEL_SIZE)
    elif args.fetch and not model.exists():
        with urlopen(MODEL_URL, timeout=120) as response:
            copy_verified(response, model, MODEL_SHA256, MODEL_SIZE)
    if not model.is_file():
        parser.error(f"Missing {model}. Prepare with --fetch or --model PATH before building.")
    verify(model, MODEL_SHA256)
    print(f"Mandarin resources verified in {args.bundle}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as error:
        raise SystemExit(f"Mandarin preparation failed. {error}")
