#!/usr/bin/env python3
"""Turns filter lists and the wall into what the app ships in Resources/Shield.

  python3 -I Scripts/Shield/build.py lists <folder with easylist.txt, easyprivacy.txt, fanboy-annoyance.txt>
  python3 -I Scripts/Shield/build.py wall <folder with one RIPEstat announced-prefixes JSON per AS, named 38365.json>

Lists come from https://easylist.to, prefixes from https://stat.ripe.net/data/announced-prefixes/data.json?resource=AS<n>.
The names and numbers that are refused live in Scripts/Shield/wall-rules.txt.
"""
import collections, ipaddress, json, pathlib, re, sys, zlib

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE.parent.parent / "Resources" / "Shield"
KINDS = {"script": "script", "image": "image", "stylesheet": "style-sheet", "font": "font", "media": "media",
         "xmlhttprequest": "fetch", "websocket": "websocket", "ping": "ping", "other": "other", "subdocument": "document"}
ALL = ["script", "image", "style-sheet", "font", "media", "fetch", "websocket", "ping", "other", "svg-document"]
QUIET = {"important", "~popup", "~document"}
HOST = re.compile(r"^[a-z0-9.-]+$")
MOST = 140_000  # WebKit takes 150,000 rules in one list.


def escape(text):
    return "".join("\\" + c if c in r".+?$()[]{}|\/" else c for c in text)


def pattern(rule):
    """WebKit knows no alternatives and no counted repeats, so each kind of anchor is written out."""
    whole = re.fullmatch(r"\|\|([a-z0-9.-]+)\^?", rule)
    if whole:
        return r"^[^:]+://+([^:/]+\.)?" + escape(whole[1]) + ("[:/]" if rule.endswith("^") else "")
    head = tail = ""
    if rule.startswith("||"):
        head, rule = r"^[^:]+://+([^:/]+\.)?", rule[2:]
    elif rule.startswith("|"):
        head, rule = "^", rule[1:]
    if rule.endswith("|"):
        tail, rule = "$", rule[:-1]
    rule = re.sub(r"\*+", "*", rule).strip("*") if not head else re.sub(r"\*+", "*", rule).rstrip("*")
    if rule.endswith("^") and not tail:
        rule, tail = rule[:-1], r"([^a-zA-Z0-9_.%-].*)?$"
    if len(rule) < 3 and not head:
        return None
    body = "".join(".*" if c == "*" else "[^a-zA-Z0-9_.%-]" if c == "^" else escape(c) for c in rule)
    return head + body + tail


def network(line):
    """One blocking rule or exception, or None when WebKit cannot say it."""
    allow = line.startswith("@@")
    line = line[2:] if allow else line
    if line.startswith("/") and re.search(r"/(\$|$)", line[1:]) and re.search(r"[\\()\[\]{}]", line):
        return None  # a regular expression
    rule, _, options = line.rpartition("$") if re.search(r"\$[a-z~]", line) else (line, "", "")
    trigger, kinds, never, page = {}, [], [], None
    for option in options.split(",") if options else []:
        name, _, value = option.partition("=")
        if name in QUIET: continue
        if name in KINDS: kinds.append(KINDS[name])
        elif name[1:] in KINDS and name[0] == "~": never.append(KINDS[name[1:]])
        elif name in ("third-party", "3p"): trigger["load-type"] = ["third-party"]
        elif name in ("~third-party", "1p"): trigger["load-type"] = ["first-party"]
        elif name == "match-case": trigger["url-filter-is-case-sensitive"] = True
        elif name == "domain":
            names = value.lower().split("|")
            yes = [n for n in names if not n.startswith("~") and HOST.match(n) and not n.endswith(".*")]
            no = [n[1:] for n in names if n.startswith("~") and HOST.match(n[1:])]
            if yes: trigger["if-domain"] = ["*" + n for n in yes]
            elif no and len(no) == len(names): trigger["unless-domain"] = ["*" + n for n in no]
            else: return None
        elif allow and name in ("generichide", "elemhide", "ghide", "ehide", "document"): page = name
        else: return None
    if page:
        host = re.match(r"\|\|([a-z0-9.-]+)", rule)
        return ("page", page, host[1]) if host and re.fullmatch(r"\|\|[a-z0-9.-]+\^?\|?", rule) else None
    rule = rule if "url-filter-is-case-sensitive" in trigger else rule.lower()
    if not rule.isascii(): return None
    url = pattern(rule) if rule.strip("*") else ".*"
    if url is None or url == ".*" and "if-domain" not in trigger: return None
    if kinds: trigger["resource-type"] = sorted(set(kinds))
    elif never: trigger["resource-type"] = [k for k in ALL + ["document"] if k not in never]
    return ("allow" if allow else "block", {"url-filter": url, **trigger})


BAD = re.compile(r":(-abp|has-text|matches-|upward|xpath|remove|style|min-text|watch|others|contains)|^\+js|\{")


