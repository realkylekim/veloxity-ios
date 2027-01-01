import Foundation

/// Kana to kanji. Words are joined by how well their parts of speech connect.
struct KanaDecoder:Sendable {
    let file:LexiconFile
    private let ids:Int, rows:Int, columns:Int, matrix:Int
    init(_ file:LexiconFile) {
        self.file = file
        ids = file.auxiliaryInt(0); rows = file.auxiliaryInt(1); columns = file.auxiliaryInt(2)
        matrix = (12 + ids * 4 + 3) & ~3
    }
    @inline(__always) private func join(_ right:Int,_ left:Int) -> Int {
        let row = file.auxiliaryWord(12 + right * 2), column = file.auxiliaryWord(12 + (ids + left) * 2)
        return file.auxiliaryShort(matrix + (row * columns + column) * 2)
    }
    static func units(_ text:String) -> [Int]? {
        var out:[Int] = []
        for scalar in text.unicodeScalars {
            if (0x3041...0x3096).contains(scalar.value) { out.append(Int(scalar.value) - 0x3040) }
            else if scalar == "ー" { out.append(0x57) } else { return nil }
        }
        return out
    }
    static func katakana(_ text:String) -> String { text.applyingTransform(.hiraganaToKatakana,reverse:false) ?? text }

    private struct Node { let text:String, start:Int, right:Int, cost:Int, own:Int, from:Int }

    func candidates(_ text:String,previous:String? = nil,preference:any Preference = NoPreference(),limit:Int = 120) -> [Candidate] {
        guard let units = Self.units(text), !units.isEmpty, units.count <= 60 else { return [] }
        let letters = Array(text), count = units.count
        var nodes = [[Node]](repeating:[],count:count + 1)
        nodes[0] = [Node(text:"",start:-1,right:0,cost:0,own:0,from:-1)]
        var firsts:[Candidate] = []
        for start in 0..<count {
            guard !nodes[start].isEmpty else { continue }
            if nodes[start].count > 28 { nodes[start] = Array(nodes[start].sorted { $0.cost < $1.cost }.prefix(28)) }
            let before = nodes[start]
            func add(_ word:String,_ left:Int,_ right:Int,_ own:Int,_ end:Int) {
                var best = Int.max, from = 0
                for (index,node) in before.enumerated() {
                    let cost = node.cost + join(node.right,left)
                    if cost < best { best = cost; from = index }
                }
                let context = before[from].text.isEmpty ? previous : before[from].text
                nodes[end].append(Node(text:word,start:start,right:right,cost:best + own - preference.bonus(word,after:context),own:own,from:from))
            }
            var range = file.everything
            for depth in 0..<min(16,count - start) {
                range = file.narrow(range,depth,units[start + depth])
                guard !range.isEmpty else { break }
                guard let key = file.exact(range,depth + 1) else { continue }
                for entry in file.entries(key).prefix(160) {
                    let item = file.read(entry,key:key)
                    add(item.text,item.a,item.b,item.cost,start + depth + 1)
                    if start == 0 { firsts.append(Candidate(text:item.text,consumed:depth + 1,cost:item.cost - preference.bonus(item.text,after:previous))) }
                }
            }
            // A kana that fits no word still goes through as itself.
            add(String(letters[start]),1851,1851,11000,start + 1)
        }
        var best = Int.max, at = 0
        for (index,node) in nodes[count].enumerated() where node.cost + join(node.right,0) < best { best = node.cost + join(node.right,0); at = index }
        var sentence = "", end = count, pieces = 0
        while end > 0 {
            let node = nodes[end][at]
            sentence = node.text + sentence
            end = node.start; at = node.from; pieces += 1
        }
        var out:[Candidate] = [], seen = Set<String>()
        func offer(_ item:Candidate) { if seen.insert(item.text).inserted { out.append(item) } }
        offer(Candidate(text:sentence,consumed:count,cost:0,kind:pieces > 1 ? .sentence : .word))
        let whole = firsts.filter { $0.consumed == count }.sorted { $0.cost < $1.cost }
        whole.prefix(12).forEach(offer)
        ahead(units,preference:preference).forEach(offer)
        whole.dropFirst(12).forEach(offer)
        offer(Candidate(text:text,consumed:count,cost:0,kind:.raw))
        offer(Candidate(text:Self.katakana(text),consumed:count,cost:0,kind:.raw))
        firsts.filter { $0.consumed < count }.sorted { $0.consumed != $1.consumed ? $0.consumed > $1.consumed : $0.cost < $1.cost }.forEach(offer)
        return Array(out.prefix(limit))
    }
    /// Longer words that begin with this reading.
    private func ahead(_ units:[Int],preference:any Preference) -> [Candidate] {
        guard units.count >= 2 else { return [] }
        var range = file.everything
        for (depth,unit) in units.enumerated() { range = file.narrow(range,depth,unit); if range.isEmpty { return [] } }
        var found:[(entry:Int,key:Int,cost:Int)] = []
        for key in range.prefix(900) where file.length(key) > units.count {
            guard let entry = file.entries(key).first else { continue }
            let cost = file.cost(entry) + 250 * (file.length(key) - units.count)
            if cost < 7000 { found.append((entry,key,cost)) }
        }
        return found.sorted { $0.cost < $1.cost }.prefix(6).map {
            Candidate(text:file.read($0.entry,key:$0.key).text,consumed:units.count,cost:$0.cost,kind:.prediction)
        }
    }
}
