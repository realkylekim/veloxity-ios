import Foundation
import NaturalLanguage

extension SpeechFrontend {
    // Drop entire extended grapheme clusters, including flags, ZWJ families,
    // skin modifiers and key caps. Preserve normal ASCII numbers, # and *.
    static func withoutEmoji(_ text: String) -> String {
        var out = ""
        for character in text {
            let scalars = character.unicodeScalars
            if scalars.contains(where: { $0.properties.isEmojiPresentation ||
                $0.value == 0x20E3 || $0.value == 0xFE0F ||
                ($0.properties.isEmoji && $0.value >= 0x2300 && $0.value <= 0x2BFF) }) {
                if out.last?.isLetter == true { out.append(" ") }
            } else {
                out.append(character)
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Segment: Sendable, Equatable {
        let language: String
        var text: String
    }

    struct Piece {
        let text: String
        var language: String
        let separated: Bool
    }

    // Only consume recognized protocol envelopes. Angle brackets, brackets
    // and asterisks in comparisons, arrays and multiplication remain speech.
    private static let hidden = try! NSRegularExpression(pattern:
        #"(?i)<(/?)(think|thought|analysis|reasoning|internal|tool_call|tool_response|function_call|stage_direction|action|gesture|motion)\b[^<>]*>"#)
    private static let controls = try! NSRegularExpression(pattern: [
        #"<\|im_start\|>\h*(?:assistant|user|system|tool)\s*"#,
        #"<\|start_header_id\|>[^<]*<\|end_header_id\|>"#,
        #"<\|[\w.:/-]+\|>|\[/?INST\]"#,
        #"</?(?:start_of_turn|end_of_turn|s|speak|break|prosody|strong|express-as|voice|phoneme|say-as|whisper|emotion|style|mood|pause|laugh|breath|audio|mark|final)\b[^<>]*>"#,
        #"\[\[?/?(?:emotion|action|motion|gesture|tone|style|whisper|whispering|pause|breath|sigh|laugh|laughter|chuckle|mood|voice|speed|pitch|emphasis|strong|happy|sad|excited|angry|softly|shy|affectionate|playful|tender|hurt|confused|dissatisfied|tired|teasing|surprised)(?:\h*[:= ]\h*[^\]\n]*)?\]\]?"#
    ].joined(separator: "|"), options: [.caseInsensitive])
    private static let directions = try! NSRegularExpression(pattern:
        #"(?i)(?:\*|\[|\(|（|【)\h*(?:(?:(?:softly|gently|quietly|slowly|shyly|she|he|dot)\h+)*(?:smiles?|grins?|nods?|laughs?|giggles?|chuckles?|sighs?|winks?|blushes?|waves?|shrugs?|whispers?|pauses?|leans?|hugs?|looks? (?:away|up|down)|tilts? (?:her |his )?head)\b|(?:輕輕|害羞地|微微|溫柔地|小聲地|開心地)*(?:微笑|笑了|點頭|搖頭|揮手|臉紅|眨眼|歎氣|嘆氣|輕笑|低語|停頓|深呼吸)|(?:笑う|微笑む|うなずく|笑い|ささやく|웃음|미소|한숨|속삭임))[^*\[\]()（）【】\n]{0,60}(?:\*|\]|\)|）|】)"#)

    private static func hiddenRanges(_ raw: String) -> [NSRange] {
        let text = raw as NSString
        var ranges: [NSRange] = []
        var start = 0, stack: [String] = []
        for match in hidden.matches(in: raw, range: NSRange(location: 0, length: text.length)) {
            if stack.isEmpty { start = match.range.location }
            let tag = text.substring(with: match.range(at: 2)).lowercased()
            if match.range(at: 1).length > 0 {
                if stack.last == tag { stack.removeLast() }
            } else if !text.substring(with: match.range).hasSuffix("/>") { stack.append(tag) }
            if stack.isEmpty { ranges.append(NSRange(location: start, length: NSMaxRange(match.range) - start)) }
        }
        if !stack.isEmpty { ranges.append(NSRange(location: start, length: text.length - start)) }
        return ranges
    }

    private static let emphasisTag = try! NSRegularExpression(pattern: #"(?i)</?emphasis\b[^<>]*>"#)
    private static let bold = try! NSRegularExpression(pattern: #"(?i)\*\*[^*\n]+\*\*|<emphasis\b[^<>]*>[^<]*</emphasis>"#)
    private static let openCue = try! NSRegularExpression(pattern:
        #"(?is)(?:<emphasis\b[^<>]*>[^<]*|<(?=[a-zA-Z/|])[^<>]*|\[[^\[\]]*|\([^()]*|（[^（）]*|【[^【】]*|(?<![\p{L}\d*])\*{1,2}(?=\S)[^*]*)\z"#)

    /// Keep the original character offsets for cumulative stream revisions.
    /// Do not commit punctuation inside metadata before the closing delimiter
    /// arrives, even if it contains a sentence or a long run of ideographs.
    static func protectedRanges(_ raw: String, final: Bool) -> [Range<String.Index>] {
        guard raw.contains(where: { "<[(（【*".contains($0) }) else { return [] }
        let span = NSRange(raw.startIndex..., in: raw)
        var ranges = hiddenRanges(raw)
        for regex in [controls, directions, bold] {
            ranges += regex.matches(in: raw, range: span).map(\.range)
        }
        if !final, let partial = openCue.firstMatch(in: raw, range: span) { ranges.append(partial.range) }
        return ranges.sorted { $0.location < $1.location }.compactMap { Range($0, in: raw) }
    }

    static func sanitize(_ text: String) -> String {
        sanitize(text, preservingEmphasis: false)
    }

    // Keep emphasis metadata for the prosody planner, then remove it on
    // the final handoff to an acoustic model or system speech provider.
    static func sanitize(_ text: String, preservingEmphasis: Bool) -> String {
        var raw = text.replacingOccurrences(of: "\u{200B}", with: "")
        // A stream cancelled inside a cue must not read the unfinished
        // direction aloud. Never infer a closing marker for normal text.
        if let m = openCue.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let partial = Range(m.range, in: raw), let start = raw[partial].first,
           let close = ["<":">", "[":"]", "(":")", "（":"）", "【":"】", "*":"*"][String(start)] {
            let candidate = String(raw[partial]) + close
            let span = NSRange(candidate.startIndex..., in: candidate)
            if [controls, directions, hidden, emphasisTag].contains(where: { $0.firstMatch(in: candidate, range: span)?.range == span }) {
                raw.removeSubrange(partial)
            }
        }
        let ns = raw as NSString
        var out = "", cursor = 0
        for range in hiddenRanges(raw) {
            out += ns.substring(with: NSRange(location: cursor, length: range.location - cursor)) + " "
            cursor = NSMaxRange(range)
        }
        out += ns.substring(from: cursor)
        let filters = preservingEmphasis ? [controls, directions] : [controls, directions, emphasisTag]
        for regex in filters {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
        }
        let markdown = [#"(?<![A-Za-z0-9])(?:\*\*|__)(\S[^\n]*?)(?:\*\*|__)(?![A-Za-z0-9])"#,
                        #"(?<![\p{L}\d])\*([\p{L}][^*\n]*?)\*(?![\p{L}\d])"#,
                        #"\[([^\]\n]+)\]\(https?://[^)\n]*\)"#]
        for pattern in markdown where !preservingEmphasis {
            out = out.replacingOccurrences(of: pattern, with: "$1", options: .regularExpression)
        }
        return out.replacingOccurrences(of: #"\h+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" +(?=[,.;:!?。，；：！？])"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Text-conditioned models consume natural spelling. A kana or Hangul
    // correction must never be confused with Kokoro's pack-specific IDs.
    private static let aliasLock = NSLock()
    private static func aliasKey(_ language: String) -> String {
        "speech.spelling.v1." + MandarinLanguageProfile.dictionaryKey(language)
    }

    @discardableResult
    static func setSpokenForm(_ value: String?, for term: String, language: String,
                              defaults: UserDefaults = .standard) -> Bool {
        let name = normalize(term).trimmingCharacters(in: .whitespacesAndNewlines)
        let reading = value.map { normalize(sanitize($0)) }
        guard (1...80).contains(name.count), !language.isEmpty else { return false }
        if let reading, !(1...240).contains(reading.count) || !reading.contains(where: { $0.isLetter }) { return false }
        return aliasLock.withLock {
            let key = aliasKey(language)
            var map = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
            map[name] = reading
            defaults.set(map, forKey: key)
            return true
        }
    }

    static func source(_ text: String, language: String, defaults: UserDefaults) -> String {
        let clean = normalize(sanitize(text))
        // Load aliases only for languages present in this utterance. A
        // Japanese spelling of a shared Han word cannot leak into Mandarin.
        let primary = MandarinLanguageProfile.dictionaryKey(language)
        var keys: Set<String> = [primary]
        if primary != "en" && clean.contains(where: { $0.isASCII && $0.isLetter }) { keys.insert("en") }
        if primary != "ja" && clean.contains(where: \.isKana) { keys.insert("ja") }
        if primary != "ko" && clean.contains(where: \.isHangul) { keys.insert("ko") }
        if !["ja","ko"].contains(primary) && !primary.hasPrefix("zh") && !primary.hasPrefix("cmn") &&
           clean.contains(where: \.isHan) { keys.insert("zh") }
        var aliases: [String: [(String,String)]] = [:]
        for key in keys {
            if let map = defaults.dictionary(forKey: aliasKey(key)) as? [String: String], !map.isEmpty {
                aliases[key] = map.filter { !$0.key.isEmpty && !$0.value.isEmpty }.map { ($0.key,$0.value) }
                    .sorted { $0.0.count > $1.0.count }
            }
        }
        guard !aliases.isEmpty else { return MandarinLanguageProfile.normalizeEntities(clean, language: language) }
        let spans = pieces(clean, language: language)
        var boundaries: [(end: String.Index, key: String)] = []
        var start = clean.startIndex
        for span in spans {
            guard let range = clean.range(of: span.text, options: .literal, range: start..<clean.endIndex) else { continue }
            let key = MandarinLanguageProfile.dictionaryKey(span.language)
            boundaries.append((range.upperBound, key == "en" && !["en","zh","ja","ko"].contains(primary) &&
                               !primary.hasPrefix("zh-") ? primary : key))
            start = range.upperBound
        }
        var cursor = 0
        var output = "", i = clean.startIndex
        while i < clean.endIndex {
            if Task.isCancelled { return "" }
            while cursor < boundaries.count && i >= boundaries[cursor].end { cursor += 1 }
            let key = cursor < boundaries.count ? boundaries[cursor].key : primary
            let match = aliases[key]?.first { name, _ in
                guard clean[i...].hasPrefix(name) else { return false }
                let end = clean.index(i, offsetBy: name.count)
                return !(name.first?.isASCIIWord == true && clean[..<i].last?.isASCIIWord == true) &&
                       !(name.last?.isASCIIWord == true && clean[end...].first?.isASCIIWord == true)
            }
            if let (name, value) = match {
                output += value
                i = clean.index(i, offsetBy: name.count)
            } else { output.append(clean[i]); clean.formIndex(after: &i) }
        }
        return MandarinLanguageProfile.normalizeEntities(output, language: language)
    }

    /// Identify strong scripts first. Resolve shared Han and number spans
    /// against the nearest spoken text within a clause, then the user locale.
    static func pieces(_ source: String, language: String) -> [Piece] {
        let input = source as NSString
        var result: [Piece] = []
        var gap = false
        let primary = MandarinLanguageProfile.isTaiwan(language) ? "zh" : language.prefix(2).lowercased()
        let han = MandarinLanguageProfile.hanLocale(language)
        let base = ["zh":han, "ja":"ja-JP", "ko":"ko-KR", "en":"en-US"][primary] ?? language
        for m in tokens.matches(in: source, range: NSRange(location: 0, length: input.length)) {
            let token = input.substring(with: m.range)
            guard let c = token.first, !c.isWhitespace else { gap = true; continue }
            let lang: String
            if token.contains(where: { $0.isKana }) { lang = "ja-JP" }
            else if c.isHangul { lang = "ko-KR" }
            else if c.isHan { lang = primary == "ja" ? "ja-JP" : primary == "ko" ? "ko-KR" : han }
            else if (token.hasPrefix("NT$") || token.hasPrefix("TWD")) && MandarinLanguageProfile.isTaiwan(language) { lang = han }
            else if c.isLetter && !token.contains(where: { $0.isASCIIDigit }) {
                if c.isASCII || c.isLatinSpeech { lang = "en-US" }
                else { lang = NLLanguageRecognizer.dominantLanguage(for: token)?.rawValue ?? base }
            } else { lang = "" }
            result.append(Piece(text: token, language: lang, separated: gap))
            gap = false
        }
        var previous = base
        let stops: Set<String> = ["。", ".", "?", "!", ";", "…"]
        for i in result.indices {
            if result[i].language.isEmpty {
                let next = i + 1 < result.count ? result[i+1] : nil
                if result[i].text.contains(where: { $0.isASCIIDigit }), let next, !next.language.isEmpty,
                   next.text.first?.isASCIIWord != true || i == 0 {
                    result[i].language = next.language
                } else { result[i].language = previous }
            }
            previous = stops.contains(result[i].text) ? base : result[i].language
        }
        return result
    }

    static func normalizedText(_ text: String, language: String, defaults: UserDefaults = .standard) -> String {
        segments(text, language: language, defaults: defaults).map(\.text).joined(separator: " ")
    }

    static func segments(_ text: String, language: String, defaults: UserDefaults = .standard) -> [Segment] {
        let items = pieces(source(text, language: language, defaults: defaults), language: language)
        var result: [Segment] = []
        for (i, item) in items.enumerated() {
            if Task.isCancelled { return [] }
            let token = item.text, locale = item.language
            let zh = locale.lowercased().hasPrefix("zh"), ja = locale == "ja-JP", ko = locale == "ko-KR"
            let next = i+1 < items.count ? items[i+1].text : ""
            let last = i > 0 ? items[i-1].text : ""
            var value = token
            var separate = item.separated
            if token.contains(where: { $0.isASCIIDigit }) {
                if ja || ko { value = eastAsianNumber(token, japanese: ja) }
                else if zh || locale == "en-US" {
                    value = number(token, zh: zh, year: next.first == "年")
                    if !zh { value = value.replacingOccurrences(of: "-", with: " ") }
                }
            } else if let pair = symbols[token] {
                if ["-", "−"].contains(token), next.first?.isASCIIDigit == true, last.last?.isASCIIDigit != true {
                    value = zh ? "負" : ja ? "マイナス" : ko ? "마이너스" : "negative"
                } else if token == "-" && last.last?.isLetter == true && next.first?.isLetter == true {
                    value = "-"
                } else if ja || ko {
                    let terms = ["+":("足す","더하기"), "-":("引く","빼기"), "=":("イコール","는"),
                                 "×":("掛ける","곱하기"), "/":("割る","나누기"), "*":("掛ける","곱하기")]
                    if let term = terms[token] { value = ja ? term.0 : term.1 }
                } else if zh || locale == "en-US" { value = zh ? pair.0 : pair.1 }
            } else if token == ".", !item.separated, last.last?.isASCIIWord == true,
                      next.first?.isASCIIWord == true, !items[i+1].separated { value = "dot" }
            if locale == "en-US" || ko {
                separate = separate || (value.first?.isLetter == true && result.last?.text.last?.isLetter == true)
            }
            if result.last?.language == locale {
                result[result.count - 1].text += (separate ? " " : "") + value
            } else { result.append(Segment(language: locale, text: value)) }
        }
        return result
    }

    static func eastAsianNumber(_ raw: String, japanese: Bool) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: japanese ? "ja_JP" : "ko_KR")
        f.numberStyle = .spellOut
        func spell(_ s: String, digits: Bool = false) -> String {
            if !digits, s.count < 15, let n = Int64(s), let name = f.string(from: NSNumber(value: n)) { return name }
            let names = Array(japanese ? "零一二三四五六七八九" : "영일이삼사오육칠팔구")
            return String(s.compactMap { $0.wholeNumberValue.map { names[$0] } })
        }
        let text = raw.filter { $0 != "," && !$0.isWhitespace }
        let fields = text.split(whereSeparator: { !$0.isASCIIDigit }).map(String.init)
        guard let first = fields.first else { return raw }
        if fields.count == 3, first.count == 4, !text.contains(":") {
            return spell(first) + (japanese ? "年" : "년 ") + spell(fields[1]) + (japanese ? "月" : "월 ") +
                spell(fields[2]) + (japanese ? "日" : "일")
        }
        if text.contains(":"), fields.count >= 2 {
            return spell(first) + (japanese ? "時" : "시 ") + spell(fields[1]) + (japanese ? "分" : "분") +
                (fields.count == 3 ? spell(fields[2]) + (japanese ? "秒" : "초") : "")
        }
        var output = spell(first, digits: first.hasPrefix("0") && first.count > 1)
        if fields.count > 1 {
            let separator = text.contains("⁄") ? (japanese ? "分の" : "분의") : (japanese ? "点" : "점")
            if text.contains("⁄") { return spell(fields[1]) + separator + output }
            if text.contains("^") { return output + (japanese ? "の" : "의 ") + spell(fields[1]) + (japanese ? "乗" : "제곱") }
            for field in fields.dropFirst() { output += separator + spell(field, digits: true) }
        }
        let units = ["%":("パーセント","퍼센트"), "¥":("円","엔"), "$":("ドル","달러"),
                     "kg":("キログラム","킬로그램"), "km":("キロメートル","킬로미터")]
        if let label = units.first(where: { text.hasPrefix($0.key) || text.hasSuffix($0.key) })?.value {
            output += japanese ? label.0 : label.1
        } else { output += text.filter { $0.isLetter || $0.isCurrencySymbol || $0 == "°" } }
        return output
    }

    /// Decompose complete Hangul syllables before the two-bank Kokoro
    /// fallback. Carry a coda into an empty onset and nasalize before n/m.
    static func hangulPhones(_ word: String) -> String? {
        let onsets = ["k","k","n","t","t","ɾ","m","p","p","s","s","","ʥ","ʥ","ʨʰ","kʰ","tʰ","pʰ","h"]
        let vowels = ["a","ɛ","ja","jɛ","ʌ","e","jʌ","je","o","wa","wɛ","we","jo","u","wʌ","we","wi","ju","ɯ","ɯi","i"]
        let codas = ["","k","k","k","n","n","n","t","l","k","m","l","l","l","p","l","m","p","p","t","t","ŋ","t","t","k","t","p","t"]
        let links = ["","ɡ","k","ks","n","nʥ","n","d","ɾ","lɡ","lm","lp","ls","lt","lp","l","m","b","ps","s","s","ŋ","ʥ","ʨʰ","kʰ","tʰ","pʰ",""]
        let letters = word.unicodeScalars.map { Int($0.value) - 0xac00 }
        guard !letters.isEmpty, letters.allSatisfy({ (0..<11172).contains($0) }) else { return nil }
        var phones = ""
        for (i, code) in letters.enumerated() {
            let onset = code / 588, coda = code % 28
            phones += onsets[onset] + vowels[(code / 28) % 21]
            let next = i+1 < letters.count ? letters[i+1] / 588 : -1
            if next == 11 { phones += links[coda] }
            else if next == 2 || next == 6 { phones += ["k":"ŋ","p":"m","t":"n"][codas[coda]] ?? codas[coda] }
            else { phones += codas[coda] }
        }
        return phones
    }
}

private extension Character {
    var isLatinSpeech: Bool {
        let v = unicodeScalars.first?.value ?? 0
        return (0x00c0...0x024f).contains(v) || (0x1e00...0x1eff).contains(v)
    }
}

/// Locale selection happens before loading any linguistic tables. Preserve
/// the application's legacy "zh" default and respect explicit regional tags.
enum MandarinLanguageProfile {
    static func isTaiwan(_ language: String) -> Bool {
        guard language.utf8.count >= 2 else { return false }
        switch language.utf8.first {
        case 90, 122, 67, 99: break
        default: return false
        }
        let parts = language.lowercased().split { $0 == "-" || $0 == "_" || $0 == "@" }
        guard parts.first == "zh" || parts.first == "cmn" else { return false }
        for part in parts.dropFirst() {
            if part.count == 1 { break } // Unicode extensions
            if part == "hant" || part == "cmn" { continue }
            if part == "tw" { return true }
            if part.count <= 4 { return false }
        }
        return true
    }

    /// Preserve legacy defaults keys for existing language-only selections.
    /// Region-specific Chinese dictionaries must not overwrite one another.
    static func dictionaryKey(_ language: String) -> String {
        if isTaiwan(language) { return "zh" }
        let code = language.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-") || code.hasPrefix("cmn-") { return code }
        return String(code.split(separator: "-").first ?? "")
    }

    static func hanLocale(_ language: String) -> String {
        if isTaiwan(language) { return "zh-TW" }
        let locale = language.replacingOccurrences(of: "_", with: "-")
        if locale.lowercased().hasPrefix("zh-") { return locale }
        if locale.lowercased().hasPrefix("cmn-") { return "zh-" + locale.dropFirst(4) }
        return "zh-TW"
    }

    // Consume specific Taiwan entities before the general model tokenizer.
    // Do not treat an IP, an arbitrary subtraction or an English date as a phone.
    private static let entity = try! NSRegularExpression(pattern: [
        #"(?<![A-Za-z0-9])(?:\+886[ -]?9\d{2}|09\d{2})[ -]?\d{3}[ -]?\d{3}(?!\d)"#,
        #"(?<!\d)(?:\(0[2-8]\)|0[2-8]-)\h*\d{3,4}-?\d{4}(?!\d)"#,
        #"(?:郵遞區號|驗證碼|統一編號|發票號碼|分機|序號|車次|郵遞區號為)[:為是\h]*[0-9]{2,12}(?![0-9])"#,
        #"民國[0-9]{1,3}年"#,
        #"(?<![A-Za-z0-9])(?:[0-9]+(?:\.[0-9]+)?)\h*(?:公里/小時|km/h|km²|km\^2|m\^2|mmHg|kWh|Mbps|Gbps|°C|°F)(?![A-Za-z])"#,
        #"(?<![A-Za-z0-9/])(?:[0-9]+/[0-9]+)(?![0-9/])"#
    ].joined(separator: "|"))

    static func normalizeEntities(_ input: String, language: String) -> String {
        guard isTaiwan(language), input.contains(where: \.isASCIIDigit) else { return input }
        let ns = input as NSString
        let matches = entity.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        let digits = Array("零一二三四五六七八九")
        func spokenDigits(_ value: String) -> String {
            String(value.compactMap { $0.wholeNumberValue.flatMap { digits.indices.contains($0) ? digits[$0] : nil } })
        }
        var result = "", end = 0
        for match in matches {
            let raw = ns.substring(with: match.range)
            let start = match.range.location
            let next = NSMaxRange(match.range)
            let before = ns.substring(with: NSRange(location: end, length: start - end))
            result += before
            end = next
            let left = before.last { !$0.isWhitespace }
            let right = next < ns.length ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: next)).first : nil
            let local = raw.first?.isHan == true || right?.isHan == true || left?.isHan == true
            if !local && (left?.isLetter == true || right?.isKana == true || right?.isHangul == true ||
                         !input.contains(where: \.isHan) && input.contains(where: \.isLetter)) {
                result += raw
                continue
            }
            if raw.hasPrefix("民國") {
                result += "民國" + SpeechFrontend.number(String(raw.dropFirst(2).dropLast()), zh: true, year: false) + "年"
            } else if raw.first?.isHan == true {
                result += raw.prefix { !$0.isASCIIDigit } + spokenDigits(raw)
            } else if let unit = ["公里/小時":"公里","km/h":"公里","km^2":"平方公里","km²":"平方公里",
                                  "m^2":"平方公尺","mmHg":"毫米汞柱","kWh":"度電","Mbps":"百萬位元",
                                  "Gbps":"十億位元","°C":"度","°F":"度"].first(where: { raw.hasSuffix($0.key) && raw.dropLast($0.key.count).last?.isLetter != true }) {
                let prefix: String
                switch unit.key {
                case "km/h","公里/小時": prefix = "每小時"
                case "Mbps","Gbps": prefix = "每秒"
                case "°C": prefix = "攝氏"
                case "°F": prefix = "華氏"
                default: prefix = ""
                }
                let number = raw.dropLast(unit.key.count).trimmingCharacters(in: .whitespaces)
                result += prefix + SpeechFrontend.number(number, zh: true, year: false) + unit.value
            } else if raw.contains("/") {
                let fraction = raw.replacingOccurrences(of: "/", with: "⁄")
                result += SpeechFrontend.number(fraction, zh: true, year: false)
            } else {
                result += (raw.hasPrefix("+") ? "加" : "") + spokenDigits(raw)
            }
        }
        return result + ns.substring(from: end)
    }
}
