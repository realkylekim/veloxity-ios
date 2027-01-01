import CoreGraphics
import Foundation

/// Completion, correction and glide typing for alphabets, all from one frequency list.
struct WordDecoder:Sendable {
    let file:LexiconFile
    let language:String
    private var hebrew:Bool { language == "he" }
    private func letter(_ unit:Int) -> Character { unit < 60 ? Character(UnicodeScalar(UInt32(unit) + 0x5D0 - 1)!) : Character(UnicodeScalar(UInt8(unit))) }

    static func units(_ text:String) -> [Int] {
        var out:[Int] = []
        for scalar in text.lowercased().replacingOccurrences(of:"ß",with:"ss").replacingOccurrences(of:"œ",with:"oe").replacingOccurrences(of:"æ",with:"ae").decomposedStringWithCanonicalMapping.unicodeScalars {
            if (97...122).contains(scalar.value) { out.append(Int(scalar.value)) }
            else if (0x5D0...0x5EA).contains(scalar.value) { out.append(Int(scalar.value) - 0x5D0 + 1) }
        }
        return out
    }
    private func find(_ units:[Int]) -> Range<Int> {
        var range = file.everything
        for (depth,unit) in units.enumerated() { range = file.narrow(range,depth,unit); if range.isEmpty { break } }
        return range
    }
    /// The cost of a word that is spelled exactly like this, accents included.
    func cost(of word:String) -> Int? {
        let units = Self.units(word)
        guard !units.isEmpty, let key = file.exact(find(units),units.count) else { return nil }
        let lower = word.lowercased()
        return file.entries(key).compactMap { entry -> Int? in
            let item = file.read(entry,key:key,letter:letter)
            return item.text.lowercased() == lower ? item.cost : nil
        }.min()
    }

    /// Words that start this way, and the accented forms of what is already complete.
    func completions(_ typed:String,previous:String?,preference:any Preference,limit:Int) -> [Candidate] {
        let units = Self.units(typed)
        guard !units.isEmpty else { return [] }
        let range = find(units)
        guard !range.isEmpty else { return [] }
        var best:[(cost:Int,entry:Int,key:Int)] = []
        for key in range {
            let extra = file.length(key) == units.count ? 0 : 260 + 60 * min(8,file.length(key) - units.count)
            for entry in file.entries(key) {
                let cost = file.cost(entry) + extra
                if best.count < limit * 3 || cost < best.last!.cost {
                    let at = best.firstIndex { $0.cost > cost } ?? best.count
                    best.insert((cost,entry,key),at:at)
                    if best.count > limit * 3 { best.removeLast() }
                }
            }
        }
        return best.compactMap { row -> Candidate? in
            let item = file.read(row.entry,key:row.key,letter:letter)
            guard !item.offensive || item.text.lowercased() == typed.lowercased() else { return nil }
            return Candidate(text:Self.dress(item.text,like:typed),consumed:typed.count,cost:row.cost - preference.bonus(item.text,after:previous))
        }.sorted { $0.cost < $1.cost }.prefix(limit).map { $0 }
    }

    /// Copies the capitals someone typed onto a word from the list.
    static func dress(_ word:String,like typed:String) -> String {
        let letters = typed.filter(\.isLetter)
        guard let first = letters.first, first.isUppercase else { return word }
        if letters.count > 1, letters.allSatisfy(\.isUppercase) { return word.uppercased() }
        return word.prefix(1).uppercased() + word.dropFirst()
    }

    /// Where the letters sit, in key widths. A slip lands on a neighbour.
    struct Board:Sendable {
        var places:[Int:CGPoint]
        init(_ rows:[String]) {
            places = [:]
            let widest = CGFloat(rows.map(\.count).max() ?? 10)
            for (y,row) in rows.enumerated() {
                for (x,c) in row.enumerated() {
                    guard let unit = WordDecoder.units(String(c)).first, WordDecoder.units(String(c)).count == 1, places[unit] == nil else { continue }
                    places[unit] = CGPoint(x:CGFloat(x) + (widest - CGFloat(row.count)) / 2,y:CGFloat(y) * 1.3)
                }
            }
        }
        func distance(_ a:Int,_ b:Int) -> CGFloat {
            guard let p = places[a], let q = places[b] else { return 4 }
            return hypot(p.x - q.x,p.y - q.y)
        }
    }

