import Foundation
import NaturalLanguage

/// Offline text analysis shared by playback and timed synthesis. Only the two installed
/// acoustic packs are returned. A romanized or guessed reading carries its provenance.
struct SpeechFrontend: Sendable {
    struct Run: Sendable {
        let language: String
        let text: String
        let phones: String
        let ids: [Int64] // includes both boundary tokens
        let approximate: Bool
    }

    private struct Lexicon: Sendable {
        let words: [String: String]
        let pinyin: [String: String]
        let zh: [String: Int64]
        let en: [String: Int64]

        init(_ folder: URL?) {
            func load<T: Decodable>(_ name: String) -> [String: T] {
                guard let url = folder?.appendingPathComponent(name + ".json"),
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      let table = try? JSONDecoder().decode([String: T].self, from: data) else { return [:] }
                return table
            }
            words = load("words")
            pinyin = load("pinyin")
            zh = load("zh")
            en = load("en")
        }
    }
    private static let folder = Bundle.main.resourceURL?.appendingPathComponent("Kokoro")
    private static let bundled = Lexicon(folder)
    private let lex: Lexicon

    init(folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("Kokoro")) {
        lex = folder == Self.folder ? Self.bundled : Lexicon(folder)
    }

    private static let correctionsLock = NSLock()
    private static func key(_ language: String) -> String {
        "speech.pronunciation.v1." + MandarinLanguageProfile.dictionaryKey(language)
    }

    static func pronunciations(language: String, defaults: UserDefaults = .standard) -> [String: String] {
        defaults.dictionary(forKey: key(language)) as? [String: String] ?? [:]
    }

    /// Store the original notation for editing. Validate against the actual pack first.
    @discardableResult
    static func setPronunciation(_ pronunciation: String?, for term: String, language: String,
                                 defaults: UserDefaults = .standard) -> Bool {
        let name = normalize(term).trimmingCharacters(in: .whitespacesAndNewlines)
        let reading = pronunciation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = MandarinLanguageProfile.dictionaryKey(language)
        guard (1...80).contains(name.count), locale == "en" || locale == "zh" || locale.hasPrefix("zh-") else { return false }
        if let reading {
            guard (1...240).contains(reading.count) else { return false }
            let frontend = SpeechFrontend()
            if locale == "zh" {
                guard name.allSatisfy(\.isHan), let sounds = MandarinSpeechFrontend.pinyin(reading),
                      sounds.count == name.count, sounds.allSatisfy({ frontend.taiwanPhones($0) != nil }) else { return false }
            } else {
                guard frontend.correction(reading, zh: locale != "en") != nil else { return false }
            }
        }
        return correctionsLock.withLock {
            var saved = pronunciations(language: language, defaults: defaults)
            saved[name] = reading
            defaults.set(saved, forKey: key(language))
            return true
        }
    }

    private func correction(_ value: String, zh: Bool) -> String? {
        var result = ""
        if zh {
            let parts = value.split { $0.isWhitespace || $0 == "'" || $0 == "-" }
            for part in parts {
                guard let sound = syllable(String(part)) else { return nil }
                result += sound
            }
        } else {
            result = value.trimmingCharacters(in: CharacterSet(charactersIn: "/[]"))
            for (ipa, phone) in [("tʃ","ʧ"), ("dʒ","ʤ"), ("eɪ","A"), ("aɪ","I"), ("oʊ","O"),
                                 ("aʊ","W"), ("ɔɪ","Y"), ("ɝ","ɜɹ"), ("g","ɡ"), ("r","ɹ")] {
                result = result.replacingOccurrences(of: ipa, with: phone)
            }
        }
        let vocab = zh ? lex.zh : lex.en
        guard result.contains(where: { $0.isLetter }), result.unicodeScalars.allSatisfy({ vocab[String($0)] != nil }) else { return nil }
        return result
    }

    fileprivate struct Unit {
        let text: String
        var phones: String
        let zh: Bool
        var approximate = false
        var mark = false
        var startsWord = false
    }

