#!/usr/bin/env python3
"""Compiles the keyboard's lexicons into flat files that are memory mapped.

    python3 -I Scripts/Keyboard/build.py <sources> Resources/Keyboard

<sources> holds unihan/x/*.txt, mozc/*, aosp/*.txt and opencc/*.txt. The Mandarin
lexicon comes from Vendor/Mandarin. See Resources/Keyboard/NOTICE.txt.

One file is a sorted table of keys. A key is a run of units (letters, kana or
syllables) and owns some entries. Every search narrows a range of keys one unit
at a time, so a lookup touches a few pages and allocates nothing.
"""
import array, collections, glob, os, struct, sys, unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC, OUT = sys.argv[1], sys.argv[2]
OFFENSIVE, SAME = 1, 2

def write(name, table, wide=False, columns=(), aux=b""):
    """table: {key tuple of ints: [(text, cost, a, b, flags)]}"""
    keys = sorted(table)
    offsets, units, starts = array.array("I", [0]), array.array("H" if wide else "B"), array.array("I", [0])
    entries, text, places = bytearray(), bytearray(), {}
    count = 0
    for key in keys:
        units.extend(key); offsets.append(len(units))
        for word, cost, a, b, flags in sorted(table[key], key=lambda e: e[1]):
            raw = word.encode()
            if flags & SAME: at = 0
            else:
                at = places.get(raw)
                if at is None: at = places[raw] = len(text); text += raw
            entries += struct.pack("<IBBhHH", at, min(255, len(raw)), flags, max(-32768, min(32767, int(cost))), a, b)
            count += 1
        starts.append(count)
    spelling = bytearray()
    for column in columns: spelling += ("\n".join(column)).encode() + b"\0"
    head = struct.pack("<4s11I", b"VXK1", 2 if wide else 1, len(keys), len(units), count, len(text), len(columns), len(spelling), len(aux), 0, 0, 0)
    with open(os.path.join(OUT, name + ".vxk"), "wb") as f:
        def section(data):
            f.write(data); f.write(b"\0" * (-f.tell() % 4))
        section(head)
        for part in (offsets.tobytes(), units.tobytes(), starts.tobytes(), bytes(entries), bytes(text), bytes(spelling), aux): section(part)
        size = f.tell()
    print(f"{name:10} {len(keys):8} keys {count:8} entries {size / 1e6:6.1f} MB")

# ---- Mandarin
INITIAL = dict(zip("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙ", "b p m f d t n l g k h j q x zh ch sh r z c s".split()))
FINAL = {"ㄚ":"a","ㄛ":"o","ㄜ":"e","ㄝ":"e","ㄞ":"ai","ㄟ":"ei","ㄠ":"ao","ㄡ":"ou","ㄢ":"an","ㄣ":"en","ㄤ":"ang","ㄥ":"eng","ㄦ":"er",
 "ㄧ":"i","ㄧㄚ":"ia","ㄧㄛ":"io","ㄧㄝ":"ie","ㄧㄞ":"iai","ㄧㄠ":"iao","ㄧㄡ":"iu","ㄧㄢ":"ian","ㄧㄣ":"in","ㄧㄤ":"iang","ㄧㄥ":"ing",
 "ㄨ":"u","ㄨㄚ":"ua","ㄨㄛ":"uo","ㄨㄞ":"uai","ㄨㄟ":"ui","ㄨㄢ":"uan","ㄨㄣ":"un","ㄨㄤ":"uang","ㄨㄥ":"ong",
 "ㄩ":"v","ㄩㄝ":"ve","ㄩㄢ":"van","ㄩㄣ":"vn","ㄩㄥ":"iong"}