def convert(texts):
    block, allow, skipped = [], [], 0
    generic, spared = [], collections.defaultdict(set)      # selector -> sites it must not touch
    single, forgiven = collections.defaultdict(list), collections.defaultdict(set)
    quiet = collections.defaultdict(set)
    lines = [l.strip() for t in texts for l in t.splitlines()]
    for line in lines:
        if not line or line[0] in "![" : continue
        hide = re.match(r"^([^#/|@]*)#(@?)#(.+)$", line)
        if hide:
            sites, but, rule = hide.groups()
            if BAD.search(rule) or not rule.isascii(): skipped += 1; continue
            names = [n for n in sites.lower().split(",") if n]
            yes = [n for n in names if n[0] != "~" and HOST.match(n) and not n.endswith(".*")]
            no = [n[1:] for n in names if n[0] == "~"]
            if but:
                if yes: spared[rule].update(yes)
                for n in yes: forgiven[n].add(rule)
            elif not names or (no and not yes): generic.append(rule); spared[rule].update(no)
            elif yes:
                for n in yes: single[n].append(rule)
            else: skipped += 1
            continue
        if re.search(r"#[@?$%]*#|#\?#|#\$#", line): skipped += 1; continue
        made = network(line)
        if made is None: skipped += 1
        elif made[0] == "page": quiet[made[1]].add(made[2])
        else: (allow if made[0] == "allow" else block).append(made[1])
    seen, rules, hiding = set(), [], []
    # Two lists. "ignore-previous-rules" reaches back through its own list only, so an exception for hiding never undoes blocking.
    def add(trigger, action, selector=None, hide=False):
        rule = {"trigger": trigger, "action": {"type": action, **({"selector": selector} if selector else {})}}
        key = json.dumps(rule, sort_keys=True)
        if key not in seen: seen.add(key); (hiding if hide else rules).append(rule)
    def sites(names): return ["*" + n for n in sorted(names)]
    for t in block: add(t, "block")
    for t in allow: add(t, "ignore-previous-rules")
    # An address someone opens is theirs to open. Only what a page brings along is blocked.
    add({"url-filter": ".*", "resource-type": ["document"], "load-context": ["top-frame"]}, "ignore-previous-rules")
    if quiet["document"]: add({"url-filter": ".*", "if-domain": sites(quiet["document"])}, "ignore-previous-rules")
    plain = sorted({s for s in generic if not spared[s]})
    for at in range(0, len(plain), 24): add({"url-filter": ".*"}, "css-display-none", ", ".join(plain[at:at + 24]), True)
    for s in sorted({s for s in generic if spared[s]}): add({"url-filter": ".*", "unless-domain": sites(spared[s])}, "css-display-none", s, True)
    hush = quiet["generichide"] | quiet["ghide"]
    if hush: add({"url-filter": ".*", "if-domain": sites(hush)}, "ignore-previous-rules", hide=True)
    shared = collections.defaultdict(list)
    for n, found in single.items():
        found = sorted(set(found) - forgiven[n])
        if found: shared[", ".join(found)].append(n)
    for s, names in shared.items(): add({"url-filter": ".*", "if-domain": sites(names)}, "css-display-none", s, True)
    hush = quiet["elemhide"] | quiet["ehide"]
    if hush: add({"url-filter": ".*", "if-domain": sites(hush)}, "ignore-previous-rules", hide=True)
    return rules, hiding, skipped


def lists(folder):
    OUT.mkdir(parents=True, exist_ok=True)
    versions = {}
    for name in ("easylist", "easyprivacy", "fanboy-annoyance"):
        text = (pathlib.Path(folder) / (name + ".txt")).read_text("utf-8")
        versions[name] = re.search(r"Version: (\d+)", text)[1]
        rules, hiding, skipped = convert([text])
        for part, rules in ((name, rules), (name + "-hide", hiding)):
            pack(part, rules)
        print(name, skipped, "lines left out")
    (OUT / "versions.json").write_text(json.dumps(versions, indent=1) + "\n")


def pack(name, rules):
    if not any(r["action"]["type"] != "ignore-previous-rules" for r in rules): return
    assert len(rules) < MOST, (name, len(rules))
    raw = json.dumps(rules, separators=(",", ":"), ensure_ascii=False).encode()
    packed = zlib.compressobj(9, zlib.DEFLATED, -15)
    data = packed.compress(raw) + packed.flush()
    (OUT / (name + ".rules")).write_bytes(data)
    print(name, len(rules), "rules,", len(raw) // 1024, "KB,", len(data) // 1024, "KB packed")


def wall(folder):
    OUT.mkdir(parents=True, exist_ok=True)
    exact, under, nets, silent = set(), set(), [], []
    for line in (HERE / "wall-rules.txt").read_text().splitlines():
        kind, _, value = line.split("#")[0].strip().partition(",")
        if kind == "DOMAIN": exact.add(value)
        elif kind == "DOMAIN-SUFFIX": under.add(value)
        elif kind == "IP-CIDR": nets.append(ipaddress.ip_network(value))
        elif kind == "IP-ASN":
            found = [ipaddress.ip_network(p["prefix"]) for p in json.loads((pathlib.Path(folder) / (value + ".json")).read_text())["data"]["prefixes"]]
            nets += found
            if not found: silent.append(value)
    covered = lambda n: any(".".join(n.split(".")[i:]) in under for i in range(1, n.count(".") + 1))
    under = {n for n in under if not covered(n)}
    exact = {n for n in exact if n not in under and not covered(n)}
    v4 = ipaddress.collapse_addresses(n for n in nets if n.version == 4)
    v6 = ipaddress.collapse_addresses(n for n in nets if n.version == 6)
    rows = ["=" + n for n in sorted(exact)] + ["." + n for n in sorted(under)] + [str(n) for n in [*v4, *v6]]
    (OUT / "wall.txt").write_text("\n".join(rows) + "\n")
    print(len(exact), "names,", len(under), "names with everything under them,", len(rows) - len(exact) - len(under), "networks; no networks announced by AS", ", ".join(silent))


if __name__ == "__main__":
    {"lists": lists, "wall": wall}[sys.argv[1]](sys.argv[2])