    func prepare(_ text: String, language: String, maxPhones: Int = 480,
                 defaults: UserDefaults = .standard, taiwanVoice: Bool = false) -> [Run] {
        guard !Task.isCancelled, !lex.en.isEmpty, !lex.zh.isEmpty, !lex.pinyin.isEmpty, !lex.words.isEmpty else { return [] }
        let source = Self.source(text, language: language, defaults: defaults)
        let limit = min(509, max(8, maxPhones))
        var units = [Unit]()
        var tail = source.startIndex
        let locale = MandarinLanguageProfile.dictionaryKey(language)
        let taiwan = locale == "zh"
        let overrides = taiwan ? Self.pronunciations(language: language, defaults: defaults) : [:]
        // Kokoro v1.1-zh has a bilingual vocabulary. Re-encode the English
        // phones in that vocabulary so both scripts use one graph and style.
        let mixed = taiwanVoice && (taiwan || locale == "en") && source.contains(where: \.isHan)
            && source.contains(where: { $0.isASCII && $0.isLetter })
            && Self.pieces(source, language: language).allSatisfy { $0.language == "zh-TW" || $0.language == "en-US" }
        func appendSpan(_ span: Substring) {
            units += analyze(String(span), language: language, taiwan: taiwan || mixed, overrides: overrides)
        }
        // Taiwan corrections participate in segmentation and connected tones.
        // Never substitute a shared Han character before resolving its script.
        let otherKeys = locale.hasPrefix("zh-") ? [locale, "en"] : ["en"]
        let saved = otherKeys.flatMap { key in
            Self.pronunciations(language: key, defaults: defaults).compactMap { name, value -> Unit? in
                let zh = key != "en"
                guard !name.isEmpty, zh ? name.allSatisfy(\.isHan) : !name.contains(where: { $0.isHan || $0.isHangul || $0.isKana }),
                      let sound = correction(value, zh: zh) else { return nil }
                return Unit(text: name, phones: sound, zh: zh)
            }
        }.sorted { $0.text.count > $1.text.count }
        // Longest match wins. Never replace the interior of an English identifier.
        if !saved.isEmpty {
            var cursor = tail
            while cursor < source.endIndex {
                if Task.isCancelled { return [] }
                let match = saved.first { item in
                    guard source[cursor...].hasPrefix(item.text) else { return false }
                    if item.zh { return true }
                    let end = source.index(cursor, offsetBy: item.text.count)
                    return source[..<cursor].last?.isASCIIWord != true && source[end...].first?.isASCIIWord != true
                }
                if let match {
                    appendSpan(source[tail..<cursor])
                    units.append(match)
                    cursor = source.index(cursor, offsetBy: match.text.count)
                    tail = cursor
                } else { source.formIndex(after: &cursor) }
            }
        }
        appendSpan(source[tail...])
        var result = [Run]()
        var words = "", sounds = "", approximate = false, chinese = false
        var previousEnglish = false
        func flush() -> Bool {
            if sounds.isEmpty { return true }
            let vocabulary = chinese ? lex.zh : lex.en
            var ids: [Int64] = [0]
            for scalar in sounds.unicodeScalars {
                guard let id = vocabulary[String(scalar)] else { return false }
                ids.append(id)
            }
            ids.append(0)
            result.append(Run(language: chinese ? "zh-TW" : "en-US", text: words, phones: sounds, ids: ids, approximate: approximate))
            words = ""
            sounds = ""
            approximate = false
            previousEnglish = false
            return true
        }
        for var item in units {
            // A single unsupported phone must not invalidate an entire
            // mixed-language utterance. Keep the surface and provenance.
            let vocab = item.zh ? lex.zh : lex.en
            if item.phones.isEmpty || !item.phones.unicodeScalars.allSatisfy({ vocab[String($0)] != nil }) {
                let fallback = named(item.text).map(\.phones).joined(separator: " ")
                guard !fallback.isEmpty else { continue }
                item = Unit(text: item.text, phones: fallback, zh: false, approximate: true)
            }
            if Task.isCancelled { return [] }
            if item.mark && sounds.isEmpty { continue }
            if mixed && !item.zh && item.phones.contains("ɚ") {
                item.phones = item.phones.replacingOccurrences(of: "ɚ", with: "əɹ")
            }
            let useChinese = item.zh || (mixed && item.phones.unicodeScalars.allSatisfy { lex.zh[String($0)] != nil })
            if !item.mark && chinese != useChinese {
                guard flush() else { return [] }
                chinese = useChinese
            }
            let count = sounds.unicodeScalars.count
            let width = item.phones.unicodeScalars.count
            let separate = !item.mark && (!item.zh || previousEnglish)
            // Misaki v1.1 uses a slash between adjacent Chinese words. It
            // is an acoustic token, never part of the displayed text.
            let boundary = taiwanVoice && item.startsWord && sounds.last?.isNumber == true
            if count + width + ((separate || boundary) && count > 0 ? 1 : 0) > limit {
                guard flush() else { return [] }
                if item.mark { continue }
            }
            if !sounds.isEmpty && separate { sounds += " "; words += " " }
            else if !sounds.isEmpty && boundary { sounds += "/" }
            previousEnglish = !item.mark && !item.zh
            var remaining = item.text[...]
            let stride = width > limit ? max(1, item.text.count * limit / width) : 0
            for scalar in item.phones.unicodeScalars {
                if sounds.unicodeScalars.count >= limit {
                    words += remaining.prefix(stride)
                    remaining = remaining.dropFirst(stride)
                    guard flush() else { return [] }
                }
                sounds.unicodeScalars.append(scalar)
                approximate = approximate || item.approximate
            }
            words += remaining
            if item.mark && sounds.unicodeScalars.count >= min(80,limit/2) && !flush() { return [] }
        }
        guard flush() else { return [] }
        return result
    }
}

// MARK: - Lexical analysis and number expansion