ALONE = {"ㄧ":"yi","ㄧㄚ":"ya","ㄧㄛ":"yo","ㄧㄝ":"ye","ㄧㄞ":"yai","ㄧㄠ":"yao","ㄧㄡ":"you","ㄧㄢ":"yan","ㄧㄣ":"yin","ㄧㄤ":"yang","ㄧㄥ":"ying",
 "ㄨ":"wu","ㄨㄚ":"wa","ㄨㄛ":"wo","ㄨㄞ":"wai","ㄨㄟ":"wei","ㄨㄢ":"wan","ㄨㄣ":"wen","ㄨㄤ":"wang","ㄨㄥ":"weng",
 "ㄩ":"yu","ㄩㄝ":"yue","ㄩㄢ":"yuan","ㄩㄣ":"yun","ㄩㄥ":"yong"}
TONES = {"ˊ": 2, "ˇ": 3, "ˋ": 4, "˙": 5}

def pinyin(sound):
    if sound in ALONE: return ALONE[sound]
    if sound[0] in INITIAL:
        onset, rest = INITIAL[sound[0]], sound[1:]
        if not rest: return onset + "i"
        if rest not in FINAL: return None
        final = FINAL[rest]
        if onset in "jqx": final = final.replace("v", "u")
        return onset + final
    return FINAL.get(sound)

def pairs(name):
    for line in open(os.path.join(SRC, "opencc", name + ".txt"), encoding="utf-8"):
        if line.startswith("#") or "\t" not in line: continue
        a, b = line.rstrip("\n").split("\t")[:2]
        yield a, b.split(" ")[0]

def converter(*names):
    table = {}
    for name in names:
        for a, b in pairs(name): table.setdefault(a, b)
    longest = max(map(len, table))
    def run(text):
        out, i = [], 0
        while i < len(text):
            for n in range(min(longest, len(text) - i), 0, -1):
                hit = table.get(text[i:i + n])
                if hit is not None: out.append(hit); i += n; break
            else: out.append(text[i]); i += 1
        return "".join(out)
    return run

words = []
for line in open(os.path.join(ROOT, "Vendor/Mandarin/mcbopomofo.tsv"), encoding="utf-8"):
    word, reading, score = line.rstrip("\n").split("\t")
    sounds, tones = [], []
    for part in reading.split(" "):
        tone = 1
        for mark, value in TONES.items():
            if mark in part: tone = value; part = part.replace(mark, "")
        sounds.append(part); tones.append(tone)
    if len(word) == len(sounds) <= 10 and all(pinyin(s) for s in sounds): words.append((word, sounds, tones, float(score)))
syllables = sorted({s for w in words for s in w[1]})
number = {s: i + 1 for i, s in enumerate(syllables)}
columns = ([""] + syllables, [""] + [pinyin(s) for s in syllables])

def mandarin(name, convert):
    table, seen = collections.defaultdict(dict), None
    for word, sounds, tones, score in words:
        key = tuple(number[s] for s in sounds)
        packed = sum(t << (3 * i) for i, t in enumerate(tones))
        text = convert(word)
        if len(text) != len(word): text = word if name == "zh-Hant" else plain(word)
        old = table[key].get((text, packed))
        if old is None or score > old: table[key][(text, packed)] = score
    write(name, {k: [(t, -s * 1000, p & 0xffff, p >> 16, 0) for (t, p), s in v.items()] for k, v in table.items()}, wide=True, columns=columns)

plain = converter("TSCharacters")
simple = converter("TSPhrases", "TSCharacters")
to_mainland = converter("TWPhrasesRev", "TWVariantsRevPhrases")
mandarin("zh-Hant", lambda t: t)
mandarin("zh-Hans", lambda t: simple(to_mainland(t)) if len(to_mainland(t)) == len(t) else simple(t))

# ---- Characters: Cangjie, Quick, Cantonese
costs = {}
for word, _, _, score in words:
    if len(word) == 1: costs[word] = min(costs.get(word, 9e9), -score * 1000)
