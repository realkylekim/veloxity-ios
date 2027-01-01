import Foundation

/// Taiwan Mandarin text analysis. Grapheme offsets stay relative to the
/// normalized source, independent of the IDs used by an acoustic model.
struct MandarinSpeechFrontend: Sendable {
    struct Reading: Sendable {
        enum Source: Sendable { case user, lexicon, regional, model, grammar, inferred, unknown }
        let text: String
        let wordRange: Range<Int>
        var pinyin: String?
        var source: Source
        var approximate: Bool { source == .inferred || source == .unknown }
    }

    typealias Predictor = @Sendable (String, [Int]) -> [Int: String]
    static let shared = Self(
        lexiconURL: Bundle.main.url(forResource: "mcbopomofo", withExtension: "tsv", subdirectory: "Mandarin"),
        monophonesURL: Bundle.main.url(forResource: "MONOPHONIC_CHARS", withExtension: "txt", subdirectory: "Mandarin")
    )
    private let lexicon: Lexicon?
    private let monophones: Lexicon?
    private let predict: Predictor

    init(lexiconURL: URL?, monophonesURL: URL? = nil,
         predict: @escaping Predictor = { MandarinG2PW.shared.predict($0, positions: $1) }) {
        lexicon = lexiconURL.flatMap(Lexicon.init)
        monophones = monophonesURL.flatMap(Lexicon.init)
        self.predict = predict
    }

    /// Accept tone-marked or numbered Pinyin and both Taiwanese Zhuyin
    /// notations (the light-tone dot can precede or follow the syllable).
    static func pinyin(_ notation: String) -> [String]? {
        let parts = notation.split { $0.isWhitespace || "'’-".contains($0) }
        guard !parts.isEmpty else { return nil }
        var result: [String] = []
        for part in parts {
            if let sound = syllable(String(part)) {
                result.append(sound)
            } else if part.contains(where: { initials[$0] != nil || finals[String($0)] != nil }),
                      let sounds = partition(String(part), count: nil) {
                result += sounds
            } else {
                // Joined Latin corrections need an explicit tone on each
                // syllable, so arbitrary text cannot pass as a pronunciation.
                let latin = String(part)
                let count = latin.decomposedStringWithCanonicalMapping.unicodeScalars.reduce(0) {
                    $0 + ([0x304, 0x301, 0x30c, 0x300].contains($1.value) || (48...53).contains($1.value) ? 1 : 0)
                }
                guard count > 1, let sounds = partition(latin, count: count) else { return nil }
                result += sounds
            }
        }
        return result
    }

    private static let initials: [Character: String] = [
        "ㄅ":"b","ㄆ":"p","ㄇ":"m","ㄈ":"f","ㄉ":"d","ㄊ":"t","ㄋ":"n","ㄌ":"l","ㄍ":"g","ㄎ":"k",
        "ㄏ":"h","ㄐ":"j","ㄑ":"q","ㄒ":"x","ㄓ":"zh","ㄔ":"ch","ㄕ":"sh","ㄖ":"r","ㄗ":"z","ㄘ":"c","ㄙ":"s"
    ]
    private static let finals = [
        "ㄚ":"a","ㄛ":"o","ㄜ":"e","ㄝ":"ê","ㄞ":"ai","ㄟ":"ei","ㄠ":"ao","ㄡ":"ou","ㄢ":"an","ㄣ":"en",
        "ㄤ":"ang","ㄥ":"eng","ㄦ":"er","ㄧ":"i","ㄧㄚ":"ia","ㄧㄛ":"io","ㄧㄝ":"ie","ㄧㄞ":"iai","ㄧㄠ":"iao","ㄧㄡ":"iou",
        "ㄧㄢ":"ian","ㄧㄣ":"in","ㄧㄤ":"iang","ㄧㄥ":"ing","ㄨ":"u","ㄨㄚ":"ua","ㄨㄛ":"uo","ㄨㄞ":"uai",
        "ㄨㄟ":"uei","ㄨㄢ":"uan","ㄨㄣ":"uen","ㄨㄤ":"uang","ㄨㄥ":"ueng","ㄩ":"v","ㄩㄝ":"ve","ㄩㄢ":"van",
        "ㄩㄣ":"vn","ㄩㄥ":"iong","ㄩㄤ":"vang"
    ]
    private static let noOnset = [
        "i":"yi","ia":"ya","io":"yo","ie":"ye","iai":"yai","iao":"yao","iou":"you","ian":"yan","in":"yin","iang":"yang",
        "ing":"ying","u":"wu","ua":"wa","uo":"wo","uai":"wai","uei":"wei","uan":"wan","uen":"wen","uang":"wang",
        "ueng":"weng","v":"yu","ve":"yue","van":"yuan","vn":"yun","iong":"yong","vang":"yuang"
    ]