extension SpeechFrontend {
    static func normalize(_ text: String) -> String {
        var value = ""
        var exponent = false
        for c in text {
            if "⁰¹²³⁴⁵⁶⁷⁸⁹⁻".contains(c) {
                if !exponent { value += "^" }
                exponent = true
            } else { exponent = false }
            value.append(c == "’" ? "'" : c)
        }
        return value.precomposedStringWithCompatibilityMapping.map { c in
            if c.isNumber, let n = c.wholeNumberValue, n < 10, !c.isLetter { return String(n) }
            return String(c)
        }.joined().replacingOccurrences(of: "...", with: "…")
    }

    // Ordered alternatives keep atomic spans (dates, versions, unit suffixes, code operators)
    // intact before choosing a language for characters shared across scripts.
    static let tokens = try! NSRegularExpression(pattern: [
        #"[0-9]{4}[-/.][0-9]{1,2}[-/.][0-9]{1,2}(?![0-9])"#,
        #"[0-9]{1,2}:[0-5][0-9](?::[0-5][0-9])?"#,
        #"[0-9]+(?:\.[0-9]+){2,}"#,
        #"[0-9]+⁄[0-9]+|[0-9]+\^[0-9]+"#,
        #"(?:(?:NT\$|US\$|TWD|USD|EUR|[€£¥$])\h*)?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?(?:%|°[CF]|(?:km|cm|mm|kg|mg|ml|mL|GB|MB|GHz|MHz|Hz|ms|g|m|L)(?![a-zA-Z]))?"#,
        #"(?:[A-Za-z]\.){2,}|[A-Za-z\p{Latin}]+(?:'[\p{Latin}]+)*"#,
        #"[\p{Han}\p{Hiragana}\p{Katakana}ー]+|\p{Hangul}+|\p{L}[\p{L}\p{M}]*"#,
        #"!=|==|>=|<=|->|&&|\|\||\s+|\X"#
    ].joined(separator: "|"))

    static let marks = ["。":".", "、":",", "…":"…", "—":"—", "–":"—", ",":",", ".":".",
                        "?":"?", "!":"!", ":":":", ";":";", "(": "(", ")":")"]
    static let symbols: [String: (String, String)] = [
        "+":("加","plus"), "-":("減","minus"), "−":("減","minus"), "×":("乘以","times"), "*":("乘以","times"),
        "/":("除以","divided by"), "÷":("除以","divided by"), "⁄":("分之","over"), "=":("等於","equals"),
        "==":("等於","equals"), "!=":("不等於","does not equal"), "≠":("不等於","does not equal"),
        "≤":("小於等於","less than or equal to"), "<=":("小於等於","less than or equal to"),
        "≥":("大於等於","greater than or equal to"), ">=":("大於等於","greater than or equal to"),
        "<":("小於","less than"), ">":("大於","greater than"), "^":("的次方","to the power of"),
        "√":("根號","square root of"), "π":("圓周率","pi"), "∞":("無限大","infinity"), "±":("正負","plus or minus"),
        "@":("小老鼠","at"), "_":("底線","underscore"), "#":("井字號","hash"), "&":("和","and"),
        "->":("指向","points to"), "→":("指向","points to"), "&&":("且","and"), "||":("或","or"),
        "%":("百分比","percent"), "$":("元","dollar"), "\\":("反斜線","backslash"), "|":("豎線","pipe")
    ]
    static let measures: [String:(String,String)] = [
        "°C":("攝氏度","degrees Celsius"), "°F":("華氏度","degrees Fahrenheit"), "km":("公里","kilometers"),
        "cm":("公分","centimeters"), "mm":("毫米","millimeters"), "kg":("公斤","kilograms"), "mg":("毫克","milligrams"),
        "g":("公克","grams"), "m":("公尺","meters"), "L":("公升","liters"), "ml":("毫升","milliliters"),
        "mL":("毫升","milliliters"), "GB":("吉位元組","gigabytes"), "MB":("百萬位元組","megabytes"),
        "GHz":("吉赫茲","gigahertz"), "MHz":("百萬赫茲","megahertz"), "Hz":("赫茲","hertz"), "ms":("毫秒","milliseconds")
    ]
    static let currencies: [String:(String,String)] = [
        "NT$":("新臺幣","Taiwan dollars"), "TWD":("新臺幣","Taiwan dollars"), "US$":("美元","US dollars"),
        "USD":("美元","US dollars"), "€":("歐元","euros"), "EUR":("歐元","euros"), "$":("元","dollars"),
        "£":("英鎊","pounds"), "¥":("日圓","yen")
    ]

