import Foundation

/// How far a person's own habits move a word. Positive numbers bring it forward.
protocol Preference:Sendable {
    func bonus(_ word:String,after previous:String?) -> Int
    /// Words that usually followed this one.
    func next(_ previous:String,limit:Int) -> [String]
}
struct NoPreference:Preference {
    func bonus(_ word:String,after previous:String?) -> Int { 0 }
    func next(_ previous:String,limit:Int) -> [String] { [] }
}

/// Finds the words and the sentence behind a run of syllables, for Bopomofo,
/// Pinyin and Jyutping. The three differ only in how the syllables are spelled.
struct SyllableDecoder:Sendable {
    enum Spelling:Sendable { case bopomofo, latin(column:Int) }
    /// One syllable that fits at a place in the text.
    struct Arc { let end:Int, sounds:[ClosedRange<Int>], tone:Int?, whole:Bool }
    private struct Edge { let start:Int, end:Int, text:String, cost:Int }

    let file:LexiconFile
    let spelling:Spelling
    private let list:[String]
    /// Spellings in alphabetical order, so everything that starts the same way is together.
    private let order:[(name:String,id:Int)]

    init(_ file:LexiconFile,_ spelling:Spelling) {
        self.file = file
        self.spelling = spelling
        let column:Int
        if case .latin(let c) = spelling { column = c } else { column = 0 }
        list = file.spellings.indices.contains(column) ? file.spellings[column] : []
        order = list.enumerated().dropFirst().map { ($0.element,$0.offset) }.sorted { $0.0.unicodeScalars.lexicographicallyPrecedes($1.0.unicodeScalars) }
    }

    private func sounds(startingWith text:String) -> [ClosedRange<Int>] {
        let ids = order.filter { $0.name.hasPrefix(text) }.map(\.id).sorted()
        return Self.runs(ids)
    }
    private func sounds(_ text:String) -> [ClosedRange<Int>] { Self.runs(order.filter { $0.name == text }.map(\.id).sorted()) }
    private static func runs(_ ids:[Int]) -> [ClosedRange<Int>] {
        var out:[ClosedRange<Int>] = []
        for id in ids {
            if let last = out.last, last.upperBound + 1 == id { out[out.count - 1] = last.lowerBound...id } else { out.append(id...id) }
        }
        return out
    }

    /// Every way to read a syllable from each place.
    func arcs(_ text:String) -> [[Arc]] {
        let letters = Array(text.lowercased())
        var out = [[Arc]](repeating:[],count:letters.count + 1)
        switch spelling {
        case .bopomofo:
            var start = 0
            let slots = BopomofoComposition.slots(text)
            for (index,item) in slots.enumerated() {
                let last = index == slots.count - 1
                let exact = sounds(item.slot.sound)
                // The syllable being typed may still grow. A bare onset stands for all of its syllables.
                if !exact.isEmpty { out[start].append(Arc(end:item.end,sounds:exact,tone:item.slot.tone,whole:true)) }
                if exact.isEmpty || (last && item.slot.tone == nil) {
                    let more = sounds(startingWith:item.slot.sound)
                    if !more.isEmpty { out[start].append(Arc(end:item.end,sounds:more,tone:item.slot.tone,whole:false)) }
                }
                start = item.end
            }
        case .latin:
            var memo:[String:([ClosedRange<Int>],[ClosedRange<Int>])] = [:]
            for start in letters.indices {
                var begin = start
                while begin < letters.count, letters[begin] == "'" { begin += 1 }
                guard begin < letters.count, begin == start || start == 0 || letters[start] == "'" else { continue }
                var part = ""
                for end in begin..<min(letters.count,begin + 6) {
                    guard letters[end] != "'" else { break }
                    part.append(letters[end])
                    let found = memo[part] ?? (sounds(part),sounds(startingWith:part))
                    memo[part] = found
                    guard !found.1.isEmpty else { break }
                    if !found.0.isEmpty { out[start].append(Arc(end:end + 1,sounds:found.0,tone:nil,whole:true)) }
                    // Onsets alone work as shorthand anywhere. A cut-off syllable only makes sense at the end.
                    let onset = ["b","p","m","f","d","t","n","l","g","k","h","j","q","x","zh","ch","sh","r","z","c","s","y","w"].contains(part)
                    if end + 1 == letters.count || onset { out[start].append(Arc(end:end + 1,sounds:found.1,tone:nil,whole:false)) }
                }
            }
        }
        return out
    }

    private func edges(_ text:String,_ arcs:[[Arc]]) -> [[Edge]] {
        var out = [[Edge]](repeating:[],count:arcs.count)
        for start in 0..<max(0,arcs.count - 1) where !arcs[start].isEmpty {
            var budget = start == 0 ? 3600 : 1400
            var stack:[(at:Int,keys:Range<Int>,depth:Int,penalty:Int,tones:[Int?])] = [(start,file.everything,0,0,[])]
            var found:[String:Edge] = [:]
            while let state = stack.popLast(), budget > 0 {
                for arc in arcs[state.at] {
                    let penalty = state.penalty + (arc.whole ? 0 : 900)
                    let tones = state.tones + [arc.tone]
                    for run in arc.sounds {
                        file.branches(file.narrow(state.keys,state.depth,run),state.depth) { _,part in
                            budget -= 1
                            if let key = file.exact(part,state.depth + 1) {
                                for entry in file.entries(key).prefix(arc.whole ? 200 : 6) {
                                    let (a,b) = file.marks(entry)
                                    if a != 0, !Self.fits(tones,a | b << 16) { continue }
                                    let cost = file.cost(entry) + penalty
                                    let word = file.read(entry,key:key).text
                                    let id = "\(arc.end)" + word
                                    if cost < found[id]?.cost ?? .max { found[id] = Edge(start:start,end:arc.end,text:word,cost:cost) }
                                }
                            }
                            if arc.end < arcs.count - 1, part.count > 1 || file.length(part.lowerBound) > state.depth + 1, state.depth < 9 {
                                stack.append((arc.end,part,state.depth + 1,penalty,tones))
                            }
                            return budget > 0
                        }
                    }
                }
            }
            out[start] = Array(found.values)
        }
        return out
    }
    private static func fits(_ typed:[Int?],_ packed:Int) -> Bool {
        for (index,tone) in typed.enumerated() { if let tone, (packed >> (3 * index)) & 7 != tone { return false } }
        return true
    }

