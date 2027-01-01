#!/usr/bin/env python3
"""Offline, read-only checks of the vendored framework or a staged replacement."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
VENDOR = ROOT / "Vendor" / "llama.xcframework"
PIN = json.loads((HERE / "pin.json").read_text())
RECORDS = (
    "llama_model_params", "llama_context_params", "llama_sampler_i",
    "llama_token_data", "llama_token_data_array", "llama_sampler_chain_params",
    "llama_chat_message", "llama_model_tensor_buft_override", "llama_logit_bias",
    "gguf_init_params", "mtmd_context_params", "mtmd_input_text",
)
METAL_MARKERS = (
    b"GGML_METAL_EMBED_LIBRARY", b"kernel_argmax_part_f32", b"kernel_argmax_final_f32",
    b"kernel_rms_norm_mul_add_f32", b"kernel_flash_attn_ext_vec_reduce",
    b"kernel_mul_mv_mma", b"kernel_mul_mm", b"kernel_rope_neox",
    b"ggml_backend_fusion_get", b"ggml_backend_fusion_stats_get",
    b"kernel_soft_max", b"kernel_argsort_merge", b"GGML_METAL_FUSION_DEBUG",
)


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def run(*args):
    return subprocess.check_output(["xcrun", *args], text=True)


def uuid(path):
    result = run("dwarfdump", "--uuid", path).split()
    require(result[2] == "(arm64)" and result.count("UUID:") == 1, f"Expected one arm64 binary in {path}")
    return result[1]


def check_archive(archive):
    require(sha(archive.read_bytes()) == PIN["archive_sha256"], "Source archive digest mismatch")
    folder = "llama.cpp-" + PIN["commit"]
    with tarfile.open(archive) as src:
        for name, expected in PIN["headers"].items():
            parent = "include" if name == "llama.h" else "tools/mtmd" if name.startswith("mtmd") else "ggml/include"
            header = src.extractfile(f"{folder}/{parent}/{name}").read()
            require(sha(header) == expected, f"Source header mismatch for {name}")


def symbols_used():
    # Include bare references passed as callbacks as well as direct calls.
    names = set()
    for folder in ["Intelligence", "Tests/ChatTests"]:
        for source in (ROOT / folder).rglob("*.swift"):
            text = source.read_text()
            if "import llama" in text:
                # Strings contain names queried via the optional ggml registry.
                text = re.sub(r'"[^"\n]*"|//[^\n]*', "", text)
                names.update(re.findall(r"\b(?:llama|mtmd|ggml|gguf)_\w+\b", text))
    return names - set(RECORDS) - {"llama_sampler", "ggml_backend_sched_eval_callback", "ggml_type", "llama_token", "llama_seq_id", "llama_pos"}


def dwarf_checks(dsym):
    # Compare by-value public layouts to the linked image's UUID-matched DWARF.
    text = run("dwarfdump", "--show-children", *("--name=" + key for key in RECORDS), dsym)
    checks = {}
    for block in text.split("DW_TAG_structure_type")[1:]:
        name = re.search(r'DW_AT_name\s+\("([^"]+)"\)', block)
        size = re.search(r'DW_AT_byte_size\s+\((0x\w+)\)', block)
        if not name or not size or name[1] not in RECORDS:
            continue
        record = name[1]
        checks[f"sizeof(struct {record})"] = int(size[1], 16)
        for field in block.split("DW_TAG_member")[1:]:
            key = re.search(r'DW_AT_name\s+\("(\w+)"\)', field)
            offset = re.search(r'DW_AT_data_member_location\s+\((0x\w+)\)', field)
            if key and offset:
                expr = f"offsetof(struct {record}, {key[1]})"
                value = int(offset[1], 16)
                require(checks.setdefault(expr, value) == value, f"DWARF layout conflict in {record}")
    for key in ("llama_context_params", "llama_model_params", "llama_sampler_i"):
        require(f"sizeof(struct {key})" in checks, f"Missing layout for {key}")
    return checks


def link_probe(folder, simulator, names, checks):
    sdk = "iphonesimulator" if simulator else "iphoneos"
    target = "arm64-apple-ios18.0" + ("-simulator" if simulator else "")
    with tempfile.TemporaryDirectory(prefix="vx-llama-abi-") as tmp:
        source = Path(tmp) / "probe.c"
        includes = "".join(f"#include <llama/{name}>\n" for name in PIN["headers"])
        layout = "".join(f'_Static_assert({key} == {value}, "{key}");\n' for key, value in checks.items())
        refs = ",\n".join(f"  (void (*)(void)) &{name}" for name in sorted(names))
        source.write_text(includes + layout + "void (*volatile refs[])(void) = {\n" + refs +
                          "\n};\nint main(void) { return refs[0] == 0; }\n")
        run("--sdk", sdk, "clang", "-target", target, "-std=c11", "-F", folder, source,
            "-framework", "llama", "-o", Path(tmp) / "probe")
        linked = {s[1:] for s in run("nm", "-uj", Path(tmp) / "probe").splitlines()}
        require(names <= linked, f"Linker omitted {sorted(names - linked)}")


def audit(root, staged=False):
    records = plistlib.loads((root / "Info.plist").read_bytes())["AvailableLibraries"]
    require(len(records) == 2 and {r["LibraryIdentifier"] for r in records} == PIN["slices"].keys(),
            "Expected one arm64 iOS and one arm64 simulator library")
    names = symbols_used()
    require("llama_process" in names and "mtmd_helper_eval_chunks" in names, "Runtime source scan incomplete")
    device = root / "ios-arm64"
    dsym, = (device / "dSYMs").glob("*.dSYM")
    require(uuid(dsym) == uuid(device / "llama.framework/llama"), "Device dSYM UUID mismatch")
    layouts = dwarf_checks(dsym)
    result = {"source_pin": PIN["commit"], "layout_checks": len(layouts), "swift_references": len(names)}
    for row in records:
        slice_id = row["LibraryIdentifier"]
        simulator = slice_id.endswith("-simulator")
        require(row["SupportedArchitectures"] == ["arm64"] and row["SupportedPlatform"] == "ios"
                and row.get("SupportedPlatformVariant") == ("simulator" if simulator else None)
                and row["LibraryPath"] == "llama.framework", f"Unexpected Info.plist entry for {slice_id}")
        folder = root / slice_id
        framework = folder / "llama.framework"
        require({file.name: sha(file.read_bytes()) for file in (framework / "Headers").glob("*.h")} == PIN["headers"],
                f"{slice_id} public header mismatch")
        require(sha((framework / "Modules/module.modulemap").read_bytes()) == PIN["module_sha256"],
                f"{slice_id} module map mismatch")
        binary = framework / "llama"
        image = binary.read_bytes()
        expected = PIN["slices"][slice_id]
        if not staged:
            require(sha(image) == expected["sha256"] and uuid(binary) == expected["uuid"], f"{slice_id} image drift")
        exports = set(run("nm", "-gUj", binary).splitlines())
        api = sorted(x for x in exports if re.fullmatch(r"_(llama|mtmd)_\w+", x))
        require(sha("\n".join(api).encode()) == expected["llama_mtmd_exports_sha256"], f"{slice_id} exported C API drift")
        absent = [name for name in names if "_" + name not in exports]
        require(not absent, f"{slice_id} missing exports {sorted(absent)}")
        require("_ggml_backend_blas_init" in exports and "_ggml_backend_cpu_init" in exports, "Missing CPU/BLAS backend")
        require(("_ggml_backend_metal_init" in exports) == (not simulator), f"{slice_id} unexpected Metal backend")
        if not simulator:
            for marker in METAL_MARKERS:
                require(marker in image, f"Metal source/dispatch marker missing {marker!r}")
        version = PIN["commit"][:9].encode() in image
        require(version or (simulator and not staged), f"{slice_id} source revision marker absent")
        checks = layouts
        if simulator and (folder / "dSYMs").is_dir():
            symbols, = (folder / "dSYMs").glob("*.dSYM")
            require(uuid(symbols) == uuid(binary), "Simulator dSYM UUID mismatch")
            checks = dwarf_checks(symbols)
        link_probe(folder, simulator, names, checks)
        result[slice_id] = {"sha256": sha(image), "uuid": uuid(binary), "metal": not simulator,
                            "revision_marker": version, "llama_mtmd_exports": len(api),
                            "matching_dsym": (folder / "dSYMs").is_dir(), "linked": True}
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Also verify the pinned source archive and packaged headers")
    parser.add_argument("--candidate", type=Path, help="Audit a staged rebuild with different binary UUIDs")
    options = parser.parse_args()
    if options.archive:
        check_archive(options.archive)
    print(json.dumps(audit(options.candidate or VENDOR, staged=options.candidate is not None), indent=2))