    /// Words within one or two slips. Walks the list once with a small budget, so it finishes inside a frame.
    func corrections(_ typed:String,board:Board,previous:String?,preference:any Preference,limit:Int) -> [Candidate] {
        let units = Self.units(typed)
        guard units.count >= 2, units.count <= 24 else { return [] }
        let ceiling = units.count < 4 ? 2100 : units.count < 7 ? 3400 : 4300
        struct State { let keys:Range<Int>, depth:Int, at:Int, cost:Int }
        var stack = [State(keys:file.everything,depth:0,at:0,cost:0)]
        var budget = 5200
        var found:[Int:(cost:Int,key:Int)] = [:]
        while let state = stack.popLast(), budget > 0 {
            if state.at == units.count, let key = file.exact(state.keys,state.depth) {
                for entry in file.entries(key) { let total = state.cost + file.cost(entry); if total < found[entry]?.cost ?? .max { found[entry] = (total,key) } }
            }
            let wanted = state.at < units.count ? units[state.at] : nil
            var next:[State] = []
            // The right letter is free and comes last, so it is explored first.
            if state.cost < ceiling {
                file.branches(state.keys,state.depth) { unit,part in
                    budget -= 1
                    let missed = state.cost + (state.depth == 0 ? 2300 : 1500)
                    if missed <= ceiling { next.append(State(keys:part,depth:state.depth + 1,at:state.at,cost:missed)) }
                    if let wanted, unit != wanted {
                        let slip = board.distance(unit,wanted)
                        let swapped = state.cost + (slip < 1.5 ? 1000 : slip < 2.3 ? 2000 : 3000) + (state.depth == 0 ? 700 : 0)
                        if swapped <= ceiling { next.append(State(keys:part,depth:state.depth + 1,at:state.at + 1,cost:swapped)) }
                        if state.at + 1 < units.count, unit == units[state.at + 1], state.cost + 1100 <= ceiling {
                            let turned = file.narrow(part,state.depth + 1,wanted)
                            if !turned.isEmpty { next.append(State(keys:turned,depth:state.depth + 2,at:state.at + 2,cost:state.cost + 1100)) }
                        }
                    }
                    return budget > 0
                }
                if wanted != nil, state.at > 0 {
                    let doubled = units[state.at] == units[state.at - 1]
                    let dropped = state.cost + (doubled ? 900 : 1600)
                    if dropped <= ceiling { next.append(State(keys:state.keys,depth:state.depth,at:state.at + 1,cost:dropped)) }
                }
            }
            if let wanted {
                let same = file.narrow(state.keys,state.depth,wanted)
                if !same.isEmpty { next.append(State(keys:same,depth:state.depth + 1,at:state.at + 1,cost:state.cost)) }
            }
            stack.append(contentsOf:next)
        }
        return found.compactMap { entry,hit -> Candidate? in
            let item = file.read(entry,key:hit.key,letter:letter)
            guard !item.offensive else { return nil }
            // The same letters with an accent or an apostrophe are the likeliest slip of all.
            let same = file.length(hit.key) == units.count && hit.cost == file.cost(entry) ? 1800 : 0
            return Candidate(text:Self.dress(item.text,like:typed),consumed:typed.count,cost:hit.cost - same - preference.bonus(item.text,after:previous),kind:.correction)
        }.sorted { $0.cost != $1.cost ? $0.cost < $1.cost : $0.text < $1.text }.prefix(limit).map { $0 }
    }

    /// Matches a drawn line with the line each word would draw. `path` is in key widths on the same board.
    func glide(_ path:[CGPoint],board:Board,previous:String?,preference:any Preference,limit:Int = 4) -> [Candidate] {
        guard path.count > 2, let start = path.first, let end = path.last else { return [] }
        func near(_ p:CGPoint,_ reach:CGFloat) -> [Int] {
            board.places.map { ($0.key,hypot($0.value.x - p.x,$0.value.y - p.y)) }.filter { $0.1 < reach }.sorted { $0.1 < $1.1 }.prefix(4).map(\.0)
        }
        let samples = 40
        let drawn = Self.resample(path,samples), length = Self.length(path)
        let lasts = Set(near(end,1.45))
        // How close the line passes each letter, once.
        var touch:[Int:CGFloat] = [:]
        for (unit,place) in board.places { touch[unit] = drawn.map { hypot($0.x - place.x,$0.y - place.y) }.min() ?? 9 }
        var out:[(cost:Int,entry:Int,key:Int)] = []
        for first in near(start,1.45) {
            for key in file.narrow(file.everything,0,first) {
                let count = file.length(key)
                guard count > 1, lasts.contains(file.unit(key,count - 1)) else { continue }
                var fits = true
                for depth in 1..<count where (touch[file.unit(key,depth)] ?? 9) > 1.15 { fits = false; break }
                guard fits, let entry = file.entries(key).first, file.cost(entry) < 6000 else { continue }
                var ideal:[CGPoint] = []
                for depth in 0..<count { if let p = board.places[file.unit(key,depth)], ideal.last != p { ideal.append(p) } }
                guard ideal.count > 1 else { continue }
                let own = Self.length(ideal)
                guard abs(own - length) < 1.4 + length * 0.34 else { continue }
                let shape = Self.resample(ideal,samples)
                var sum:CGFloat = 0
                for i in 0..<samples { sum += hypot(shape[i].x - drawn[i].x,shape[i].y - drawn[i].y) }
                // Where the finger starts and stops says more than the way between.
                let ends = Int((hypot(ideal[0].x - start.x,ideal[0].y - start.y) + hypot(ideal.last!.x - end.x,ideal.last!.y - end.y)) * 900)
                out.append((ends + Int(sum / CGFloat(samples) * 5200) + file.cost(entry) / 2 + Int(abs(own - length) * 180),entry,key))
            }
        }
        return out.sorted { $0.cost < $1.cost }.prefix(limit * 2).compactMap { row -> Candidate? in
            let item = file.read(row.entry,key:row.key,letter:letter)
            return item.offensive ? nil : Candidate(text:item.text,consumed:0,cost:row.cost - preference.bonus(item.text,after:previous) / 2)
        }.sorted { $0.cost < $1.cost }.prefix(limit).map { $0 }
    }
    static func length(_ path:[CGPoint]) -> CGFloat { zip(path,path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x,$1.1.y - $1.0.y) } }
    static func resample(_ path:[CGPoint],_ count:Int) -> [CGPoint] {
        let total = length(path)
        guard total > 0, let first = path.first else { return Array(repeating:path.first ?? .zero,count:count) }
        let step = total / CGFloat(count - 1)
        var out = [first], walked:CGFloat = 0, target = step
        for (a,b) in zip(path,path.dropFirst()) {
            let part = hypot(b.x - a.x,b.y - a.y)
            while part > 0, walked + part >= target, out.count < count {
                let t = (target - walked) / part
                out.append(CGPoint(x:a.x + (b.x - a.x) * t,y:a.y + (b.y - a.y) * t))
                target += step
            }
            walked += part
        }
        while out.count < count { out.append(path.last!) }
        return out
    }
}
