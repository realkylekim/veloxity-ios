import Foundation
import NaturalLanguage

/// The speech field is the sole user-facing projection of a model reply.
/// Keep it separate from the private, typed motion and affect fields.
enum CompanionSpokenText {
    static let instruction = """
    Reply in the language of their latest words, mixing languages only as they do. \
    One or two short spoken sentences, about 15 to 35 words or 20 to 45 Chinese characters, and fewer when fewer will do. Stop when the thought lands. \
    Use only words you would actually say out loud. No grand metaphors, quotation marks or repeated openings. A spoken laugh is fine when something is funny. \
    Write numbers, dates, units, abbreviations and math as spoken words. \
    No Markdown, LaTeX, HTML, XML, code, headings, lists, tables, speaker names, roleplay actions, asides, \
    emotion labels, private reasoning or descriptions of how to respond. Keep natural punctuation.
    """

    private static func replace(_ input: String, _ pattern: String, _ convert: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let s = input as NSString
        var output = "", offset = 0
        for m in regex.matches(in: input, range: NSRange(location: 0, length: s.length)) {
            output += s.substring(with: NSRange(location: offset, length: m.range.location - offset))
            output += convert((0..<m.numberOfRanges).map {
                let r = m.range(at: $0)
                return r.location == NSNotFound ? "" : s.substring(with: r)
            })
            offset = NSMaxRange(m.range)
        }
        return output + s.substring(from: offset)
    }