unihan = collections.defaultdict(dict)
for path in glob.glob(os.path.join(SRC, "unihan/x/*.txt")):
    for line in open(path, encoding="utf-8"):
        if "\tkCangjie\t" in line or "\tkCantonese\t" in line or "\tkUnihanCore2020\t" in line:
            code, field, value = line.rstrip("\n").split("\t"); unihan[chr(int(code[2:], 16))][field] = value
back = {b: a for a, b in pairs("TWVariants")}
hongkong = {}
for char in set(costs) | set(back):
    base = back.get(char, char)
    other = dict(pairs("HKVariants")).get(base, base) if base in back.values() or char in back else None
    if other and other != char: hongkong[char] = other
for a, b in pairs("HKVariants"): hongkong.setdefault(a, b)
reverse = {b: a for a, b in hongkong.items()}
def rank(char):
    if char in costs: return costs[char]
    if reverse.get(char) in costs: return costs[reverse[char]] + 200
    core = unihan[char].get("kUnihanCore2020", "")
    return 8200 if "H" in core or "T" in core else 9500
cangjie, quick = collections.defaultdict(list), collections.defaultdict(list)
for char, fields in unihan.items():
    code = fields.get("kCangjie")
    if not code or not code.isalpha(): continue
    row = (char, rank(char), 0, 0, 0)
    cangjie[tuple(code.lower().encode())].append(row)
    short = code if len(code) < 3 else code[0] + code[-1]
    quick[tuple(short.lower().encode())].append(row)
write("cangjie", cangjie); write("quick", quick)

# Everyday Cantonese that a Mandarin lexicon leaves out.
CANTONESE = "唔該 唔使 唔係 係咪 冇問題 點解 點樣 邊度 邊個 幾時 而家 尋日 聽日 今日 琴晚 咁樣 噉樣 嗰個 呢個 嗰啲 呢啲 佢哋 我哋 你哋 多謝 早晨 早抖 食飯 飲茶 返工 放工 返學 放學 返屋企 屋企 得閒 睇戲 傾偈 傾電話 搭巴士 巴士 的士 小巴 地鐵 港鐵 八達通 冷氣 雪櫃 士多 士多啤梨 車厘子 多士 菠蘿包 奶茶 凍檸茶 走冰 茶餐廳 埋單 找數 平靚正 好正 好嘢 好攰 好凍 好熱 好味 好耐 好彩 係呀 係囉 啱啱 啱晒 冇嘢 有冇 有嘢 做嘢 搞掂 搞定 明白 收到 無所謂 唔緊要 唔好意思 對唔住 唔知 知道 唔識 識得 鍾意 中意 好鍾意 掛住 等陣 等等 一陣 一齊 跟住 不過 因為 所以 其實 梗係 緊係 話畀你知 畀我 俾我 攞 揾 搵 揀 嚟 嘅 啲 咗 喺 嗰 哋 嘢 咁 噉 冇 佢 睇 諗 瞓覺 瞓 起身 沖涼 褲 靚仔 靚女 老細 同事 朋友 手機 手提電話 電郵 短訊 信息 網絡 軟件 硬件 程式 打印 影印 質素 渠道 樓宇 升降機 𨋢 扶手電梯 行人路 紅綠燈 薄餅 曲奇 朱古力 芝士 三文治 沙律 雲吞 腸粉 燒賣 蝦餃 叉燒".split()
sounds_of = {}
for char, fields in unihan.items():
    if "kCantonese" in fields: sounds_of[char] = [r.rstrip("0123456789") for r in fields["kCantonese"].split()]
# Common characters whose first listed reading is not the everyday one.
sounds_of.update({"𨋢": ["lip"], "畀": ["bei"], "攞": ["lo"], "揾": ["wan"], "搵": ["wan"]})
cantonese = sorted({r for v in sounds_of.values() for r in v})
index = {s: i + 1 for i, s in enumerate(cantonese)}
yue = collections.defaultdict(dict)
hk_phrases = dict(pairs("HKPhrases"))
def to_hk(text):
    return "".join(hongkong.get(c, c) for c in hk_phrases.get(text, text))