    fileprivate func analyze(_ source: String, language: String, taiwan: Bool, overrides: [String: String]) -> [Unit] {
        let stream = Self.pieces(source, language: language)
        let tokens = stream.map(\.text)
        var zh = taiwan || language.lowercased().hasPrefix("zh")
        let foreign = !zh && !language.hasPrefix("en")
        var result = [Unit]()
        func expand(_ value: String) {
            if zh { result += taiwan ? taiwanMandarin(value, overrides: overrides) : mandarin(value) }
            else {
                for part in value.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "," }) {
                    result.append(english(String(part)))
                }
            }
        }
        let tags = lexicalClasses(tokens)
        for (index, token) in tokens.enumerated() {
            if Task.isCancelled { return [] }
            let locale = stream[index].language
            zh = locale.lowercased().hasPrefix("zh") || MandarinLanguageProfile.isTaiwan(locale)
            let previous = index > 0 ? tokens[index - 1] : ""
            let next = index + 1 < tokens.count ? tokens[index + 1] : ""
            if let mark = Self.marks[token] {
                if token == "." && previous.last?.isASCIIWord == true && next.first?.isASCIIWord == true &&
                    source.contains(previous + "." + next) { expand(zh ? "點" : "dot") }
                else { result.append(Unit(text: mark, phones: mark, zh: zh, mark: true)) }
            } else if token.contains(where: { $0.isASCIIDigit }) {
                if locale == "ja-JP" || locale == "ko-KR" {
                    let spoken = Self.eastAsianNumber(token, japanese: locale == "ja-JP")
                    result += romanize(spoken, locale: locale == "ja-JP" ? "ja_JP" : "ko_KR")
                } else {
                    expand(Self.number(token, zh: zh, year: next.first == "年"))
                }
            } else if let pair = Self.symbols[token] {
                if ["-","−"].contains(token) && next.first?.isASCIIDigit == true && previous.last?.isASCIIDigit != true {
                    expand(zh ? "負" : "negative")
                } else if token == "-" && previous.last?.isLetter == true && next.first?.isLetter == true {
                    result.append(Unit(text: "—", phones: "—", zh: zh, mark: true))
                } else { expand(zh ? pair.0 : pair.1) }
            } else if token.contains(where: { $0.isKana }) || locale.hasPrefix("ja") && token.first?.isHan == true {
                zh = false
                result += romanize(token, locale: "ja_JP")
            } else if locale.hasPrefix("ko") && token.first?.isHan == true {
                zh = false
                result += romanize(token, locale: "ko_KR")
            } else if token.first?.isHan == true {
                zh = true
                expand(token)
            } else if token.first?.isLetter == true {
                zh = false
                if token.first?.isHangul == true { result += romanize(token, locale: "ko_KR") }
                else {
                    var word = english(token, tag: tags[index])
                    word.approximate = word.approximate || foreign
                    result.append(word)
                }
            } else if !["'", "\"", "“", "”", "「", "」", "『", "』", "`", "[", "]", "{", "}"].contains(token) {
                result += named(token)
            }
        }
        return result
    }

    static func number(_ input: String, zh: Bool, year: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: zh ? "zh_TW" : "en_US")
        formatter.numberStyle = .spellOut
        let digits = zh ? Array("零一二三四五六七八九").map(String.init) :
            ["zero","one","two","three","four","five","six","seven","eight","nine"]
        let join = zh ? "" : " "
        func spell(_ value: String, separate: Bool = false) -> String {
            if !separate, value.count <= 14, let n = Int64(value),
               let words = formatter.string(from: NSNumber(value: n)), !words.contains(where: { $0.isASCIIDigit }) { return words }
            return value.compactMap { $0.wholeNumberValue.map { digits[$0] } }.joined(separator: join)
        }
        var token = input.filter { !$0.isWhitespace && $0 != "," }
        if token.contains("⁄") {
            let pair = token.components(separatedBy: "⁄")
            return zh ? spell(pair[1]) + "分之" + spell(pair[0]) : spell(pair[0]) + " over " + spell(pair[1])
        }
        if token.contains("^") {
            let pair = token.components(separatedBy: "^")
            return zh ? spell(pair[0]) + "的" + spell(pair[1]) + "次方" : spell(pair[0]) + " to the power of " + spell(pair[1])
        }
        let fields = token.split(whereSeparator: { "-/:.".contains($0) }).map(String.init)
        if token.contains(":"), fields.count >= 2 {
            let hour = spell(fields[0])
            let minute = spell(fields[1], separate: fields[1].first == "0")
            if zh { return hour + "點" + (fields[1] == "00" ? "" : minute + "分") + (fields.count == 3 ? spell(fields[2]) + "秒" : "") }
            return hour + (fields[1] == "00" ? " o'clock" : " " + minute) + (fields.count == 3 ? " and " + spell(fields[2]) + " seconds" : "")
        }
        if fields.count == 3, fields[0].count == 4, let month = Int(fields[1]), (1...12).contains(month),
           let day = Int(fields[2]), (1...31).contains(day) {
            if zh { return spell(fields[0], separate: true) + "年" + spell(fields[1]) + "月" + spell(fields[2]) + "日" }
            let months = ["January","February","March","April","May","June","July","August","September","October","November","December"]
            let ordinals = ["", "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
                            "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth",
                            "eighteenth", "nineteenth", "twentieth"]
            let ordinal = day <= 20 ? ordinals[day] : day == 30 ? "thirtieth" :
                (day > 30 ? "thirty " : "twenty ") + ordinals[day % 10]
            return months[month-1] + " " + ordinal + " " + spell(fields[0])
        }
        if fields.count > 2 { return fields.map { spell($0, separate: $0.hasPrefix("0")) }.joined(separator: zh ? "點" : " dot ") }
        let currency = Self.currencies.keys.first { token.hasPrefix($0) }
        if let currency { token.removeFirst(currency.count) }
        let unit = Self.measures.keys.filter { token.hasSuffix($0) }.max { $0.count < $1.count }
        let numbers = token.filter { $0.isASCIIDigit || $0 == "." }.components(separatedBy: ".")
        let whole = numbers[0]
        var result = spell(whole, separate: year || whole.count > 1 && whole.first == "0")
        if numbers.count == 2 { result += (zh ? "點" : " point ") + spell(numbers[1], separate: true) }
        if token.hasSuffix("%") { result = zh ? "百分之" + result : result + " percent" }
        if let unit, let label = Self.measures[unit] {
            if zh && unit.hasPrefix("°") { result = String(label.0.dropLast()) + result + "度" }
            else { result += zh ? label.0 : " " + label.1 }
        }
        if let currency, let label = Self.currencies[currency] {
            if zh { result = label.0 == "新臺幣" ? label.0 + result + "元" : result + label.0 }
            else { result += " " + (token == "1" && label.1.hasSuffix("s") ? String(label.1.dropLast()) : label.1) }
        }
        return result
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIIWord: Bool { isASCII && (isLetter || isNumber) }
    var isHan: Bool {
        guard let v = unicodeScalars.first?.value else { return false }
        return (0x3400...0x9fff).contains(v) || (0xf900...0xfaff).contains(v) || (0x20000...0x3347f).contains(v) || v == 0x3007
    }
    var isKana: Bool { unicodeScalars.contains { (0x3040...0x30ff).contains($0.value) } }
    var isHangul: Bool { unicodeScalars.contains { (0xac00...0xd7af).contains($0.value) || (0x1100...0x11ff).contains($0.value) } }
}