    /// Remove nested private sections before decoding a possible envelope
    /// and again after decoding escaped content. Reject unmatched closing tags.
    static func visible(_ source: String) -> String {
        guard source.utf8.count < 65536 else { return "" }
        let tag = #"(?i)<(/?)(think|thinking|thought|analysis|reasoning|internal|scratchpad|reflection|tool_call|tool_response|system|script|style|action|gesture|motion|emotion|stage_direction|aside|pre|code)\b[^<>]*>"#
        guard let re = try? NSRegularExpression(pattern: tag) else { return "" }
        let channel = source.replacingOccurrences(
            of: #"(?is)<\|channel\|>\s*(?:analysis|commentary).*?(?:<\|channel\|>\s*final(?:<\|message\|>)?|\z)"#,
            with: "", options: .regularExpression)
        let raw = channel.replacingOccurrences(of: #"(?i)\[(/?)(analysis|reasoning|thought|think|internal)\]"#,
                                              with: "<$1$2>", options: .regularExpression) as NSString
        var stack = [String](), start = 0, result = ""
        for m in re.matches(in: raw as String, range: NSRange(location: 0, length: raw.length)) {
            let name = raw.substring(with: m.range(at: 2)).lowercased()
            if stack.isEmpty { result += raw.substring(with: NSRange(location:start,length:m.range.location-start)) }
            if m.range(at: 1).length > 0 {
                guard stack.last == name else { return "" }
                stack.removeLast()
            } else if !raw.substring(with: m.range).hasSuffix("/>") { stack.append(name) }
            start = NSMaxRange(m.range)
        }
        if stack.isEmpty { result += raw.substring(from: start) }
        return result.replacingOccurrences(of: #"<\|[^>]*\|>|</?(?:s|start_of_turn|end_of_turn)>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func render(_ source: String, name: String, language: String? = nil) -> String {
        var s = visible(source)
        #if !COMPANION_STANDALONE
        s = SpeechFrontend.withoutEmoji(s)
        #else
        s.removeAll { $0.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xfe0f } }
        #endif
        func sub(_ pattern: String, _ value: String = "") {
            s = s.replacingOccurrences(of: pattern, with: value, options: .regularExpression)
        }
        guard !s.isEmpty else { return "" }
        // Reject leaked control objects, including incomplete plain-text fields.
        let fields = #"(?im)^\h*["']?(?:address|purpose|emotion|intensity|confidence|salience|noEffect|speech|motion|reasoning|analysis|thoughts?|system|user|推理過程|分析|思考過程|內心獨白)["']?\h*[:：]"#
        guard s.range(of: fields, options: .regularExpression) == nil else { return "" }
        sub(#"(?s)(```|~~~).*?(?:\1|\z)|<!--.*?(?:-->|\z)"#, " ")
        sub(#"(?im)^\h*(?:#{1,6}\h+.*|[^\n|]*\|[^\n|]*\|.*|[-=_*]{3,})$"#)
        sub(#"(?m)^\h*(?:>\h*|[-+*•‣◦]\h+|\d+[.)、]\h+)"#)
        sub(#"(!?)\[([^\]]+)\]\([^)]*\)"#, "$2")
        sub(#"https?://[^\s<>）)]+|www\.\S+"#)
        sub(#"(?is)<(?:br|/p|/li)\b[^>]*>"#, " ")
        sub(#"(?is)</?[\p{L}][\w:.-]*(?:\s+[^<>]*)?/?>"#)
        // Encoded tags go through the same private-section check.
        if s.contains("&lt;") || s.contains("&gt;") {
            s = visible(s.replacingOccurrences(of:"&lt;", with:"<").replacingOccurrences(of:"&gt;", with:">"))
            sub(#"(?is)</?[\p{L}][\w:.-]*(?:\s+[^<>]*)?/?>"#)
        }
        sub(#"(?i)&amp;"#, "&")
        sub(#"(?i)&(?:nbsp|quot|apos|#\d+);"#, " ")
        sub(#"`[^`\n]*`|`[^\n]*$"#)
        sub(#"\*\*([^*\n]+)\*\*|__([^_\n]+)__|~~([^~\n]+)~~"#, "$1$2$3")
        sub(#"(?<!\d)\*(?!\s*\d)[^*\n]*\*|_[^_\n]+_"#)
        sub(#"\\[()\[\]]"#)
        // Preserve numerical groups. Never treat a parenthesized stage
        // direction as part of the mathematical expression.
        sub(#"\(([\d\s.+−*/×÷-]+)\)"#, "⟮$1⟯")
        sub(#"【[^】]*】|\[[^\]]*\]|（[^）]*）|\([^()\n]*\)"#)
        sub(#"(?m)^\h*["“”„‟「」『』«»‹›]+\h*"#)
        let speaker = NSRegularExpression.escapedPattern(for: name)
        sub("(?im)^\\h*(?:\(speaker)|assistant|companion|Lumine|熒|螢)\\h*[:：]\\h*")
        sub(#"(?m)^\h*(?:[-•]\h+|#{1,6}\h*)"#)
        sub(#"(?im)^\h*(?:here(?:'s| is) (?:my |the )?(?:answer|response)|final answer|reply|回答|回覆|我的回答|最終答案)\h*[:：]\h*"#)
        sub(#"(?i)(?:^|\s)(?:thought process|chain of thought|reasoning|analysis|思考過程|推理過程|內部分析)\s*[:：][\s\S]*$"#)
        sub(#"(?m)^\h*(?:\*\*|__)?(?:[A-Z][\p{L}]{1,16})\h*:\h+(?=[“"'])"#)
        sub(#"(?m)^\h*[^\n|]+\|[^\n|]+$"#)
        sub(#"(?i)^\h*(?:emotion|mood|action|gesture|stage direction|旁白|情緒|動作)\s*[:：].*$"#)
        sub(#"(?s)(?:【|\[|（|\(|<[/\p{L}]|(?<![\p{L}\d])\*(?!\s*\d)).*\z"#)
        sub(#"(?m)\h*\n+\h*"#, " ")
        guard !s.isEmpty, s.range(of: fields, options: .regularExpression) == nil else { return "" }
        guard s.range(of: #"(?i)<[/!]?[a-z_]|(?:^|\s)(?:[A-Za-z]+_)?(?:reasoning|analysis|system|tool_call)\s*:"#, options: .regularExpression) == nil else { return "" }
        sub(#"["“”„‟「」『』«»‹›]"#)
        sub(#"(?<![\p{L}\p{N}])['‘’]|['‘’](?![\p{L}\p{N}])"#)
        let forms = Forms(s, fallback: language)
        s = forms.spoken(s)
        sub(#"\s+"#, " ")
        sub(#"\s+([,!?。，、！？；])"#, "$1")
        sub(#"(?<=[\p{Han}。，、！？])\s+(?=[\p{Han}])"#)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Unparsed markup is never eligible for captions or synthesis.
        guard s.contains(where: \.isLetter),
              !s.contains(where: { "{}[]<>`\\|$#*_~^%【】（）".contains($0) || $0.isWholeNumber && $0.isASCII }),
              s.range(of: fields, options: .regularExpression) == nil else { return "" }
        return s
    }

    private struct Forms {
        let language: String
        let formatter = NumberFormatter()
        var zh: Bool { language == "zh" }
        var gap: String { zh || language == "ja" ? "" : " " }

        init(_ text: String, fallback: String?) {
            let detected = CompanionSpokenText.language(of: text)
            language = detected ?? fallback ?? "en"
            formatter.locale = Locale(identifier: language == "zh" ? "zh_TW" : language)
            formatter.numberStyle = .spellOut
        }

        func word(_ value: String) -> String {
            guard let n = Int64(value), value.count < 15, !value.hasPrefix("0") || value.count == 1 else {
                return value.compactMap { $0.wholeNumberValue.map { word(String($0)) } }.joined(separator: gap)
            }
            return (formatter.string(from: NSNumber(value:n)) ?? value).replacingOccurrences(of: "-", with: " ")
        }

        func number(_ value: String, year: Bool = false) -> String {
            #if !COMPANION_STANDALONE
            if language == "en" || zh {
                return SpeechFrontend.number(value, zh: zh, year: year).replacingOccurrences(of: "-", with: " ")
            }
            #endif
            if year && zh { return value.map { word(String($0)) }.joined() }
            let suffix = value.hasSuffix("%") ? ["ja":"パーセント","ko":" 퍼센트","fr":" pour cent",
                "es":" por ciento","de":" Prozent"][language] ?? " percent" : ""
            let digits = value.filter { $0.isNumber || $0 == "." }
            if digits.contains(".") {
                return (formatter.string(from:NSDecimalNumber(string:digits)) ?? digits) + suffix
            }
            let unit = String(value.reversed().prefix(while: { $0.isLetter }).reversed())
            if zh && !suffix.isEmpty { return "百分之" + word(digits) }
            return word(digits) + suffix + (unit.isEmpty ? "" : gap + unit)
        }

        func fraction(_ a: String, _ b: String) -> String {
            if zh { return b + "分之" + a }
            if language == "ja" { return b + "分の" + a }
            if language == "ko" { return b + "분의 " + a }
            return a + " over " + b
        }

        func spoken(_ input: String) -> String {
            var s = input
            func sub(_ pattern: String, _ value: String) {
                s = s.replacingOccurrences(of: pattern, with: value, options: .regularExpression)
            }
            sub(#"\$\$([^$]+)\$\$|\$(?!\s)([^$\n]+?)(?<!\s)\$(?!\d)"#, "$1$2")
            sub("⟮", zh ? "左括號" : " open parenthesis ")
            sub("⟯", zh ? "右括號" : " close parenthesis ")
            sub(#"\\(?:left|right|displaystyle|,|;|!)"#,"")
            sub(#"\\(?:cdot|times)\b"#,"×")
            sub(#"\\div\b"#,"÷")
            sub(#"\\pi\b"#,"π")
            for (symbol, value) in [("leq","≤"),("geq","≥"),("neq","≠"),("pm","±"),("infty","∞"),("%","%")] {
                s = s.replacingOccurrences(of: "\\" + symbol, with: value)
            }
            sub(#"\\(?:mathrm|text|operatorname)\{([^{}]+)\}"#,"$1")
            for _ in 0..<4 where s.contains("{") {
                s = replace(s, #"\\(?:d|t)?frac\s*\{([^{}]+)\}\s*\{([^{}]+)\}"#) { fraction($0[1],$0[2]) }
                sub(#"\\sqrt\{([^{}]+)\}"#, "√$1")
                sub(#"\^\{([^{}]+)\}"#, "^$1")
            }
            sub(#"\^2(?!\d)|²"#, ["zh":"平方", "ja":"の二乗", "ko":" 제곱"][language] ?? " squared")
            sub(#"\^3(?!\d)|³"#, ["zh":"立方", "ja":"の三乗", "ko":" 세제곱"][language] ?? " cubed")
            s = replace(s, #"(?<!\d)(\d{4})[-/−.](0?[1-9]|1[0-2])[-/−.](0?[1-9]|[12]\d|3[01])(?!\d)"#) { v in
                #if !COMPANION_STANDALONE
                if language == "en" { return number(v[1]+"-"+v[2]+"-"+v[3]) }
                #endif
                let year = number(v[1], year: true)
                let m = word(String(Int(v[2]) ?? 0)), d = word(String(Int(v[3]) ?? 0))
                if zh || language == "ja" { return year + "年" + m + "月" + d + "日" }
                if language == "ko" { return year + "년 " + m + "월 " + d + "일" }
                let date = DateFormatter()
                date.locale = formatter.locale
                let month = date.monthSymbols[(Int(v[2]) ?? 1) - 1]
                return language == "en" ? month + " " + d + ", " + year : d + " " + month + " " + year
            }
            s = replace(s, #"(?<!\d)(\d{1,2}):([0-5]\d)(?!\d)"#) { v in
                let h = word(String(Int(v[1]) ?? 0)), m = word(v[2])
                if zh { return h + "點" + (v[2] == "00" ? "" : m + "分") }
                if language == "ja" { return h + "時" + m + "分" }
                if language == "ko" { return h + "시 " + m + "분" }
                return h + (v[2] == "00" ? " o'clock" : " " + m)
            }
            if zh {
                sub(#"\^(\d+)"#, "的$1次方")
            }
            sub(#"(?<=[A-Za-z\d])\s*[-−]\s*(?=\d)"#,"−")
            sub(#"(?<![\p{Latin}\d])-(?=\d)"#, zh ? "負" : "negative ")
            s = replace(s, #"(\d+)\s*[/⁄]\s*(\d+)"#) { fraction(word($0[1]),word($0[2])) }
            s = replace(s, #"\d{4}(?=年)"#) { number($0[0], year:true) }
            s = replace(s, #"(?:(?:NT\$|US\$|TWD|USD|EUR|[€£¥$])\h*)?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?(?:%|°[CF]|(?:km|cm|mm|kg|mg|ml|mL|GB|MB|GHz|MHz|Hz|ms|g|m|L)(?![a-zA-Z]))?"#) { number($0[0]) }
            let ops = ["+","−","×","*","÷","/","=","≠","≤","≥","<",">","^","√","π","∞","±","&","@","→"]
            let terms = [
                "zh":["加","減","乘以","乘以","除以","除以","等於","不等於","小於等於","大於等於","小於","大於","的次方","根號","圓周率","無限大","正負","和","小老鼠","到"],
                "ja":["足す","引く","掛ける","掛ける","割る","割る","イコール","ノットイコール","以下","以上","より小さい","より大きい","の累乗","ルート","円周率","無限大","プラスマイナス","と","アット","から"],
                "ko":["더하기","빼기","곱하기","곱하기","나누기","나누기","은","같지 않다","이하","이상","미만","초과","제곱","루트","원주율","무한대","플러스 마이너스","그리고","골뱅이","에서"]
            ][language] ?? ["plus","minus","times","times","divided by","divided by","equals","does not equal","less than or equal to","greater than or equal to","less than","greater than","to the power of","square root of","pi","infinity","plus or minus","and","at","to"]

            sub("<=", "≤")
            sub(">=", "≥")
            sub("!=", "≠")
            for (symbol, term) in zip(ops,terms) where s.contains(symbol) {
                let op = NSRegularExpression.escapedPattern(for: symbol)
                sub("\\h*" + op + "\\h*", gap + term + gap)
            }
            if language == "en" {
                sub(#"(?i)\be\.g\."#, "for example")
                sub(#"(?i)\bi\.e\."#, "that is")
                sub(#"(?i)\betc\."#, "and so on")
                sub(#"(?i)\bDr\.(?=\h+\p{L})"#, "Doctor")
            }
            s = replace(s, #"(?<![A-Za-z])(?:[A-Z]\.){2,}|(?<![A-Za-z])[A-Z]{2,6}(?![A-Za-z])"#) {
                let letters = $0[0].filter(\.isLetter)
                if letters == "OK" || letters == "NASA" { return letters }
                return letters.map(String.init).joined(separator:" ")
            }
            return s
        }
    }

    /// Names the language and script of this turn, for a model that otherwise drifts to its own default.
    static func tongue(of text: String) -> String? {
        guard let code = language(of: text) else { return nil }
        guard code == "zh" else { return Locale(identifier: "en").localizedString(forLanguageCode: code) }
        func changes(_ id: String) -> Bool { text.applyingTransform(.init(id), reverse: false) != text }
        let system = Locale.preferredLanguages.first { $0.hasPrefix("zh") } ?? "zh-Hant"
        let simplified = changes("Hant-Hans") ? false : changes("Hans-Hant") || system.hasPrefix("zh-Hans") || system.hasPrefix("zh-CN")
        let name = simplified ? "Simplified Chinese" : "Traditional Chinese as used in Taiwan"
        return text.range(of: #"[A-Za-z]{2,}"#, options: .regularExpression) == nil ? name : name + ", keeping the kind of English words they mix in"
    }

    static func language(of text: String) -> String? {
        // Script extensions include punctuation shared by CJK languages.
        // Count actual letters so a full-width stop cannot pick the voice.
        let scalars = text.unicodeScalars
        if scalars.contains(where: { (0x3041...0x3096).contains($0.value) || (0x30a1...0x30fa).contains($0.value) }) { return "ja" }
        if scalars.contains(where: { (0xac00...0xd7a3).contains($0.value) || (0x1100...0x11ff).contains($0.value) }) { return "ko" }
        if scalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) { return "zh" }
        if text.filter(\.isLetter).count > 10, let tag = NLLanguageRecognizer.dominantLanguage(for: text) {
            return String(tag.rawValue.prefix(2))
        }
        return text.range(of: #"[a-zA-Z]{2,}"#, options:.regularExpression) == nil ? nil : "en"
    }
}