    /// The best sentence first, then words from the start of the text, longest first.
    func candidates(_ text:String,previous:String? = nil,preference:any Preference = NoPreference(),limit:Int = 120) -> [Candidate] {
        guard !text.isEmpty else { return [] }
        let arcs = arcs(text)
        let edges = edges(text,arcs)
        let end = arcs.count - 1
        struct Best { var cost:Int; var word:String; var from:Int }
        var best = [Best?](repeating:nil,count:end + 1)
        best[0] = Best(cost:0,word:previous ?? "",from:-1)
        for start in 0..<end {
            guard let here = best[start] else { continue }
            for edge in edges[start] {
                let cost = here.cost + edge.cost + 250 - preference.bonus(edge.text,after:here.word)
                if cost < best[edge.end]?.cost ?? .max { best[edge.end] = Best(cost:cost,word:edge.text,from:start) }
            }
        }
        // Letters that spell nothing are left for the next round.
        guard let reach = best.indices.last(where:{ best[$0] != nil }), reach > 0 else { return [] }
        var sentence = "", at = reach, pieces = 0
        while at > 0, let step = best[at] { sentence = step.word + sentence; at = step.from; pieces += 1 }
        var out = [Candidate(text:sentence,consumed:reach,cost:0,kind:pieces > 1 ? .sentence : .word)]
        var seen:Set<String> = [sentence]
        var firsts:[Candidate] = edges[0].map { edge in Candidate(text:edge.text,consumed:edge.end,cost:edge.cost - preference.bonus(edge.text,after:previous)) }
        firsts.sort { a,b in
            if a.consumed != b.consumed { return a.consumed > b.consumed }
            return a.cost != b.cost ? a.cost < b.cost : a.text < b.text
        }
        for word in firsts where seen.insert(word.text).inserted { out.append(word); if out.count == limit { break } }
        return out
    }
}

/// Cangjie and Quick: a code names characters directly.
struct ShapeDecoder:Sendable {
    let file:LexiconFile
    /// Quick shows its matches at once. Cangjie also offers codes that go on.
    let looksAhead:Bool
    func candidates(_ text:String,previous:String? = nil,preference:any Preference = NoPreference(),limit:Int = 90) -> [Candidate] {
        let units = text.lowercased().utf8.map(Int.init)
        var range = file.everything
        for (depth,unit) in units.enumerated() { range = file.narrow(range,depth,unit) }
        guard !range.isEmpty else { return [] }
        var out:[Candidate] = []
        func add(_ key:Int,_ extra:Int) {
            for entry in file.entries(key).prefix(limit) {
                let item = file.read(entry,key:key)
                out.append(Candidate(text:item.text,consumed:text.count,cost:item.cost + extra - preference.bonus(item.text,after:previous)))
            }
        }
        if let key = file.exact(range,units.count) { add(key,0) }
        if looksAhead { for key in range.prefix(260) where file.length(key) > units.count { add(key,6000 + 900 * (file.length(key) - units.count)) } }
        return Array(out.sorted { $0.cost != $1.cost ? $0.cost < $1.cost : $0.text < $1.text }.prefix(limit))
    }
}

/// Words that go on from what was just written, for scripts without spaces.
final class Continuations:@unchecked Sendable {
    private let file:LexiconFile
    private let lock = NSLock()
    private var index:[Character:[(word:String,cost:Int)]]?
    init(_ file:LexiconFile) { self.file = file }
    /// Reads the common words once, off the main thread. About 20,000 of them are enough to be useful.
    func prepare() {
        guard lock.withLock({ index == nil }) else { return }
        var found:[Character:[(word:String,cost:Int)]] = [:]
        for key in 0..<file.keyCount where (2...5).contains(file.length(key)) {
            for entry in file.entries(key).prefix(3) where file.cost(entry) < 5200 {
                let item = file.read(entry,key:key)
                if let first = item.text.first { found[first,default:[]].append((item.text,item.cost)) }
            }
        }
        for key in found.keys { found[key]!.sort { $0.cost < $1.cost }; found[key] = Array(found[key]!.prefix(80)) }
        lock.withLock { index = found }
    }
    func after(_ text:String,limit:Int) -> [String] {
        guard let index = lock.withLock({ self.index }) else { return [] }
        var out:[String] = [], seen = Set<String>()
        for size in stride(from:min(4,text.count),to:0,by:-1) {
            let tail = String(text.suffix(size))
            for item in index[tail.first!] ?? [] where item.word.count > size && item.word.hasPrefix(tail) {
                let rest = String(item.word.dropFirst(size))
                if seen.insert(rest).inserted { out.append(rest) }
                if out.count == limit { return out }
            }
        }
        return out
    }
}