def add(text, cost, extra=0):
    if not all(c in sounds_of for c in text): return
    choices = [()]
    for c in text: choices = [p + (r,) for p in choices for r in sounds_of[c][:1 if len(text) > 1 else 9]][:9]
    for n, choice in enumerate(choices):
        key = tuple(index[r] for r in choice)
        value = cost + (extra if n else 0)
        if value < yue[key].get(text, 1e9): yue[key][text] = value
for char in sounds_of: add(char, rank(char), 400)
best = {}
for word, _, _, score in words:
    if 2 <= len(word) <= 4 and -score * 1000 < 6000: best[to_hk(word)] = min(best.get(to_hk(word), 9e9), -score * 1000)
for word, cost in best.items(): add(word, cost)
for word in CANTONESE: add(word, 3300 + 150 * (len(word) == 1))
write("yue", {k: [(t, c, 0, 0, 0) for t, c in v.items()] for k, v in yue.items()}, wide=True, columns=([""] + cantonese,))
# Everyday Hong Kong forms only. OpenCC's table also has scholarly ones, such as 羣 and 説, that few people type.
EVERYDAY = dict(p.split() for p in "裡 裏|著 着|衛 衞|鉤 鈎|祕 秘|溼 濕|汙 污|菸 煙|鍼 針|竈 灶|喫 吃|纔 才|臺 台|癡 痴".split("|"))
# Words that differ from the ones in Taiwan. The keyboard offers these beside the usual word.
WORDS = dict(p.split() for p in "軟體 軟件|硬體 硬件|網路 網絡|網際網路 互聯網|影片 短片|簡訊 短訊|數位 數碼|列印 打印|印表機 打印機|滑鼠 滑鼠|隨身碟 USB手指|計程車 的士|公車 巴士|捷運 港鐵|腳踏車 單車|機車 電單車|便當 飯盒|冰箱 雪櫃|冷氣 冷氣機|冰淇淋 雪糕|鳳梨 菠蘿|馬鈴薯 薯仔|番茄 蕃茄|洋芋片 薯片|草莓 士多啤梨|柳丁 橙|吐司 多士|起司 芝士|奶油 牛油|三明治 三文治|外送 外賣|警察局 警署|電梯 升降機|手扶梯 扶手電梯|橡皮擦 擦膠|影印 影印|品質 質素|塑膠 塑膠|雷射 激光|太空人 太空人|紐西蘭 新西蘭|雪梨 悉尼|北韓 北韓|寮國 老撾|義大利 意大利|沙烏地阿拉伯 沙特阿拉伯|杜拜 迪拜|卡達 卡塔爾|歐巴馬 奧巴馬|川普 特朗普|貝克漢 碧咸|足球員 足球員|洗髮精 洗頭水|沐浴乳 沐浴露|衛生紙 廁紙|垃圾桶 垃圾桶|停車場 停車場|幼稚園 幼稚園|國中 初中|高中 高中|期末考 期終考試|打工 做兼職|薪水 人工|超商 便利店".split("|"))
with open(os.path.join(OUT, "hongkong.txt"), "w", encoding="utf-8") as f:
    for a, b in list(EVERYDAY.items()) + [(a, b) for a, b in WORDS.items() if a != b]: f.write(f"{a}\t{b}\n")
    for a, b in sorted(hk_phrases.items()):
        if len(a) <= 6 and "·" not in a: f.write(f"{a}\t{b}\n")

# ---- Japanese
def kana(text):
    out = []
    for c in text:
        n = ord(c)
        if 0x3041 <= n <= 0x3096: out.append(n - 0x3040)
        elif c == "ー": out.append(0x57)
        else: return None
    return tuple(out)