    // A legal syllable boundary matters when CF supplies a joined word such
    // as yínháng. A test of independent initials and finals accepts "yinh".
    private static let inventory = Set("""
        a ai an ang ao e ê ei en eng er o ou
        ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu
        pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu
        ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu
        fa fan fang fei fen feng fo fou fu
        da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo
        ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo
        na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nuo nv nve
        la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu luan lun luo lv lve
        ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo
        ka kai kan kang kao ke ken keng kong kou ku kua kuai kuan kuang kui kun kuo
        ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo
        ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun
        qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun
        xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun
        zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo
        cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo
        sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo
        ran rang rao re ren reng ri rong rou ru ruan rui run ruo
        za zai zan zang zao ze zei zen zeng zi zong zou zu zuan zui zun zuo
        ca cai can cang cao ce cen ceng ci cong cou cu cuan cui cun cuo
        sa sai san sang sao se sen seng si song sou su suan sui sun suo
        ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun wa wai wan wang wei wen weng wo wu
        biang pia fiao nun lvan sei yai fong diang lvn gi yuang
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The Taiwanese acoustic model uses numbered Zhuyin. Generate the
    /// inverse from the same syllable grammar to keep both backends aligned.
    static func zhuyin(_ numberedPinyin: String) -> String? {
        guard let tone = numberedPinyin.last, "12345".contains(tone),
              let base = zhuyinBases[String(numberedPinyin.dropLast())] else { return nil }
        return base + String(tone)
    }

    private static let zhuyinBases: [String: String] = {
        var table = [String: String]()
        for head in initials.keys.map(String.init) + [""] {
            for final in Array(finals.keys) + [""] {
                let symbols = head + final
                if let normalized = syllable(symbols) { table[String(normalized.dropLast())] = symbols }
            }
        }
        return table
    }()

    private static func syllable(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= 24 else { return nil }
        var part = raw[...]
        var tone: String?
        if part.first == "˙" { tone = "5"; part.removeFirst() }
        if let last = part.last, let mark = ["ˉ":"1","ˊ":"2","ˇ":"3","ˋ":"4","˙":"5","0":"5",
                                              "1":"1","2":"2","3":"3","4":"4","5":"5"][String(last)] {
            guard tone == nil else { return nil }
            tone = mark
            part.removeLast()
        }
        guard let head = part.first else { return nil }
        let onset = initials[head] ?? ""
        var value = ""
        if !onset.isEmpty || finals[String(head)] != nil {
            if !onset.isEmpty { part.removeFirst() }
            if part.isEmpty, ["zh","ch","sh","r","z","c","s"].contains(onset) {
                value = onset + "i"
            } else {
                let rhyme = part == "ㄧㄜ" ? "ㄧㄝ" : String(part)
                guard var final = finals[rhyme] else { return nil }
                if onset.isEmpty { value = noOnset[final] ?? final }
                else {
                    if ["zh","ch","sh","r","z","c","s"].contains(onset), final == "i" { return nil }
                    if ["j","q","x"].contains(onset), final.first == "u" { return nil }
                    final = ["iou":"iu","uei":"ui","uen":"un","ueng":"ong"][final] ?? final
                    if ["j","q","x"].contains(onset), final.first == "v" { final = "u" + final.dropFirst() }
                    value = onset + final
                }
            }
            tone = tone ?? "1"
        } else {
            let latin = part.lowercased().replacingOccurrences(of: "u:", with: "v")
            for scalar in latin.decomposedStringWithCanonicalMapping.unicodeScalars {
                if let mark = [0x304:"1",0x301:"2",0x30c:"3",0x300:"4"][Int(scalar.value)] {
                    guard tone == nil else { return nil }
                    tone = mark
                } else if scalar == "\u{308}" && value.last == "u" {
                    value.removeLast()
                    value += "v"
                } else { value.unicodeScalars.append(scalar) }
            }
            if value.hasPrefix("jv") || value.hasPrefix("qv") || value.hasPrefix("xv") || value.hasPrefix("yv") {
                value = value.replacingOccurrences(of: "v", with: "u")
            }
            if value == "lue" || value == "nue" { value = String(value.prefix(1)) + "ve" }
        }
        guard inventory.contains(value) else { return nil }
        return value + (tone ?? "5")
    }

    /// Bounded search is used only for joined transcriptions. A missing
    /// syllable invalidates the whole alignment, never the subsequent word.
    private static func partition(_ text: String, count: Int?) -> [String]? {
        let letters = Array(text.filter { !$0.isWhitespace && !"'’-".contains($0) })
        guard (1...256).contains(letters.count) else { return nil }
        if let count, !(1...48).contains(count) { return nil }
        var rejected = Set<Int>()
        func search(_ start: Int, _ left: Int?) -> [String]? {
            if start == letters.count { return left == nil || left == 0 ? [] : nil }
            let key = start * 50 + (left ?? 49)
            let size = letters.count - start
            if let left, left == 0 || size < left || size > left * 7 { return nil }
            guard !rejected.contains(key) else { return nil }
            for width in stride(from: min(7, size), through: 1, by: -1) {
                let end = start + width
                guard let reading = syllable(String(letters[start..<end])),
                      let rest = search(end, left.map { $0 - 1 }) else { continue }
                return [reading] + rest
            }
            rejected.insert(key)
            return nil
        }
        return search(0, count)
    }
}

// MARK: - Word boundaries and regional lexical evidence

private extension MandarinSpeechFrontend {
    struct Edge {
        let sounds: [String]
        let source: Reading.Source
        let score: Double
    }

    /// Only decode matching rows of the UTF-8 byte-sorted McBopomofo table.
    /// No resident dictionary of all phrases is needed. Rows contain the
    /// word, its pronunciation, and a log10 prior.
    struct Lexicon: Sendable {
        private let table: Data

        init?(_ url: URL) {
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), !bytes.isEmpty else { return nil }
            table = bytes
        }

        func lookup(_ word: String, monophone: Bool = false) -> (edges: [Edge], hasLonger: Bool) {
            let key = Array(word.utf8)
            return table.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let bytes = raw.bindMemory(to: UInt8.self)
                func end(_ start: Int, column: Bool) -> Int {
                    var i = start
                    while i < bytes.count && bytes[i] != 10 && (!column || bytes[i] != 9) { i += 1 }
                    return i
                }
                var lo = 0, hi = bytes.count
                while lo < hi {
                    var row = lo + (hi - lo) / 2
                    while row > lo && bytes[row - 1] != 10 { row -= 1 }
                    let stop = end(row, column: true)
                    if bytes[row..<stop].lexicographicallyPrecedes(key) {
                        lo = min(bytes.count, end(stop, column: false) + 1)
                    } else { hi = row }
                }
                var edges: [Edge] = []
                while lo < bytes.count {
                    let stop = end(lo, column: true)
                    let head = bytes[lo..<stop]
                    guard head.starts(with: key) else { break }
                    if head.count != key.count { return (edges, true) }
                    let last = end(stop, column: false)
                    defer { lo = last + 1 }
                    guard stop < last else { continue }
                    let split = end(stop + 1, column: true)
                    if monophone, split == last,
                       let value = MandarinSpeechFrontend.syllable(String(decoding: bytes[(stop+1)..<last], as: UTF8.self)) {
                        return ([Edge(sounds: [value], source: .lexicon, score: 0)], false)
                    }
                    guard split < last,
                          let score = Double(String(decoding: bytes[(split+1)..<last], as: UTF8.self)),
                          score.isFinite, score <= 0,
                          let readings = MandarinSpeechFrontend.pinyin(String(decoding: bytes[(stop+1)..<split], as: UTF8.self)),
                          readings.count == word.count else { continue }
                    edges.append(Edge(sounds: readings, source: .lexicon, score: score))
                }
                return (edges, false)
            }
        }
    }

    /// Keep Apple's regional token boundaries as candidates, including words
    /// missing in the packaged lexicon. Translate UTF-16 offsets exactly once.
    static func regionalWords(_ text: String) -> [Int: Edge] {
        let input = text as NSString
        let options = kCFStringTokenizerUnitWord | kCFStringTokenizerAttributeLatinTranscription
        guard let tokenizer = CFStringTokenizerCreate(nil, input, CFRangeMake(0, input.length), options,
                                                      Locale(identifier: "zh_TW") as CFLocale) else { return [:] }
        var positions = [0: 0], offset = 0
        for (i, c) in text.enumerated() {
            offset += c.utf16.count
            positions[offset] = i + 1
        }
        var words: [Int: Edge] = [:]
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            if Task.isCancelled { break }
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard let start = positions[r.location], let end = positions[r.location + r.length], end > start,
                  let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                  let sounds = partition(latin, count: end - start) else { continue }
            words[start] = Edge(sounds: sounds, source: .regional, score: -5 - Double(sounds.count - 1) * 1.65)
        }
        return words
    }

    static func corrections(_ input: [Character], overrides: [String: String]) -> [Int: Edge] {
        guard !overrides.isEmpty else { return [:] }
        var candidates = [Character: [([Character], Edge)]]()
        for (word, reading) in overrides {
            guard let first = word.first, word.count <= 80, let sounds = pinyin(reading),
                  sounds.count == word.count else { continue }
            candidates[first, default: []].append((Array(word), Edge(sounds: sounds, source: .user, score: 0)))
        }
        var matches = [Int: Edge](), i = 0
        while i < input.count {
            let options = candidates[input[i]]?.filter { input[i...].starts(with: $0.0) }
            if let best = options?.max(by: { $0.0.count < $1.0.count }) {
                matches[i] = best.1
                i += best.0.count
            } else { i += 1 }
        }
        return matches
    }

    // Local word-level repairs for ambiguous compounds when an OS ships
    // different lexical resources. They never outrank a user's correction.
    static let compounds = [
        "銀行":"yin2 hang2", "行長":"hang2 zhang3", "行李":"xing2 li3", "行走":"xing2 zou3", "行業":"hang2 ye4",
        "音樂":"yin1 yue4", "快樂":"kuai4 le4", "樂團":"yue4 tuan2", "樂器":"yue4 qi4", "垃圾":"le4 se4",
        "重量":"zhong4 liang4", "重慶":"chong2 qing4", "重複":"chong2 fu4", "重新":"chong2 xin1",
        "還書":"huan2 shu1", "還給":"huan2 gei3", "還錢":"huan2 qian2", "還沒":"hai2 mei2",
        "睡著":"shui4 zhao2", "著作":"zhu4 zuo4", "了解":"liao3 jie3", "取得":"qu3 de2", "地圖":"di4 tu2",
        "目的":"mu4 di4", "的確":"di2 que4", "什麼":"she2 mo5", "怎麼":"zen3 me5", "老虎":"lao3 hu3"
    ].mapValues { Edge(sounds: $0.split(separator: " ").map(String.init), source: .regional, score: -4.8) }

    static func han(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first else { return false }
        return scalar.properties.isIdeographic || scalar.value == 0x3007
    }

    /// Viterbi over word spans. An overlapping, low-probability long match can
    /// lose to two well-supported terms. User spans are fixed boundaries.
    func segment(_ text: String, input: [Character], overrides: [String: String]) -> [Reading] {
        let custom = Self.corrections(input, overrides: overrides)
        let regional = Self.regionalWords(text)
        var path = [Edge?](repeating: nil, count: input.count)
        var best = [Double](repeating: 0, count: input.count + 1)
        var boundary = input.count
        var cache = [String: (edges: [Edge], hasLonger: Bool)]()
        for i in input.indices.reversed() {
            if Task.isCancelled { return [] }
            if let forced = custom[i] {
                path[i] = forced
                best[i] = best[i + forced.sounds.count]
                boundary = i
                continue
            }
            if !Self.han(input[i]) { boundary = i; best[i] = best[i+1]; continue }
            best[i] = best[i+1] - 11
            func consider(_ edge: Edge) {
                let end = i + edge.sounds.count
                guard end <= boundary else { return }
                let score = edge.score + best[end]
                if score > best[i] {
                    best[i] = score
                    path[i] = edge
                }
            }
            let system = regional[i]
            var hasSystemWord = false
            if let lexicon {
                var term = ""
                for j in i..<min(boundary, i + 16) {
                    term.append(input[j])
                    let entry = cache[term] ?? lexicon.lookup(term)
                    cache[term] = entry
                    if let winner = entry.edges.max(by: { $0.score < $1.score }) {
                        let known = winner.sounds.count == system?.sounds.count
                        hasSystemWord = hasSystemWord || known
                        consider(Edge(sounds: winner.sounds, source: .lexicon, score: winner.score + (known ? 0.4 : 0)))
                    }
                    if !entry.hasLonger { break }
                }
            }
            if let system, !hasSystemWord { consider(system) }
            if i + 2 <= boundary, let repair = Self.compounds[String(input[i...i+1])],
               path[i]?.source != .lexicon || path[i]?.sounds.count == 1 { consider(repair) }
        }
        var result = [Reading]()
        while result.count < input.count {
            if Task.isCancelled { return [] }
            let i = result.count
            if let edge = path[i] {
                let range = i..<(i + edge.sounds.count)
                for (j, sound) in zip(range, edge.sounds) {
                    result.append(Reading(text: String(input[j]), wordRange: range, pinyin: sound, source: edge.source))
                }
            } else {
                let c = String(input[i])
                let latin = Self.han(input[i]) ? c.applyingTransform(.mandarinToLatin, reverse: false) : nil
                let reading = latin.flatMap(Self.syllable)
                result.append(Reading(text: c, wordRange: i..<(i+1), pinyin: reading,
                                      source: reading == nil ? .unknown : .inferred))
            }
        }
        return result
    }
}

// MARK: - Polyphones and connected speech

extension MandarinSpeechFrontend {
    func readings(_ text: String, overrides: [String: String] = [:]) -> [Reading] {
        guard !text.isEmpty, !Task.isCancelled else { return [] }
        let input = Array(text)
        var result = segment(text, input: input, overrides: overrides)
        guard result.count == input.count, !Task.isCancelled else { return [] }
        var unresolved = [Int]()
        for i in input.indices where Self.han(input[i]) && result[i].source != .user && result[i].wordRange.count == 1 {
            // The completion complement followed by a returnable object
            // selects the transitive verb. The masked classifier can prefer
            // the much more frequent adverb across a sentence boundary.
            if input[i] == "還", i + 2 < input.count, input[i+1] == "完",
               "書錢債車款貸物".contains(input[i+2]) {
                result[i].pinyin = "huan2"
                result[i].source = .grammar
                continue
            }
            if let single = monophones?.lookup(result[i].text, monophone: true).edges.first {
                if result[i].source != .lexicon {
                    result[i].pinyin = single.sounds.first
                    result[i].source = .lexicon
                }
            } else {
                unresolved.append(i)
            }
        }
        let labels = unresolved.isEmpty ? [:] : predict(text, unresolved)
        for i in unresolved {
            if Task.isCancelled { return [] }
            if let label = labels[i], let sound = Self.syllable(label) {
                result[i].pinyin = sound
                result[i].source = .model
            } else if let sound = Self.contextual(input, index: i) {
                result[i].pinyin = sound
                result[i].source = .grammar
            }
        }
        Self.sandhi(&result, input: input)
        return result
    }

    /// Only ambiguous singletons enter the grammar fallback. In particular,
    /// the final syllable of 取得 cannot be mistaken for a manner complement.
    private static func contextual(_ input: [Character], index i: Int) -> String? {
        let left = i > 0 ? input[i-1] : " "
        let right = i+1 < input.count ? input[i+1] : " "
        let pronoun = "你妳我他她它咱您們誰".contains(left)
        switch input[i] {
        case "還":
            if "給書錢債款貸清車原願人".contains(right) { return "huan2" }
            if "在沒有想能是要會不可以好真很得差剩算".contains(right) { return "hai2" }
        case "行":
            if "零〇一二三四五六七八九十百千兩幾某排行欄".contains(left) || "業銷號家話距列".contains(right) {
                return "hang2"
            }
            if "不還可也能才".contains(left) || "走程動李為駛人政進".contains(right) { return "xing2" }
        case "得":
            if "拿取獲值記覺找懂贏捨".contains(left) { return "de2" }
            if pronoun || "非就都還必總也可".contains(left) || i == 0 && "去來做要把先趕等用找".contains(right) {
                return "dei3"
            }
            if han(left) && han(right) && !"到分獎意知失病".contains(right) { return "de5" }
        case "了":
            if "解結斷然不起".contains(right) || "不知受".contains(left) && right == " " { return "liao3" }
            return "le5"
        case "著":
            if "睡點找猜穿".contains(left) && !"衣鞋".contains(right) { return "zhao2" }
            if "作名述書者".contains(right) { return "zhu4" }
            if "衣服執".contains(left) || "手眼重陸裝".contains(right) { return "zhuo2" }
            if han(left) { return "zhe5" }
        case "地":
            if "球區方板圖理點震面下址形價鐵".contains(right) || "土地本當各農山田".contains(left) { return "di4" }
            if han(left), han(right) { return "de5" }
        case "長":
            if "成大高出官輩者".contains(right) || "校院局市縣部處科組班隊署里家船".contains(left) { return "zhang3" }
            if "度期短久時間髮袖跑".contains(right) || "很最多太更較".contains(left) { return "chang2" }
        case "重":
            if "新複來試開疊播慶建作寫做看念讀設修".contains(right) { return "chong2" }
            if "量要點大心視力傷".contains(right) || "很多最太".contains(left) { return "zhong4" }
        case "樂":
            if "音聲奏交弦管器軍古".contains(left) || "團器隊曲譜章手壇".contains(right) { return "yue4" }
            if "快歡可喜玩".contains(left) || "趣觀意".contains(right) { return "le4" }
        case "的": return "de5"
        case "這": return "zhe4"
        case "嗎": return "ma5"
        case "吧": return "ba5"
        case "呢": return "ne5"
        case "嘛": return "ma5"
        case "啦": return "la5"
        case "呀": return "ya5"
        case "啊": return han(left) ? "a5" : nil
        default: break
        }
        return nil
    }

    private static func sandhi(_ result: inout [Reading], input: [Character]) {
        func change(_ i: Int, _ tone: Character) {
            guard result[i].source != .user, let sound = result[i].pinyin, !sound.isEmpty else { return }
            result[i].pinyin = String(sound.dropLast()) + String(tone)
        }
        // Dictionaries and acoustic models may already encode sandhi.
        // Recover the underlying tones before looking at neighbours.
        for i in input.indices where result[i].source != .user {
            if input[i] == "一" { change(i, "1") }
            if input[i] == "不", result[i].pinyin?.hasPrefix("bu") == true { change(i, "4") }
            // An IME may prefer a citation reading for final particles or
            // a reduced classifier. Resolve both before applying yi/bu.
            if input[i] == "個", i > 0, "第這那哪一二三四五六七八九十百千萬兩幾每".contains(input[i-1]) {
                change(i, "4")
            }
            // Conversational plural pronouns prefer the unstressed variant
            // when the IME lists both citation and reduced readings.
            if input[i] == "們", i > 0, "我你妳他她它咱您".contains(input[i-1]),
               result[i].pinyin?.hasPrefix("men") == true {
                change(i, "5")
            }
            if "嗎吧呢嘛啦呀啊".contains(input[i]), i > 0, han(input[i-1]),
               i + 1 == input.count || !han(input[i + 1]) {
                change(i, "5")
            }
        }
        let underlying = result.map { $0.pinyin?.last }
        let digits = "零〇一二三四五六七八九"
        for i in input.indices.dropLast() where input[i] == "一" || input[i] == "不" {
            guard let next = underlying[i+1], next != "5" else { continue }
            let before = i > 0 ? input[i-1] : " "
            let after = input[i+1]
            if before == after && han(after) && !digits.contains(after) { change(i, "5") }
            else if input[i] == "不" {
                if next == "4" { change(i, "2") }
            } else if !"第唯統週".contains(before), !digits.contains(after), !"年月日號".contains(after),
                      !(i > 1 && (input[i-2...i-1].elementsEqual("星期") || input[i-2...i-1].elementsEqual("禮拜"))),
                      !digits.contains(before) {
                change(i, next == "4" ? "2" : "4")
            }
        }

        // Third-tone runs form prosodic feet. A+B C (小老虎) keeps a low
        // initial tone, whereas A B+C (展覽館) raises both initial syllables.
        var start = 0
        while start < result.count {
            guard underlying[start] == "3" else { start += 1; continue }
            var end = start + 1
            while end < result.count, underlying[end] == "3" { end += 1 }
            var i = start
            while i < end - 1 {
                let remaining = end - i
                let together = result[i].wordRange.contains(i+1)
                let rightPair = remaining > 2 && result[i+1].wordRange.contains(i+2)
                let triple = result[i].wordRange.upperBound - i == 3 || (!together && rightPair)
                let length = remaining == 3 || (remaining >= 5 && triple) ? 3 : 2
                // A third tone closing a polysyllabic word is already
                // foot-final before a new two-syllable phrase (e.g. 等你).
                let closesFoot = result[i].wordRange.lowerBound < i && !together
                let lowPrefix = length == 3 && (closesFoot || (!together && rightPair) ||
                                                 "我你妳很小老請想".contains(input[i]))
                if !lowPrefix { change(i, "2") }
                if length == 3 { change(i+1, "2") }
                i += length
            }
            start = end
        }
    }
}