// MARK: - Local word readings

private extension SpeechFrontend {
    /// The system word tokenizer provides regional compound readings. Preserve gaps so an
    /// unrecognized character cannot cause a whole phrase (or its neighbours) to vanish.
    func readings(_ text: String, locale: String) -> [(String, String?)] {
        let input = text as NSString
        let options = kCFStringTokenizerUnitWord | kCFStringTokenizerAttributeLatinTranscription
        guard let tokenizer = CFStringTokenizerCreate(nil, input, CFRangeMake(0, input.length), options,
                                                      Locale(identifier: locale) as CFLocale) else { return [(text,nil)] }
        var values = [(String, String?)]()
        var end = 0
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            if Task.isCancelled { return [] }
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.location >= end, range.length > 0 else { break }
            if range.location > end { values.append((input.substring(with: NSRange(location: end, length: range.location-end)), nil)) }
            let word = input.substring(with: NSRange(location: range.location, length: range.length))
            let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            values.append((word, latin))
            end = range.location + range.length
        }
        if end < input.length { values.append((input.substring(from: end), nil)) }
        return values
    }

    func syllable(_ source: String) -> String? {
        var text = ""
        var tone: String?
        for scalar in source.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars {
            let accent = [0x304:"1",0x301:"2",0x30c:"3",0x300:"4"][Int(scalar.value)]
            if let accent {
                guard tone == nil else { return nil }
                tone = accent
            } else if scalar == "\u{308}", text.last == "u" {
                text.removeLast()
                text += "v"
            } else if scalar == "\u{302}", text == "e" {
                text = "ie" // standalone ê (ㄝ) shares the pack's "ie" token
            } else { text.unicodeScalars.append(scalar) }
        }
        if let last = text.last, "12345".contains(last) {
            guard tone == nil else { return nil }
            tone = String(text.removeLast())
        }
        let initial = Self.initials.first { text.hasPrefix($0) } ?? ""
        var end = String(text.dropFirst(initial.count))
        if initial.isEmpty, end.hasPrefix("y") {
            end.removeFirst()
            if end.hasPrefix("u") { end = "v" + end.dropFirst() }
            else if !end.hasPrefix("i") { end = "i" + end }
        } else if initial.isEmpty, end.hasPrefix("w") {
            end.removeFirst()
            if end != "u" { end = "u" + end }
        } else if ["j","q","x"].contains(initial), end.hasPrefix("u") {
            end = "v" + end.dropFirst()
        } else if end == "i", ["zh","ch","sh","r","z","c","s"].contains(initial) {
            end = ["z","c","s"].contains(initial) ? "ii" : "iii"
        }
        end = ["iu":"iou","ui":"uei","un":"uen","ue":"ve"][end] ?? end
        guard !["y","w"].contains(text), !end.isEmpty, let final = lex.pinyin[end], !Self.initials.contains(end) else { return nil }
        return (lex.pinyin[initial] ?? "") + final + (tone ?? "5")
    }

    static let initials = ["zh","ch","sh","b","p","m","f","d","t","n","l","g","k","h","j","q","x","r","z","c","s"]

    /// ICU returns joined pinyin (e.g. compound words). Require a complete partition into
    /// one valid syllable per character. Memoization bounds ambiguous nasal/vowel splits.
    func splitReading(_ latin: String, count: Int) -> [String]? {
        guard (1...48).contains(count) else { return nil }
        let chars = latin.filter { !$0.isWhitespace && $0 != "'" && $0 != "-" }.map { $0 }
        var failed = Set<Int>()
        func search(_ start: Int, _ remaining: Int) -> [String]? {
            if remaining == 0 { return start == chars.count ? [] : nil }
            let size = chars.count - start
            let key = start * 49 + remaining
            guard size >= remaining, size <= remaining * 6, !failed.contains(key) else { return nil }
            for length in stride(from: min(6, size - remaining + 1), through: 1, by: -1) {
                let end = start + length
                guard let syllable = syllable(String(chars[start..<end])),
                      let rest = search(end, remaining - 1) else { continue }
                return [syllable] + rest
            }
            failed.insert(key)
            return nil
        }
        return search(0, count)
    }

    func taiwanPhones(_ reading: String) -> (phones: String, approximate: Bool)? {
        if let phones = syllable(reading) { return (phones, false) }
        // Rare Taiwanese finals absent from the installed acoustic vocabulary.
        guard let tone = reading.last, "12345".contains(tone),
              let substitute = ["yai":"ya", "yo":"you", "yuang":"yuan"][String(reading.dropLast())],
              let phones = syllable(substitute + String(tone)) else { return nil }
        return (phones, true)
    }

    func taiwanMandarin(_ text: String, overrides: [String: String]) -> [Unit] {
        var result = [Unit]()
        // Resolve each uninterrupted span once. Its readings already include
        // surface tones, so the legacy tone rules must not run a second time.
        let readings = MandarinSpeechFrontend.shared.readings(text, overrides: overrides)
        for (index, reading) in readings.enumerated() {
            if Task.isCancelled { return [] }
            if let sound = reading.pinyin.flatMap(taiwanPhones) {
                result.append(Unit(text: reading.text, phones: sound.phones, zh: true,
                                   approximate: reading.approximate || sound.approximate,
                                   startsWord: index == reading.wordRange.lowerBound))
            } else {
                result += mandarin(reading.text).map { unit in
                    var copy = unit
                    copy.approximate = true
                    return copy
                }
            }
        }
        return result
    }

    func mandarin(_ text: String) -> [Unit] {
        var result = [Unit]()
        for (word, latin) in readings(text, locale: "zh_TW") {
            if let latin, let sounds = splitReading(latin, count: word.count) {
                for (c,sound) in zip(word,sounds) { result.append(Unit(text: String(c), phones: sound, zh: true)) }
            } else {
                for c in word {
                    if let latin = String(c).applyingTransform(.mandarinToLatin, reverse: false), let sound = syllable(latin) {
                        result.append(Unit(text: String(c), phones: sound, zh: true, approximate: true))
                    } else { result += named(String(c)) }
                }
            }
        }
        // Apply connected-speech tones from the underlying following tone, never across a pause.
        for i in result.indices.dropLast() where result[i].zh && result[i+1].zh {
            let next = result[i+1].phones.last
            if result[i].phones.last == "3" && next == "3" || result[i].text == "不" && next == "4" {
                result[i].phones.replaceSubrange(result[i].phones.index(before: result[i].phones.endIndex)..., with: "2")
            } else if result[i].text == "一", i == 0 || result[i-1].text != "第",
                      !"零一二三四五六七八九年月日".contains(result[i+1].text), let next, next != "5" {
                result[i].phones.removeLast()
                result[i].phones += next == "4" ? "2" : "4"
            }
        }
        return result
    }

    func romanize(_ text: String, locale: String) -> [Unit] {
        var result = [Unit]()
        for (word, latin) in readings(text, locale: locale) {
            if locale.hasPrefix("ko"), let phones = Self.hangulPhones(word) {
                result.append(Unit(text: word, phones: phones, zh: false, approximate: true))
                continue
            }
            var reading = latin ?? word.applyingTransform(.toLatin, reverse: false) ?? ""
            if locale.hasPrefix("ja") {
                // CF tokenizes postpositions separately. Preserve vowel length
                // before Latin folding discards the macron.
                if word == "を" { reading = "o" }
                if !result.isEmpty && word == "は" { reading = "wa" }
                if !result.isEmpty && word == "へ" { reading = "e" }
                reading = reading.decomposedStringWithCanonicalMapping.replacingOccurrences(
                    of: #"([aeiou])\x{0304}"#, with: "$1$1", options: .regularExpression)
            }
            let letters = ascii(reading)
            if letters.isEmpty || reading.contains(where: { $0.isHan || $0.isKana || $0.isHangul }) {
                result += named(word)
                continue
            }
            let clusters = locale.hasPrefix("ja") ?
                ["sh":"ɕ","ch":"ʨ","ts":"ʦ","j":"ʥ","r":"ɾ","u":"ɯ","y":"j","fu":"ɸɯ",
                 "ou":"oː","oo":"oː","aa":"aː","ee":"eː","ii":"iː","uu":"ɯː","ei":"eː","ny":"ɲ"] :
                ["eo":"ʌ","eu":"ɯ","ae":"ɛ","ng":"ŋ","ch":"ʧ","j":"ʤ","r":"ɾ","y":"j"]
            result.append(Unit(text: word, phones: graphemes(letters, clusters: clusters), zh: false, approximate: true))
        }
        return result
    }
}