def katakana(text): return "".join(chr(ord(c) + 0x60) if 0x3041 <= ord(c) <= 0x3096 else c for c in text)
matrix_file = open(os.path.join(SRC, "mozc/connection_single_column.txt"))
size = int(matrix_file.readline())
matrix = array.array("h", (min(32767, int(x)) for x in matrix_file))
if len(matrix) != size * size: matrix = matrix[-size * size:]
# Rows and columns that behave alike share a class, which halves the matrix twice.
rows = {}; left = []
for r in range(size): left.append(rows.setdefault(matrix[r * size:(r + 1) * size].tobytes(), len(rows)))
kept_rows = [0] * len(rows)
for r, c in enumerate(left): kept_rows[c] = r
cols = {}; right = []
for c in range(size): right.append(cols.setdefault(array.array("h", (matrix[r * size + c] for r in kept_rows)).tobytes(), len(cols)))
kept_cols = [0] * len(cols)
for c, k in enumerate(right): kept_cols[k] = c
print("connection", size, "->", len(rows), "x", len(cols))
aux = struct.pack("<III", size, len(rows), len(cols)) + array.array("H", left).tobytes() + array.array("H", right).tobytes()
aux += b"\0" * (-len(aux) % 4)
aux += b"".join(array.array("h", (matrix[r * size + c] for c in kept_cols)).tobytes() for r in kept_rows)
japanese = collections.defaultdict(dict)
for path in sorted(glob.glob(os.path.join(SRC, "mozc/dictionary0*.txt"))):
    for line in open(path, encoding="utf-8"):
        reading, lid, rid, cost, surface = line.rstrip("\n").split("\t")[:5]
        cost = int(cost); key = kana(reading)
        if not key or len(key) > 16 or cost > (7900 if len(key) < 7 else 7000): continue
        old = japanese[key].get((surface, int(lid), int(rid)))
        if old is None or cost < old: japanese[key][(surface, int(lid), int(rid))] = cost
def trimmed(items):
    seen, out = collections.Counter(), []
    for (surface, lid, rid), cost in sorted(items.items(), key=lambda e: e[1]):
        if seen[surface] < (40 if len(surface) < 3 else 3) and len(out) < 120: seen[surface] += 1; out.append((surface, cost, lid, rid, 0))
    return out
write("ja", {k: trimmed(v) for k, v in japanese.items()}, aux=aux)

# ---- Alphabets with a frequency list
def fold(word, language):
    out = []
    for c in unicodedata.normalize("NFD", word.lower().replace("ß", "ss").replace("æ", "ae").replace("œ", "oe").replace("ø", "o")):
        n = ord(c)
        if "a" <= c <= "z": out.append(n)
        elif 0x5D0 <= n <= 0x5EA: out.append(n - 0x5D0 + 1)
    return tuple(out)
def letters(key, language): return "".join(chr(u + 0x5D0 - 1) if u < 60 else chr(u) for u in key)
for language, limit in (("en_US", 100000), ("en_GB", 100000), ("fr", 90000), ("de", 100000), ("es", 90000), ("it", 90000), ("nl", 90000), ("pt_BR", 90000), ("iw", 90000)):
    table, count = collections.defaultdict(list), 0
    for line in open(os.path.join(SRC, "aosp", language + ".txt"), encoding="utf-8"):
        if not line.startswith(" word="): continue
        fields = dict(p.split("=", 1) for p in line.strip().split(",") if "=" in p)
        word, f = fields["word"], int(fields["f"])
        key = fold(word, language)
        if not key or len(key) > 28 or any(c.isdigit() for c in word): continue
        if fields.get("not_a_word") == "true": continue
        bad = OFFENSIVE if f == 0 or fields.get("possibly_offensive") == "true" else 0
        table[key].append((word, (255 - f) * 28, 0, 0, bad | (SAME if letters(key, language) == word else 0)))
        count += 1
        if count >= limit: break
    write({"iw": "he"}.get(language, language.replace("_", "-")), table)
