import Foundation

struct Candidate:Equatable,Hashable {
    enum Kind { case word, sentence, prediction, raw, correction, phrase, emoji }
    let text:String
    /// How much of what was typed this uses up, in characters of the composition.
    var consumed:Int
    var cost:Int
    var kind:Kind = .word
}

/// Turns keys into text that is still being decided. It knows nothing about
/// documents, views or learning.
protocol Composition {
    /// False when the key does not belong here, so it is typed as it is.
    mutating func insert(_ key:String) -> Bool
    mutating func delete()
    /// Drops the characters a candidate has used.
    mutating func consume(_ count:Int)
    var isEmpty:Bool { get }
    /// What the text field shows while composing.
    var display:String { get }
    /// What gets typed when nobody picks a candidate, such as Latin letters.
    var raw:String { get }
}

// MARK: Bopomofo

struct BopomofoComposition:Composition {
    struct Slot { var sound = "", tone:Int? = nil }
    private(set) var typed = ""
    static let tones:[Character:Int] = ["ˉ":1,"ˊ":2,"ˇ":3,"ˋ":4,"˙":5]
    private static let onsets = Set("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙ"), medials = Set("ㄧㄨㄩ")
    private static func rank(_ c:Character) -> Int { tones[c] != nil ? 3 : onsets.contains(c) ? 0 : medials.contains(c) ? 1 : 2 }

    /// The symbols always come in order, so a step back starts the next syllable.
    static func slots(_ text:String) -> [(slot:Slot,end:Int)] {
        var found:[(slot:Slot,end:Int)] = []
        var last = 4
        for (index,c) in text.enumerated() {
            let here = rank(c)
            if here <= last { found.append((Slot(),index)) }
            if here == 3 { found[found.count - 1].slot.tone = tones[c] } else { found[found.count - 1].slot.sound.append(c) }
            found[found.count - 1].end = index + 1
            last = here == 3 ? 4 : here
        }
        return found
    }
    mutating func insert(_ key:String) -> Bool {
        guard key.count == 1, let c = key.first else { return false }
        if let _ = Self.tones[c] {
            guard let last = typed.last, Self.tones[last] == nil else { return false }
        } else if !Self.onsets.contains(c), !Self.medials.contains(c), !"ㄚㄛㄜㄝㄞㄟㄠㄡㄢㄣㄤㄥㄦ".contains(c) { return false }
        guard typed.count < 40 else { return true }
        typed.append(c)
        return true
    }
    mutating func delete() { if !typed.isEmpty { typed.removeLast() } }
    mutating func consume(_ count:Int) { typed.removeFirst(min(count,typed.count)) }
    var isEmpty:Bool { typed.isEmpty }
    var display:String { typed.replacingOccurrences(of:"ˉ",with:"") }
    var raw:String { display }
}

// MARK: Letters that spell something else: Pinyin, Jyutping, Cangjie, Quick

struct LetterComposition:Composition {
    var limit = 48
    /// Cangjie shows the radicals its letters stand for.
    var labels:[Character:Character] = [:]
    private(set) var typed = ""
    mutating func insert(_ key:String) -> Bool {
        guard key.count == 1, let c = key.first, c.isASCII, c.isLetter || (c == "'" && !typed.isEmpty && labels.isEmpty) else { return false }
        guard typed.count < limit else { return true }
        typed.append(contentsOf:key)
        return true
    }
    mutating func delete() { if !typed.isEmpty { typed.removeLast() } }
    mutating func consume(_ count:Int) {
        typed.removeFirst(min(count,typed.count))
        while typed.first == "'" { typed.removeFirst() }
    }
    var isEmpty:Bool { typed.isEmpty }
    var display:String { labels.isEmpty ? typed : String(typed.lowercased().map { labels[$0] ?? $0 }) }
    var raw:String { typed }
    static let radicals:[Character:Character] = Dictionary(uniqueKeysWithValues:zip("abcdefghijklmnopqrstuvwxyz","日月金木水火土竹戈十大中一弓人心手口尸廿山女田難卜重"))
}

// MARK: Kana

struct KanaComposition:Composition {
    private(set) var kana = ""
    /// Letters that do not make a syllable yet.
    private(set) var tail = ""
    var romaji = false
    static let small:[Character:Character] = ["あ":"ぁ","い":"ぃ","う":"ぅ","え":"ぇ","お":"ぉ","つ":"っ","や":"ゃ","ゆ":"ゅ","よ":"ょ","わ":"ゎ"]
    static let voiced:[Character:Character] = Dictionary(uniqueKeysWithValues:zip("かきくけこさしすせそたちつてとはひふへほう","がぎぐげござじずぜぞだぢづでどばびぶべぼゔ"))
    static let plosive:[Character:Character] = Dictionary(uniqueKeysWithValues:zip("はひふへほ","ぱぴぷぺぽ"))

