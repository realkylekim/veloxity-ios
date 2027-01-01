import Foundation
import NaturalLanguage

/// Names a conversation from all of it, not from how it happened to start.
/// Everything here runs on the device. A language model may phrase the title,
/// but these rules decide when to look again, what it reads, and whether its
/// answer describes the conversation. They also name it when there is no model.
enum ConversationTitles {
    struct Passage: Equatable {
        let user: Bool
        let text: String
    }
    struct Digest {
        let opening: String
        let topics: [String]
        let recent: [Passage]
        let user: String

        /// What a model reads: the start, what kept coming up, and the latest turns.
        var prompt: String {
            var parts = ["First message: " + opening]
            if !topics.isEmpty { parts.append("Subjects across the whole conversation: " + topics.joined(separator: ", ")) }
            if !recent.isEmpty {
                parts.append("Latest messages:\n" + recent.map { ($0.user ? "Person: " : "Assistant: ") + $0.text }.joined(separator: "\n"))
            }
            return parts.joined(separator: "\n")
        }
    }

    // MARK: When

    /// Early titles are checked soon. A long conversation changes subject less
    /// often, so each look waits for half as much again to be said.
    static func due(turns count: Int, named mark: Int?) -> Bool {
        guard let mark else { return count > 1 }
        return mark > 0 && mark <= count && count - mark >= max(4, mark / 2)
    }

    /// True when the title says nothing about what was discussed since it was given.
    static func drifted(_ title: String, passages: [Passage], since mark: Int) -> Bool {
        let fresh = topics(in: Array(passages.dropFirst(min(mark, passages.count))), limit: 4)
        guard !fresh.isEmpty else { return false }
        return !fresh.contains { shares($0, with: title) }
    }

    // MARK: What

