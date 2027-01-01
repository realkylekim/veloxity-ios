import Foundation

/// Every emoji the system font can draw, found by meaning in the languages of the app or by its English name.
struct EmojiIndex:Sendable {
    struct Item:Sendable { let text:String, group:Int, name:String }
    private struct Topic:Decodable { let emoji:[String], words:[String] }
    static let shared = EmojiIndex()
    let items:[Item]
    private let topics:[(emoji:[String],words:[String])]

    init(list:URL? = LexiconStore.url("Emoji","txt"),words:URL? = LexiconStore.url("EmojiWords","json")) {
        items = list.flatMap { try? String(contentsOf:$0,encoding:.utf8) }.map { text in
            text.split(separator:"\n").compactMap { line in
                let parts = line.split(separator:"\t",omittingEmptySubsequences:false)
                return parts.count == 3 ? Item(text:String(parts[1]),group:Int(parts[0]) ?? 8,name:Self.country(parts[1]) ?? String(parts[2])) : nil
            }
        } ?? []
        topics = words.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([Topic].self,from:$0) }?.map { ($0.emoji,$0.words) } ?? []
    }

    /// A flag is found by the name of its place, in the language of the phone and in English.
    private static func country(_ emoji:Substring) -> String? {
        let letters = emoji.unicodeScalars.compactMap { (0x1F1E6...0x1F1FF).contains($0.value) ? UnicodeScalar($0.value - 0x1F1E6 + 65).map(Character.init) : nil }
        guard letters.count == 2 else { return nil }
        let code = String(letters)
        return [Locale.current,Locale(identifier:"en")].compactMap { $0.localizedString(forRegionCode:code)?.lowercased() }.joined(separator:" ")
    }

    /// Emoji for the words right before the cursor. The person's own favourites come first.
    func predict(_ before:String,used:[String:Int] = [:],limit:Int = 3) -> [String] {
        let tail = before.suffix(28).lowercased().trimmingCharacters(in:CharacterSet(charactersIn:" .!?,。！？、，～~"))
        guard !tail.isEmpty else { return [] }
        var hits:[(length:Int,emoji:[String])] = []
        for topic in topics {
            for word in topic.words {
                let dense = word.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false
                if dense, tail.suffix(6).contains(word) { hits.append((word.count,topic.emoji)); continue }
                guard tail.hasSuffix(word) else { continue }
                let start = tail.index(tail.endIndex,offsetBy:-word.count)
                // A word in an alphabet has to stand alone. "Sad" is not in "crusad".
                if dense || start == tail.startIndex || !tail[tail.index(before:start)].isLetter { hits.append((word.count,topic.emoji)) }
            }
        }
        guard let longest = hits.max(by:{ $0.length < $1.length }) else { return [] }
        return longest.emoji.enumerated().sorted { (used[$0.element] ?? 0,-$0.offset) > (used[$1.element] ?? 0,-$1.offset) }.prefix(limit).map(\.element)
    }
    func search(_ query:String,limit:Int = 60) -> [String] {
        let query = query.lowercased().trimmingCharacters(in:.whitespaces)
        guard !query.isEmpty else { return [] }
        var out:[String] = [], seen = Set<String>()
        for topic in topics where topic.words.contains(where:{ $0.hasPrefix(query) }) { for e in topic.emoji where seen.insert(e).inserted { out.append(e) } }
        for item in items where item.name.hasPrefix(query) || item.name.contains(" " + query) { if seen.insert(item.text).inserted { out.append(item.text) } }
        return Array(out.prefix(limit))
    }
}