    private static let table:[String:String] = {
        var out:[String:String] = [:]
        func row(_ onset:String,_ kana:String) { for (v,k) in zip("aiueo",kana.split(separator:" ",omittingEmptySubsequences:false)) where k != "-" { out[onset + String(v)] = String(k) } }
        for (onset,kana) in [("","あ い う え お"),("k","か き く け こ"),("s","さ し す せ そ"),("t","た ち つ て と"),("n","な に ぬ ね の"),("h","は ひ ふ へ ほ"),
            ("m","ま み む め も"),("y","や い ゆ いぇ よ"),("r","ら り る れ ろ"),("l","ぁ ぃ ぅ ぇ ぉ"),("x","ぁ ぃ ぅ ぇ ぉ"),("w","わ うぃ う うぇ を"),("g","が ぎ ぐ げ ご"),("z","ざ じ ず ぜ ぞ"),("d","だ ぢ づ で ど"),
            ("b","ば び ぶ べ ぼ"),("p","ぱ ぴ ぷ ぺ ぽ"),("v","ゔぁ ゔぃ ゔ ゔぇ ゔぉ"),("f","ふぁ ふぃ ふ ふぇ ふぉ"),("j","じゃ じ じゅ じぇ じょ"),("c","か し く せ こ"),
            ("ky","きゃ きぃ きゅ きぇ きょ"),("sy","しゃ しぃ しゅ しぇ しょ"),("sh","しゃ し しゅ しぇ しょ"),("ty","ちゃ ちぃ ちゅ ちぇ ちょ"),("ch","ちゃ ち ちゅ ちぇ ちょ"),("cy","ちゃ ちぃ ちゅ ちぇ ちょ"),
            ("ny","にゃ にぃ にゅ にぇ にょ"),("hy","ひゃ ひぃ ひゅ ひぇ ひょ"),("my","みゃ みぃ みゅ みぇ みょ"),("ry","りゃ りぃ りゅ りぇ りょ"),("gy","ぎゃ ぎぃ ぎゅ ぎぇ ぎょ"),
            ("zy","じゃ じぃ じゅ じぇ じょ"),("jy","じゃ じぃ じゅ じぇ じょ"),("dy","ぢゃ ぢぃ ぢゅ ぢぇ ぢょ"),("by","びゃ びぃ びゅ びぇ びょ"),("py","ぴゃ ぴぃ ぴゅ ぴぇ ぴょ"),
            ("ts","つぁ つぃ つ つぇ つぉ"),("th","てゃ てぃ てゅ てぇ てょ"),("dh","でゃ でぃ でゅ でぇ でょ"),("ly","ゃ ぃ ゅ ぇ ょ"),("xy","ゃ ぃ ゅ ぇ ょ"),("q","くぁ くぃ く くぇ くぉ")] { row(onset,kana) }
        out["ltu"] = "っ"; out["xtu"] = "っ"; out["-"] = "ー"
        return out
    }()
    private static let starts:Set<String> = Set(table.keys.flatMap { key in (1..<max(2,key.count)).map { String(key.prefix($0)) } })

