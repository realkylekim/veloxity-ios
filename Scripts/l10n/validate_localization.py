#!/usr/bin/env python3
"""
Veloxity iOS Localization Quality Pipeline & CI Gate.

Validates:
1. All modular `.xcstrings` String Catalogs are valid v1.0 JSON with `sourceLanguage == "en"`.
2. 100% locale coverage across all 13 shipped locales (en + 12 targets) with non-empty values.
3. Strict format specifier parity (`%@`, `%lld`, `%1$@`, etc.) between English source and every target locale.
4. Cross-reference check: every `L10n.string/format/resource/markdown("key", table: .xxx)` in Swift resolves to an existing catalog key.
5. Legacy helper ban: fails if `BotProfile.text`, `studioCopyText`, `libraryText`, `dotCopy`, `albumText`, `depthText`, `tr(`, `NSLocalizedString`, or mechanical `Traditional-Simplified` transforms reappear.
6. Taiwan (`zh-Hant-TW`) terminology lint: flags forbidden Mainland terms in Taiwan catalog strings.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
LOC_DIR = ROOT / "Resources" / "Localization"

REQUIRED_LOCALES = [
    "en", "zh-Hant-TW", "zh-Hans", "ja", "ko",
    "fr", "de", "es", "it", "pt-BR", "nl",
    "ar", "he",
]

REQUIRED_TABLES = [
    "Common", "Chat", "Dots", "Checkpoints", "Voice",
    "Intelligence", "Health", "Vault", "Settings",
    "Errors", "Accessibility", "AppShortcuts", "Keyboard", "Personal", "Web", "StarMesh", "Computer", "Providers",
]

TABLE_CASE_MAP = {
    "common": "Common", "chat": "Chat", "dots": "Dots", "checkpoints": "Checkpoints",
    "voice": "Voice", "intelligence": "Intelligence", "health": "Health", "vault": "Vault",
    "settings": "Settings", "errors": "Errors", "accessibility": "Accessibility",
    "appShortcuts": "AppShortcuts", "keyboard": "Keyboard", "personal": "Personal", "web": "Web", "mesh": "StarMesh", "computer": "Computer", "providers": "Providers",
}

SPEC_PAT = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|f|@)")

FORBIDDEN_TW_TERMS = [
    "文件夹", "网络", "信息", "软件", "内存", "设置", "项目",
    "默认", "缓存", "登录", "退出登录", "导入", "导出", "屏幕",
    "视频", "音频", "隐私", "权限", "链接", "服务器", "客户端",
]

LEGACY_HELPER_PATTERNS = [
    ("BotProfile.text", re.compile(r"\bBotProfile\.text\b")),
    ("studioCopyText", re.compile(r"\bstudioCopyText\b")),
    ("libraryText", re.compile(r"\blibraryText\b")),
    ("dotCopy", re.compile(r"\bdotCopy\b")),
    ("albumText", re.compile(r"\balbumText\b")),
    ("depthText", re.compile(r"\bdepthText\b")),
    ("NSLocalizedString", re.compile(r"\bNSLocalizedString\b")),
    ("Traditional-Simplified", re.compile(r"Traditional-Simplified")),
    ("tr(", re.compile(r"(?<![A-Za-z0-9_.])\btr\(")),
]


def extract_unit_values(loc_obj: dict) -> list[str]:
    if "stringUnit" in loc_obj:
        return [loc_obj["stringUnit"].get("value", "")]
    if "variations" in loc_obj and "plural" in loc_obj["variations"]:
        return [
            v.get("stringUnit", {}).get("value", "")
            for v in loc_obj["variations"]["plural"].values()
        ]
    return []


def main() -> int:
    errors: list[str] = []
    warnings: list[str] = []
    loaded_keys: dict[str, set[str]] = {}
    total_keys = 0

    # 1-3. Validate all .xcstrings catalogs
    for table in REQUIRED_TABLES:
        path = LOC_DIR / f"{table}.xcstrings"
        if not path.exists():
            errors.append(f"Missing required String Catalog: {path.relative_to(ROOT)}")
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"Invalid JSON in {path.name}: {exc}")
            continue

        if data.get("sourceLanguage") != "en" or data.get("version") != "1.0":
            errors.append(f"{path.name}: expected sourceLanguage='en' and version='1.0'")

        strings = data.get("strings", {})
        loaded_keys[table] = set(strings.keys())
        total_keys += len(strings)

        for key, entry in strings.items():
            locs = entry.get("localizations", {})
            en_values = extract_unit_values(locs.get("en", {}))
            if not en_values or not en_values[0]:
                errors.append(f"{table}.{key}: missing English source stringUnit")
                continue
            src_specs = sorted(SPEC_PAT.findall(en_values[-1]))

            for lang in REQUIRED_LOCALES:
                if lang not in locs:
                    errors.append(f"{table}.{key}: missing locale '{lang}'")
                    continue
                vals = extract_unit_values(locs[lang])
                if not vals or any(v == "" for v in vals):
                    errors.append(f"{table}.{key} [{lang}]: empty localization value")
                    continue
                # Specifier parity check (compare 'other' plural or single unit)
                check_val = locs[lang].get("stringUnit", {}).get("value")
                if check_val is None and "variations" in locs[lang]:
                    check_val = locs[lang]["variations"]["plural"].get("other", {}).get("stringUnit", {}).get("value", "")
                if check_val is not None:
                    tgt_specs = sorted(SPEC_PAT.findall(check_val))
                    if tgt_specs != src_specs:
                        errors.append(
                            f"{table}.{key} [{lang}]: format specifier mismatch: expected {src_specs}, got {tgt_specs}"
                        )
                if lang == "zh-Hant-TW":
                    for v in vals:
                        for bad in FORBIDDEN_TW_TERMS:
                            if bad in v:
                                warnings.append(f"{table}.{key} [zh-Hant-TW]: non-Taiwan term '{bad}' in '{v}'")

    # 4. Ensure legacy .lproj directories are completely removed
    legacy_lprojs = list(LOC_DIR.glob("*.lproj"))
    if legacy_lprojs:
        errors.append(f"Legacy .lproj directories still exist: {[p.name for p in legacy_lprojs]}")

    # 5. Scan all Swift files for legacy helpers & unresolved keys
    call_pat = re.compile(r'L10n\.(string|format|resource|markdown)\(\s*"([^"]+)"\s*,\s*table:\s*\.(\w+)')
    referenced: dict[str, set[str]] = {t: set() for t in REQUIRED_TABLES}

    for swift in sorted(ROOT.rglob("*.swift")):
        if (
            "DerivedData" in swift.parts
            or "docs/verification" in str(swift)
            or "Core/Localization/" in str(swift)
        ):
            continue
        rel = str(swift.relative_to(ROOT))
        src = swift.read_text(encoding="utf-8", errors="ignore")

        if not rel.startswith("Tests/"):
            for name, pat in LEGACY_HELPER_PATTERNS:
                if pat.search(src):
                    errors.append(f"Legacy localization helper '{name}' found in {rel}")

        for m in call_pat.finditer(src):
            _, key, tbl_case = m.group(1), m.group(2), m.group(3)
            if "\\(" in key:  # Put together at run time.
                continue
            tbl = TABLE_CASE_MAP.get(tbl_case)
            if not tbl:
                errors.append(f"{rel}: unknown L10nTable '.{tbl_case}' for key '{key}'")
                continue
            referenced[tbl].add(key)
            if key not in loaded_keys.get(tbl, set()):
                errors.append(f"{rel}: unresolved key '{key}' in {tbl}.xcstrings")

    # Unused key info (excluding Common dynamic keys, Errors structured API codes, AppShortcuts)
    unused_count = 0
    for tbl in REQUIRED_TABLES:
        if tbl in ("Common", "Errors", "AppShortcuts"):
            continue
        unused = loaded_keys.get(tbl, set()) - referenced.get(tbl, set())
        unused_count += len(unused)

    print(f"Localization Quality Gate Summary:")
    print(f"  Catalogs verified : {len(loaded_keys)}/{len(REQUIRED_TABLES)}")
    print(f"  Locales verified  : {len(REQUIRED_LOCALES)} ({', '.join(REQUIRED_LOCALES)})")
    print(f"  Total keys checked: {total_keys} ({total_keys * len(REQUIRED_LOCALES)} localized string units)")
    print(f"  Unused static keys: {unused_count}")
    print(f"  Warnings          : {len(warnings)}")
    print(f"  Errors            : {len(errors)}")

    if warnings:
        for w in warnings[:15]:
            print(f"  [WARN] {w}")
    if errors:
        for e in errors[:30]:
            print(f"  [ERROR] {e}")
        return 1

    print("PASS: Localization Quality Gate succeeded with 0 errors.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
