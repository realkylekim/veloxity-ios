import Foundation

/// Words people use online that word lists leave out, for the language that is typed now.
struct Slang:Sendable {
    struct Word:Sendable {
        let text:String
        /// How it is typed, as one run of letters, and the first letter of each syllable.
        let key:String, initials:String
    }
    static let none = Slang([])
    private let words:[Word]
    private let plain:Set<String>

    init(_ words:[Word]) { self.words = words; plain = Set(words.map { $0.text.lowercased() }) }
    init(_ mode:KeyboardMode,on:Bool = true) {
        guard on, ![.cangjie,.quick].contains(mode.input.engine) else { self = .none; return }
        let engine = mode.input.engine, section = engine == .jyutping ? "yue" : mode.language
        var found:[Word] = []
        let sounds = engine == .bopomofo ? Self.bopomofo(mode.lexiconName) : [:]
        for (text,reading) in (mode.isDense ? [] : Self.book["*"] ?? []) + (Self.book[section] ?? []) {
            let parts = reading.split(separator:" ").map(String.init)
            if engine == .bopomofo {
                let spelled = parts.compactMap { sounds[$0] }
                guard spelled.count == parts.count else { continue }
                found.append(Word(text:text,key:spelled.joined(),initials:spelled.map { String($0.prefix(1)) }.joined()))
            } else { found.append(Word(text:text,key:parts.joined().lowercased(),initials:parts.count > 1 && mode.isDense ? parts.map { String($0.prefix(1)) }.joined().lowercased() : "")) }
        }
        self.init(found)
    }
    func has(_ word:String) -> Bool { plain.contains(word.lowercased()) }
    /// Longer words that begin like this, in the order of the list.
    func starting(_ typed:String,limit:Int) -> [String] {
        let typed = typed.lowercased()
        return Array(words.lazy.filter { $0.key.count > typed.count && $0.key.hasPrefix(typed) }.sorted { $0.key.count < $1.key.count }.prefix(limit).map(\.text))
    }
    /// Puts words that fit what was typed among the candidates of a language that is composed.
    func merge(_ list:[Candidate],typed:String) -> [Candidate] {
        guard !words.isEmpty else { return list }
        let text = typed.lowercased().filter { $0 != "'" && BopomofoComposition.tones[$0] == nil }
        guard text.count > 1 else { return list }
        let spells = text.first?.isASCII == true
        var whole:[String] = [], short:[String] = [], begun:[(String,Int)] = []
        for word in words {
            if word.key == text { whole.append(word.text) }
            else if word.initials == text, text.count > 2 { short.append(word.text) }
            else if text.count >= (spells ? 5 : 3), word.key.hasPrefix(text) { begun.append((word.text,word.key.count)) }
        }
        var out = list
        func put(_ texts:[String],at place:Int) {
            var place = min(place,out.count)
            for text in texts where !out.prefix(6).contains(where:{ $0.text == text }) {
                out.removeAll { $0.text == text }
                out.insert(Candidate(text:text,consumed:typed.count,cost:0,kind:.prediction),at:min(place,out.count))
                place += 1
            }
        }
        // A word of the list comes first. A sentence that was only put together from pieces does not.
        let sure = list.first.map { $0.consumed == typed.count && $0.kind == .word } == true
        put(Array(whole.prefix(8)),at:sure ? 1 : 0)
        put(Array(short.prefix(3)),at:list.first?.consumed == typed.count ? 1 : whole.count)
        put(begun.sorted { $0.1 < $1.1 }.prefix(2).map(\.0),at:max(2,whole.count + short.count))
        return out
    }

    /// Read once from the bundle: each language with its words and how they are typed.
    private static let book:[String:[(String,String)]] = {
        guard let url = LexiconStore.url("Slang","txt"), let text = try? String(contentsOf:url,encoding:.utf8) else { return [:] }
        var out:[String:[(String,String)]] = [:], section = ""
        for line in text.split(separator:"\n") where !line.hasPrefix("#") {
            if line.hasPrefix("["), line.hasSuffix("]") { section = String(line.dropFirst().dropLast()); continue }
            let cut = line.lastIndex(of:"=")
            let word = String(cut.map { line[..<$0] } ?? line)
            out[section,default:[]].append((word,cut.map { String(line[line.index(after:$0)...]) } ?? word))
        }
        return out
    }()
    static var languages:[String] { book.keys.filter { $0 != "*" }.sorted() }
    /// Every Pinyin syllable in Bopomofo, from the list the decoder uses.
    private static func bopomofo(_ name:String?) -> [String:String] {
        guard let lists = name.flatMap(LexiconStore.file)?.spellings, lists.count > 1 else { return [:] }
        return Dictionary(zip(lists[1],lists[0]).filter { !$0.0.isEmpty },uniquingKeysWith:{ first,_ in first })
    }
}