// MARK: - English morphology and out-of-vocabulary handling

private extension SpeechFrontend {
    // A device can lack the lexical-class model entirely. Resolve strong syntactic
    // contexts first, then use the local tagger for ambiguous positions. Readings are
    // always derived from the same inflection dictionary, regardless of OS assets.
    static let determiners: Set<String> = ["a", "an", "the", "this", "that", "these", "those",
        "my", "your", "his", "her", "its", "our", "their", "each", "every", "any", "some"]
    static let verbIntroducers: Set<String> = ["to", "please", "can", "could", "may", "might",
        "must", "should", "shall", "will", "would", "do", "does", "did", "don't", "doesn't",
        "didn't", "can't", "won't", "wouldn't", "shouldn't", "couldn't", "i", "we", "you", "they"]
    static let canTagEnglish = NLTagger.availableTagSchemes(for: .word, language: .english).contains(.lexicalClass)

    func lexicalClasses(_ words: [String]) -> [Int: NLTag] {
        guard words.count > 1, words.contains(where: { $0.first?.isASCIIWord == true && $0.first?.isLetter == true }) else { return [:] }
        let source = words.joined(separator: " ")
        let tagger = Self.canTagEnglish ? NLTagger(tagSchemes: [.lexicalClass]) : nil
        tagger?.string = source
        tagger?.setLanguage(.english, range: source.startIndex..<source.endIndex)
        var result = [Int: NLTag]()
        var offset = 0
        for (index, word) in words.enumerated() {
            if Task.isCancelled { break }
            defer { offset += word.utf16.count + 1 }
            guard word.first?.isASCIIWord == true, word.first?.isLetter == true else { continue }
            let previous = index > 0 ? words[index - 1].lowercased() : ""
            let next = index + 1 < words.count ? words[index + 1].lowercased() : ""
            if Self.determiners.contains(word.lowercased()) && next.first?.isLetter == true {
                result[index] = .determiner
            } else if Self.determiners.contains(previous) {
                result[index] = .noun
            } else if Self.verbIntroducers.contains(previous) ||
                        (index == 0 || [".", "!", "?"].contains(previous)) && Self.determiners.contains(next) {
                result[index] = .verb
            } else if let tagger {
                result[index] = tagger.tag(at: String.Index(utf16Offset: offset, in: source), unit: .word, scheme: .lexicalClass).0
            }
        }
        return result
    }