    static func digest(_ passages: [Passage]) -> Digest? {
        guard let first = passages.first(where: { $0.user && !$0.text.isEmpty }) else { return nil }
        func clip(_ text: String, _ length: Int) -> String {
            let flat = readable(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return flat.count > length ? String(flat.prefix(length)) + "…" : flat
        }
        let latest = passages.count > 2 ? passages.suffix(4) : passages.dropFirst()
        return Digest(opening: clip(first.text, 220), topics: topics(in: passages, limit: 7),
                      recent: latest.map { Passage(user: $0.user, text: clip($0.text, 180)) },
                      user: passages.last { $0.user }?.text ?? first.text)
    }

    /// A title made of the conversation's own words.
    static func local(_ passages: [Passage]) -> String? {
        guard let first = passages.first(where: { $0.user && !$0.text.isEmpty }) else { return nil }
        let asked = passages.filter { $0.user && !$0.text.isEmpty }
        let subjects = topics(in: passages, limit: 3)
        // One short request already names itself once the pleasantries are gone.
        let plain = provisional(first.text, limit: 34)
        if asked.count == 1, !plain.hasSuffix("…") { return plain }
        guard let lead = subjects.first else { return plain }
        var title = lead
        let separator = han(lead) ? "、" : ", "
        for next in subjects.dropFirst() where !shares(next, with: title) {
            guard (title + separator + next).count <= 38 else { continue }
            title += separator + next
            if asked.count < 3 || han(lead) { break }
        }
        return capitalized(title)
    }

    /// The name shown while the first reply is on its way.
    static func provisional(_ raw: String, limit: Int = 44) -> String {
        let text = readable(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var kept = text
        var trimmed = true
        while trimmed {
            trimmed = false
            if let range = kept.range(of: openers, options: .regularExpression), range.lowerBound == kept.startIndex,
               kept.distance(from: range.upperBound, to: kept.endIndex) >= 2 {
                kept = String(kept[range.upperBound...])
                trimmed = true
            }
        }
        if let end = kept.firstIndex(where: { "。！？?!\n".contains($0) }), kept.distance(from: kept.startIndex, to: end) >= 2 {
            kept = String(kept[..<end])
        }
        kept = kept.trimmingCharacters(in: CharacterSet(charactersIn: " ,.，、；;:：…。?？!！"))
        if han(kept), kept.count > 3 { kept = kept.replacingOccurrences(of: "(嗎|吗|呢|吧|啊|呀)$", with: "", options: .regularExpression) }
        if kept.isEmpty { kept = text.isEmpty ? raw : text }
        if kept.count > limit {
            var short = String(kept.prefix(limit))
            if !han(short), let space = short.lastIndex(of: " "), short.distance(from: short.startIndex, to: space) > limit / 2 {
                short = String(short[..<space])
            }
            kept = short.trimmingCharacters(in: CharacterSet(charactersIn: " ,，、;；:：")) + "…"
        }
        return capitalized(kept)
    }

    // MARK: Whether to accept

    /// A model's title must be about this conversation and add something to
    /// the first message, rather than repeat its opening words.
    static func accepts(_ title: String, for passages: [Passage]) -> Bool {
        guard let first = passages.first(where: { $0.user && !$0.text.isEmpty }) else { return false }
        let name = plain(title), start = plain(first.text)
        if start.hasPrefix(name), Double(start.count) > Double(name.count) * 1.3 { return false }
        let everything = plain(passages.map(\.text).joined(separator: " "))
        return words(in: title).contains { word in
            let root = han(word.text) ? String(word.text.prefix(2)) : String(word.text.lowercased().prefix(4))
            return root.count > 1 && everything.contains(root)
        }
    }

    // MARK: Subjects

    private struct Word {
        let text: String
        let range: Range<String.Index>
        let noun: Bool
        let describes: Bool
    }

    /// Subjects ranked by how many separate turns bring them up. The person's
    /// own words count most, later turns count more, and a single long answer
    /// cannot outvote the questions.
    static func topics(in passages: [Passage], limit: Int) -> [String] {
        guard !passages.isEmpty, limit > 0 else { return [] }
        var score: [String: Double] = [:], shown: [String: String] = [:], turns: [String: Set<Int>] = [:], order: [String: Int] = [:], joined = Set<String>()
        // The first exchange and the last forty turns are plenty, and bound the work.
        let window = passages.count > 42 ? Array(passages.prefix(2) + passages.suffix(40)) : passages
        for (index, passage) in window.enumerated() {
            let text = String(readable(passage.text).prefix(1200))
            let recency = 0.65 + 0.35 * Double(index + 1) / Double(window.count)
            var seen = Set<String>()
            let runs = compounds(in: text)
            joined.formUnion(runs)
            for phrase in phrases(in: text) + runs {
                let key = phrase.lowercased()
                guard seen.insert(key).inserted else { continue }
                if order[key] == nil { order[key] = order.count; shown[key] = phrase }
                turns[key, default: []].insert(index)
                let length = han(phrase) ? min(1.7, 0.6 + 0.2 * Double(phrase.count)) : phrase.contains(" ") ? 1.35 : 1
                score[key, default: 0] += (passage.user ? 1 : 0.34) * recency * length
            }
        }
        for (key, seen) in turns {
            // A run of several words in these scripts is only a guess until it comes up twice.
            if joined.contains(key), seen.count < 2 { score[key] = nil } else { score[key]! *= 1 + 0.45 * Double(seen.count - 1) }
        }
        let ranked = score.keys.sorted { (score[$0]!, order[$1]!) > (score[$1]!, order[$0]!) }
        var result: [String] = []
        for key in ranked where result.count < limit {
            guard let name = shown[key], !result.contains(where: { shares(name, with: $0) }) else { continue }
            result.append(name)
        }
        return result
    }

    private static func phrases(in text: String) -> [String] {
        let list = words(in: text)
        var result: [String] = []
        var start = 0
        while start < list.count {
            guard list[start].noun || list[start].describes else { start += 1; continue }
            var end = start
            while end + 1 < list.count, end - start < 2, list[end + 1].noun || list[end + 1].describes,
                  adjoining(text[list[end].range.upperBound..<list[end + 1].range.lowerBound], han: han(list[end].text)) { end += 1 }
            while end > start, !list[end].noun { end -= 1 }
            if list[end].noun {
                let whole = String(text[list[start].range.lowerBound..<list[end].range.upperBound])
                if !han(whole) || whole.count <= 8 { result.append(whole) }
                // A long phrase rarely repeats word for word. Its last noun does.
                if end > start { result.append(list[end].text) }
                if han(whole) { result += list[start..<end].map(\.text) }
            }
            start = end + 1
        }
        return result.filter { han($0) ? $0.count >= 2 : $0.count >= 3 }
    }

    /// Chinese, Japanese and Korean compounds the tokenizer splits, joined back at word boundaries.
    private static func compounds(in text: String) -> [String] {
        guard han(text) else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var run: [String] = [], result: [String] = [], last = text.startIndex
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            let usable = han(word) && !ignored.contains(word) && !hiragana(word) && !word.contains { particles.contains($0) }
            if !usable || range.lowerBound != last { run = [] }
            last = range.upperBound
            guard usable else { return true }
            run.append(word)
            for size in 2...4 where size <= run.count {
                let whole = run.suffix(size).joined()
                if whole.count <= 8 { result.append(whole) }
            }
            return true
        }
        return result
    }

    private static func adjoining(_ gap: Substring, han: Bool) -> Bool { han ? gap.isEmpty : gap == " " || gap == "-" }

    private static func words(in text: String) -> [Word] {
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .nameType])
        tagger.string = text
        var result: [Word] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation, .omitOther]) { tag, range in
            let word = String(text[range]), low = word.lowercased()
            guard !ignored.contains(low), word.contains(where: \.isLetter) else { return true }
            if han(word) {
                // The system has no parts of speech for these scripts, only words.
                guard word.count > 1, !hiragana(word), !word.contains(where: { particles.contains($0) }) else { return true }
                result.append(Word(text: word, range: range, noun: true, describes: false))
                return true
            }
            let named = tagger.tag(at: range.lowerBound, unit: .word, scheme: .nameType).0
            let name = named == .personalName || named == .placeName || named == .organizationName
            let known = tag != nil && tag != .otherWord
            result.append(Word(text: word, range: range, noun: name || tag == .noun || (!known && word.count > 3),
                               describes: tag == .adjective))
            return true
        }
        return result
    }

    // MARK: Text

    private static func shares(_ a: String, with b: String) -> Bool {
        let first = plain(a), second = plain(b)
        if first.contains(second) || second.contains(first) { return true }
        func roots(_ text: String) -> Set<String> {
            Set(words(in: text).map { han($0.text) ? $0.text : String($0.text.lowercased().prefix(5)) })
        }
        return !roots(a).isDisjoint(with: roots(b))
    }
    private static func plain(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
    static func han(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30ff).contains($0.value) || (0x3400...0x9fff).contains($0.value) || (0xac00...0xd7af).contains($0.value) }
    }
    private static func hiragana(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { (0x3040...0x309f).contains($0.value) } }
    private static func capitalized(_ text: String) -> String {
        guard let first = text.first, first.isLowercase, !(text.dropFirst().first?.isUppercase ?? false) else { return text }
        return first.uppercased() + text.dropFirst()
    }
    /// Code, links and quoted material are what a message carries, not what it is about.
    private static func readable(_ text: String) -> String {
        var value = text.replacingOccurrences(of: #"(?s)<think>.*?(</think>|$)"#, with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: #"(?s)```.*?(```|$)"#, with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: #"(?m)^\s*(>|#{1,6}|[-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)
        return value.replacingOccurrences(of: "[*_`|]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let openers = #"(?i)^((hi|hey|hello|ok|okay|so|well|thanks|please|sorry)\b[ ,.!]*|((can|could|would|will) you (please |maybe |also )?(help me (to |with )?|tell me |show me |give me |explain |write me )?)|i('d| would) (like|love) (you )?to |i (want|need) (you )?to |i need (some )?help (with |to )?|help me (to |with )?|(do|can) you know (if |how )?|(你好|您好|嗨|哈囉|早安|晚安)[ ，,！!。]*|(請問|请问|麻煩你|麻烦你|麻煩|麻烦|請|请)(你)?|(可以|可不可以|能不能|能否|可否)(請|请)?(你|您)?(幫我|帮我|幫忙|帮忙|告訴我|告诉我)?|(幫我|帮我|幫忙|帮忙)|我(想要|想|需要|要)(你)?(幫我|帮我|知道|問|问|請你|请你)?)"#
    private static let particles = Set("的了吗嗎呢吧啊呀喔哦我你您他她它們们這这那哪是在有和與与或也都很就還还不沒没把被讓让給给會会能可要想請请幫帮怎麼么什甚誰谁")
    private static let ignored = Set("""
    a an the and or but if then than that this these those it its is are was were be been being am do does did done have has had i you he she we they me him her us them my your his our their mine yours \
    of in on at to for from with without by about into over under again more most some any all each few no not only own same so too very can will just should would could may might must \
    what which who whom when where why how here there now today tomorrow yesterday please thanks thank yes ok okay sure hello hi hey help need want like know think make made get got give show tell let use using used \
    thing things way ways lot bit kind sort something anything everything nothing someone one ones two three first second last next good great nice best better new old many much people person time times day days example examples \
    question questions answer answers idea ideas option options message messages conversation chat part parts point points step steps case cases \
    可以 如何 怎樣 怎样 為什麼 为什么 因為 因为 所以 但是 不過 不过 如果 或者 以及 還有 还有 現在 现在 今天 明天 昨天 一下 一個 一个 一些 這個 这个 那個 那个 我們 我们 你們 你们 他們 他们 自己 需要 想要 知道 覺得 觉得 應該 应该 謝謝 谢谢 你好 您好 \
    東西 东西 問題 问题 事情 時候 时候 比較 比较 非常 真的 其實 其实 已經 已经 開始 开始 進行 进行 使用 提供 建議 建议 推薦 推荐 告訴 告诉 其他 另外 例如 比如 所有 每個 每个 哪些 哪個 哪个 附近 一直 避免 改用 良好 好吃 好玩 適合 适合 第一 第二 第三 第四 看看 試試 试试 請問 请问 當然 当然 多少 幾個 几个 兩個 两个 三個 三个 \
    です ます する した して いる ある ない こと もの それ これ あれ から まで ので ため よう とても ください 教え 教えて お願い しま 사람 것 수 있는 하는 그리고 어떻게 무엇 알려줘 해줘
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}
