import Foundation

/// What a page says, in parts that can be pointed at.
struct PageReading:Sendable {
    var url:URL
    var title:String, site:String
    var language = "", author = "", published = "", changed = "", doi = "", based = ""
    var parts:[String]
    var links:[(ref:String,name:String,href:String)] = []
    var more:[(ref:String,name:String)] = []

    init(url:URL,title:String,site:String,parts:[String]) { self.url = url; self.title = title; self.site = site; self.parts = parts }
    init?(_ raw:[String:Any]) {
        guard let url = (raw["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        self.init(url:url,title:raw["title"] as? String ?? "",site:raw["site"] as? String ?? url.host() ?? "",parts:raw["parts"] as? [String] ?? [])
        language = raw["lang"] as? String ?? ""; author = raw["author"] as? String ?? ""; doi = raw["doi"] as? String ?? ""; based = raw["based"] as? String ?? ""
        published = Self.day(raw["published"]); changed = Self.day(raw["changed"])
        links = (raw["links"] as? [[String:Any]] ?? []).map { ($0["ref"] as? String ?? "",$0["name"] as? String ?? "",$0["href"] as? String ?? "") }
        more = (raw["more"] as? [[String:Any]] ?? []).map { ($0["ref"] as? String ?? "",$0["name"] as? String ?? "") }
    }
    /// Some pages give seconds since 1970 instead of a date. Anything that is not a day in the past is left out.
    static func day(_ raw:Any?) -> String {
        let text = ((raw as? String) ?? (raw as? NSNumber)?.stringValue ?? "").trimmingCharacters(in:.whitespaces)
        guard let number = Double(text), number > 9999 else { return text.first?.isNumber == true || text.count < 5 ? String(text.prefix(10)) : text }
        let when = Date(timeIntervalSince1970:number > 100_000_000_000 ? number / 1000 : number)
        guard when.timeIntervalSince1970 > 600_000_000, when < .now else { return "" }
        return when.ISO8601Format(.iso8601.year().month().day())
    }
    /// The page reports its own work, rather than passing on someone else's.
    var primary:Bool {
        let host = url.host()?.lowercased() ?? ""
        if !doi.isEmpty { return true }
        if !based.isEmpty { return false }
        if host.range(of:#"(^|\.)(gov|edu|mil|int)(\.[a-z]{2})?$|\.(ac|go|gouv|gob)\.[a-z]{2}$|(^|\.)(who|un|oecd|w3|ietf|iso|arxiv|nature|science|nih|europa)\.(int|org|com|gov|eu)$|^(docs|developer|developers|support|help|newsroom|investor|ir)\."#,options:.regularExpression) != nil { return true }
        // A company writing about itself.
        let name = host.split(separator:".").dropLast().last.map(String.init) ?? ""
        return name.count > 3 && title.lowercased().contains(name) && !["wikipedia","youtube","reddit","medium","quora","facebook"].contains(name)
    }
}

/// Picks what matters for a question out of a long text. It works without a network and without a language model.
enum Passages {
    struct Hit:Sendable { let index:Int, text:String, score:Double }

    static func terms(_ text:String) -> [String] {
        let text = text.lowercased().folding(options:[.diacriticInsensitive,.widthInsensitive],locale:nil)
        var out = [String](), run = ""
        func close() { if run.count > 1 { out.append(run) }; run = "" }
        var last:Character?
        for character in text {
            let wide = character.unicodeScalars.first.map { (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) } ?? false
            if wide { close(); if let last { out.append(String(last) + String(character)) }; last = character; continue }
            last = nil
            if character.isLetter || character.isNumber { run.append(character) } else { close() }
        }
        close()
        return out
    }
    private static let common = Set("the a an of in on at to for and or is are was were be been what who when where why how which does do did can could would should with from by about it its this that these those my me you your 什麼 什么 是什 怎麼 怎么 多少 哪裡 請問".split(separator:" ").map(String.init))
    /// Words that carry the question, each once.
    static func keys(_ question:String) -> [String] { var seen = Set<String>(); return terms(question).filter { !common.contains($0) && seen.insert($0).inserted } }

    /// Reciprocal rank fusion. Keep the original evidence score separately so
    /// the threshold for a citation never depends on the number of candidates.
    static func fusedOrder(lexical:[Int],semantic:[Int]) -> [Int] {
        var votes:[Int:Double] = [:]
        for list in [lexical,semantic] {
            for (rank,id) in list.enumerated() { votes[id,default:0] += 1 / Double(61 + rank) }
        }
        return votes.keys.sorted { a,b in votes[a] == votes[b] ? a < b : votes[a]! > votes[b]! }
    }

    static func rank(_ parts:[String],for question:String,most:Int,cache:RetrievalCache = RetrievalCache()) async -> [Hit] {
        guard most > 0, !Task.isCancelled else { return [] }
        let keys = keys(question)
        guard !keys.isEmpty, !parts.isEmpty else { return parts.prefix(most).enumerated().map { Hit(index:$0.offset,text:$0.element,score:0) } }
        var bags:[RetrievalCache.Bag] = [], occurrences = Array(repeating:0,count:keys.count), length = 0
        bags.reserveCapacity(parts.count)
        for part in parts {
            guard !Task.isCancelled else { return [] }
            let bag = cache.bag(part)
            length += bag.count
            for index in keys.indices where bag.frequencies[keys[index]] != nil { occurrences[index] += 1 }
            bags.append(bag)
        }
        let count = Double(bags.count), mean = max(1,Double(length) / count)
        let rare = occurrences.map { log(1 + (count - Double($0) + 0.5) / (Double($0) + 0.5)) }
        var hits = parts.indices.map { index -> Hit in
            let size = Double(bags[index].count)
            var score = 0.0
            for (key,weight) in zip(keys,rare) {
                let often = Double(bags[index].frequencies[key] ?? 0)
                score += weight * often * 2.2 / (often + 1.2 * (0.25 + 0.75 * size / mean))
            }
            return Hit(index:index,text:parts[index],score:score * (index < 3 ? 1.25 : 1) * (parts[index].hasPrefix("#") ? 0.5 : 1))
        }
        let ordered = hits.indices.sorted { a,b in hits[a].score == hits[b].score ? a < b : hits[a].score > hits[b].score }
        guard let asked = await Meaning.shared.vector(question,cache:cache) else {
            return Task.isCancelled ? [] : ordered.prefix(most).map { hits[$0] }
        }
        let candidates = ordered.prefix(24).filter { parts[$0].count > 24 }
        let vectors = await Meaning.shared.vectors(candidates.map { parts[$0] },cache:cache)
        guard !Task.isCancelled else { return [] }
        let lexical = ordered.filter { hits[$0].score > 0 }
        var semantic:[(id:Int,similarity:Double)] = []
        for (id,vector) in zip(candidates,vectors) {
            guard let vector, vector.model == asked.model else { continue }
            let similarity = vector.near(asked)
            guard similarity > 0.5 else { continue }
            semantic.append((id,similarity))
            hits[id] = Hit(index:id,text:parts[id],score:hits[id].score + 3 * (similarity - 0.5))
        }
        guard !semantic.isEmpty else { return ordered.prefix(most).map { hits[$0] } }
        semantic.sort { $0.similarity == $1.similarity ? $0.id < $1.id : $0.similarity > $1.similarity }
        let fused = fusedOrder(lexical:lexical,semantic:semantic.map(\.id))
        let included = Set(fused)
        return (fused + ordered.filter { !included.contains($0) }).prefix(most).map { hits[$0] }
    }

    /// The best parts in reading order, under their headings, within a budget.
    static func brief(_ parts:[String],for question:String,room:Int,cache:RetrievalCache = RetrievalCache()) async -> (text:String,best:String) {
        let hits = await rank(parts,for:question,most:24,cache:cache).filter { !$0.text.hasPrefix("#") && !$0.text.hasPrefix("(Picture:") }
        let best = hits.first.map(\.text) ?? parts.first ?? ""
        var total = max(0,parts.count - 1)
        for part in parts where total <= room { total += part.count }
        if total <= room { return (parts.joined(separator:"\n"),best) }
        var picked = Set<Int>(), used = 0
        for hit in hits where used < room { picked.insert(hit.index); used += min(hit.text.count,1400) }
        var out = [String](), last = -1, heading = ""
        for index in parts.indices {
            if parts[index].hasPrefix("#") { heading = parts[index]; continue }
            guard picked.contains(index) else { continue }
            if !heading.isEmpty { out.append(heading); heading = "" } else if last >= 0, index > last + 1 { out.append("…") }
            out.append(String(parts[index].prefix(1400)))
            last = index
        }
        return (out.joined(separator:"\n"),best)
    }
}