    /// Recover verb readings from inflected entries when they retain the same consonant
    /// frame as the headword. This also handles stress shifts without a list of exceptions.
    func verb(_ word: String, base: String) -> String? {
        let stem = word.hasSuffix("e") ? String(word.dropLast()) : word
        func frame(_ phones: String) -> String {
            phones.filter { "bdfɡhʤklmnpɹʃtʧvwxzθðʒŋs".contains($0) }.replacingOccurrences(of: "z", with: "s")
        }
        for spelling in [stem, stem + stem.suffix(1), word] {
            guard let form = lex.words[spelling + "ing"], form.hasSuffix("ɪŋ") else { continue }
            let sound = String(form.dropLast(2))
            if !sound.isEmpty, frame(sound) == frame(base) { return sound }
        }
        return nil
    }

    func ascii(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased().filter { $0.isASCII && $0.isLetter }
    }

    func english(_ word: String, tag: NLTag? = nil) -> Unit {
        func unit(_ sound: String, guessed: Bool = false) -> Unit {
            Unit(text: word, phones: sound, zh: false, approximate: guessed)
        }
        let lower = word.lowercased()
        let plain = ascii(word)
        if plain.isEmpty || word.contains(where: { !$0.isASCII && $0.isLetter && ascii(String($0)).isEmpty }) {
            if let transliteration = word.applyingTransform(.toLatin, reverse: false),
               transliteration.allSatisfy({ !$0.isLetter || $0.isASCII || !ascii(String($0)).isEmpty || $0.unicodeScalars.first?.properties.generalCategory == .modifierLetter }),
               !ascii(transliteration).isEmpty {
                return unit(graphemes(ascii(transliteration)), guessed: true)
            }
            return unit(named(word).map(\.phones).joined(separator: " "), guessed: true)
        }
        let capitals = word == word.uppercased() && plain.count > 1
        if word.contains(".") || capitals && (lex.words[word] == nil || plain.count == 2 && lex.words[word] == lex.words[lower]) {
            return unit(spell(plain))
        }
        if let known = lex.words[word] ?? lex.words[lower] ?? lex.words[plain] {
            if tag == .verb, let inflected = verb(lower, base: known) { return unit(inflected) }
            if tag == .determiner, known == "A" || known == "ˈA" { return unit("ə") }
            return unit(known)
        }
        // Camel case preserves the boundaries of names, acronyms and code identifiers.
        if word.count <= 80 {
            let split = word.replacingOccurrences(of: #"(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])"#,
                                                 with: " ", options: .regularExpression)
            if split != word {
                return unit(split.split(separator: " ").map { english(String($0)).phones }.joined(separator: " "), guessed: true)
            }
            for suffix in ["'s", "s", "ed", "ing"] where lower.hasSuffix(suffix) {
                let stem = String(lower.dropLast(suffix.count))
                guard stem.count > 1, let root = lex.words[stem] ?? lex.words[stem+"e"], let last = root.last else { continue }
                let end: String
                if suffix == "ing" { end = "ɪŋ" }
                else if suffix == "ed" { end = "td".contains(last) ? "ᵻd" : "pkfθsʃʧ".contains(last) ? "t" : "d" }
                else { end = "szʃʒʧʤ".contains(last) ? "ᵻz" : "ptkfθ".contains(last) ? "s" : "z" }
                return unit(root + end, guessed: true)
            }
        }
        if !plain.contains(where: { "aeiouy".contains($0) }) { return unit(spell(plain), guessed: true) }
        return unit(graphemes(plain), guessed: true)
    }