    mutating func insert(_ key:String) -> Bool {
        guard key.count == 1, let c = key.first else { return false }
        if key == "゛゜小" { return false }
        if romaji, c.isASCII, c.isLetter || c == "-" || (c == "'" && tail.first == "n") {
            if c == "'" { kana += "ん"; tail = ""; return true }
            tail += key.lowercased()
            settle()
            return true
        }
        guard let scalar = c.unicodeScalars.first, (0x3041...0x3096).contains(scalar.value) || c == "ー" else { return false }
        kana.append(c)
        return true
    }
    private mutating func settle() {
        while !tail.isEmpty {
            if tail.hasPrefix("nn"), tail.count > 2 { kana += "ん"; tail.removeFirst("aiueoy".contains(tail.last!) ? 1 : 2); continue }
            if let hit = Self.table[tail] { kana += hit; tail = ""; return }
            if Self.starts.contains(tail) || tail == "tc" { return }
            let first = tail.first!
            // "nn" already sounds like ん, but the second n may still start な to の.
            if tail == "nn" { return }
            if tail.count > 1, first == "n", !"aiueoyn".contains(tail[tail.index(after:tail.startIndex)]) { kana += "ん"; tail.removeFirst(); continue }
            if tail.hasPrefix("tch") { kana += "っ"; tail.removeFirst(); continue }
            if tail.count > 1, first == tail[tail.index(after:tail.startIndex)] { kana += "っ"; tail.removeFirst(); continue }
            kana.append(first); tail.removeFirst()
        }
    }
    /// Steps the last kana through its small and voiced forms.
    mutating func modify() -> Bool {
        guard tail.isEmpty, let last = kana.last else { return false }
        let forms = Self.forms(last)
        guard forms.count > 1, let at = forms.firstIndex(of:last) else { return false }
        kana.removeLast(); kana.append(forms[(at + 1) % forms.count])
        return true
    }
    static func forms(_ c:Character) -> [Character] {
        let base = voiced.first { $0.value == c }?.key ?? plosive.first { $0.value == c }?.key ?? small.first { $0.value == c }?.key ?? c
        return [base] + [small[base],voiced[base],plosive[base]].compactMap { $0 }
    }
    mutating func delete() { if !tail.isEmpty { tail.removeLast() } else if !kana.isEmpty { kana.removeLast() } }
    mutating func consume(_ count:Int) {
        if count >= kana.count { tail = "" }
        kana.removeFirst(min(count,kana.count))
    }
    /// The reading to look up. A single n at the end already sounds like ん.
    var reading:String { kana + (tail == "n" || tail == "nn" ? "ん" : "") }
    var isEmpty:Bool { kana.isEmpty && tail.isEmpty }
    var display:String { kana + tail }
    var raw:String { reading + (tail == "n" || tail == "nn" ? "" : tail) }
}

// MARK: Hangul

/// Two-set input. The last syllable stays open until the next one starts.
struct HangulComposition:Composition {
    private static let leads = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    private static let vowels = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    private static let tails:[Character?] = [nil] + Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ").map(Optional.init)
    private static let joined:[String:Character] = ["ㅗㅏ":"ㅘ","ㅗㅐ":"ㅙ","ㅗㅣ":"ㅚ","ㅜㅓ":"ㅝ","ㅜㅔ":"ㅞ","ㅜㅣ":"ㅟ","ㅡㅣ":"ㅢ",
        "ㄱㅅ":"ㄳ","ㄴㅈ":"ㄵ","ㄴㅎ":"ㄶ","ㄹㄱ":"ㄺ","ㄹㅁ":"ㄻ","ㄹㅂ":"ㄼ","ㄹㅅ":"ㄽ","ㄹㅌ":"ㄾ","ㄹㅍ":"ㄿ","ㄹㅎ":"ㅀ","ㅂㅅ":"ㅄ"]
    private var keys:[Character] = []

    /// Rebuilds the text from the keys. A word is short, and going back is then exact.
    static func compose(_ keys:[Character]) -> String {
        var out = "", lead:Character?, vowel:Character?, tail:Character?
        func flush() {
            if let l = lead.flatMap({ leads.firstIndex(of:$0) }), let v = vowel.flatMap({ vowels.firstIndex(of:$0) }) {
                let t = tails.firstIndex(of:tail) ?? 0
                out.unicodeScalars.append(UnicodeScalar(UInt32(0xAC00 + (l * 21 + v) * 28 + t))!)
            } else { for c in [lead,vowel,tail].compactMap({ $0 }) { out.append(c) } }
            lead = nil; vowel = nil; tail = nil
        }
        for c in keys {
            if vowels.contains(c) {
                if let t = tail {
                    // The consonant below moves up to start the next syllable.
                    if let pair = joined.first(where:{ $0.value == t && !vowels.contains($0.value) })?.key {
                        tail = pair.first; flush(); lead = pair.last
                    } else { tail = nil; flush(); lead = t }
                    vowel = c
                } else if let v = vowel {
                    if let both = joined[String([v,c])] { vowel = both } else { flush(); vowel = c }
                } else { vowel = c }
            } else if lead == nil, vowel == nil { lead = c }
            else if lead != nil, vowel != nil {
                if let t = tail {
                    if let both = joined[String([t,c])] { tail = both } else { flush(); lead = c }
                } else if tails.contains(c) { tail = c } else { flush(); lead = c }
            } else { flush(); lead = c }
        }
        flush()
        return out
    }
    mutating func insert(_ key:String) -> Bool {
        guard key.count == 1, let c = key.first, Self.vowels.contains(c) || Self.leads.contains(c) else { return false }
        keys.append(c)
        return true
    }
    mutating func delete() { if !keys.isEmpty { keys.removeLast() } }
    mutating func consume(_ count:Int) { keys = [] }
    var isEmpty:Bool { keys.isEmpty }
    var display:String { Self.compose(keys) }
    var raw:String { display }
}