    func spell(_ letters: String) -> String {
        let names = ["A","bi","si","di","i","ɛf","ʤi","Aʧ","I","ʤA","kA","ɛl","ɛm","ɛn","O","pi","kju","ɑɹ","ɛs","ti","ju","vi","dʌbəlju","ɛks","wI","zi"]
        return letters.utf8.map { names[Int($0) - 97] }.joined(separator: " ")
    }

    static let englishClusters = ["tion":"ʃən","sion":"ʒən","tch":"ʧ","igh":"I","ph":"f","ch":"ʧ","sh":"ʃ","th":"θ","ng":"ŋ",
                                  "ck":"k","qu":"kw","ee":"i","ea":"i","ai":"A","ay":"A","ou":"W","oi":"Y","oa":"O","oo":"u",
                                  "er":"ɚ","or":"ɔɹ","ar":"ɑɹ","ce":"sɛ","ci":"sɪ","cy":"si","a":"æ","i":"ɪ","e":"ɛ","o":"ɑ",
                                  "u":"ʌ","r":"ɹ","y":"i","j":"ʤ"]
    func graphemes(_ letters: String, clusters: [String:String] = englishClusters) -> String {
        var tail = letters[...]
        var output = ""
        while let first = tail.first {
            if Task.isCancelled { return "" }
            var consumed = 1
            var phones = ["g":"ɡ","x":"ks","c":"k","q":"k"][String(first)] ?? String(first)
            for width in stride(from: 4, through: 1, by: -1) {
                let part = tail.prefix(width)
                if part.count == width, let match = clusters[String(part)] {
                    consumed = width
                    phones = match
                    break
                }
            }
            output += phones
            tail = tail.dropFirst(consumed)
        }
        return output
    }

    /// Last resort for unknown symbols, emoji, and unsupported scripts. Spell a Unicode
    /// name or scalar identifier, keeping the original text and approximate flag.
    func named(_ value: String) -> [Unit] {
        value.unicodeScalars.compactMap { scalar -> Unit? in
            guard !scalar.properties.isDefaultIgnorableCodePoint, !scalar.properties.isWhitespace else { return nil }
            let label = scalar.properties.name ?? "unicode " + String(scalar.value, radix: 16)
            let parts = label.lowercased().split(whereSeparator: { !$0.isASCIIWord })
            var sounds = [String]()
            for part in parts {
                if let known = lex.words[String(part)] { sounds.append(known) }
                else if part.contains(where: { $0.isASCIIDigit }) {
                    for c in part {
                        if let n = c.wholeNumberValue { sounds.append(["zɪɹO","wʌn","tu","θɹi","fɔɹ","fIv","sɪks","sɛvən","At","nIn"][n]) }
                        else { sounds.append(spell(String(c))) }
                    }
                } else { sounds.append(graphemes(String(part))) }
            }
            return Unit(text: String(scalar), phones: sounds.joined(separator: " "), zh: false, approximate: true)
        }
    }
}
