import Foundation

struct EntityResolver:Sendable {
    let mapping:ShieldSession.Mapping
    var parts:[String:Set<String>] = [:]
    private var spelling:[String:String] = [:]
    static func parts(_ raw:String) -> [String] {
        if ShieldFaker.eastern(raw), raw.count >= 3 {
            let n = raw.count >= 4 ? 2 : 1
            return [String(raw.prefix(n)),String(raw.dropFirst(n))]
        }
        return raw.split(separator:" ").map(String.init)
    }
    init(_ mapping:ShieldSession.Mapping) {
        self.mapping = mapping
        for v in mapping.entries.values where v.kind == .person {
            let names = Self.parts(v.original), replacements = Self.parts(v.instead)
            if names.count > 1 && names.count == replacements.count {
                for (a,b) in zip(names,replacements) {
                    parts[a.lowercased(),default:[]].insert(b)
                    spelling[a.lowercased()] = a
                }
            }
        }
    }
    var aliases:[ShieldSession.Entry] {
        let existing = Set(mapping.entries.values.map { $0.instead.lowercased() })
        return parts.compactMap { key,values in
            guard values.count == 1, let value = values.first, !existing.contains(value.lowercased()),
                  let original = spelling[key] else { return nil }
            return ShieldSession.Entry(original:original,instead:value,kind:.person)
        }
    }
    /// Mail boxes that belong to nobody in particular. Their names say what is meant and nothing about a person.
    private static let offices:Set<String> = ["info","support","help","sales","hr","jobs","billing","office","contact","hello","admin","team","press","service","noreply","no-reply","postmaster","webmaster"]
    private static func plain(_ s:String) -> String {
        (s.applyingTransform(.toLatin,reverse:false) ?? s).folding(options:[.diacriticInsensitive,.caseInsensitive],locale:Locale(identifier:"en")).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
    /// An address that fits the made-up person and the made-up company, and ends where no mail is ever delivered.
    private func mail(_ key:String) -> String? {
        let halves = key.split(separator:"@",maxSplits:1).map(String.init); guard halves.count == 2 else { return nil }
        let mails = mapping.entries.values.filter { $0.kind == .email && $0.instead.contains("@") }
        // The same house keeps the same stand-in, also for its next address.
        var house = mails.first { $0.original.lowercased().hasSuffix("@" + halves[1]) }?.instead.split(separator:"@").last.map(String.init)
        if house == nil {
            let first = Self.plain(halves[1].split(separator:".").first.map(String.init) ?? "")
            let company = mapping.entries.values.first { $0.kind == .organization && first.count > 2 && Self.plain($0.original).hasPrefix(first) }
            let taken = Set(mails.compactMap { $0.instead.split(separator:"@").last.map(String.init) })
            let made = company.map { Self.plain($0.instead) } ?? ""
            if made.count > 2, !taken.contains(made + ".example") { house = made + ".example" }
            for _ in 0..<40 where house == nil {
                let word = (["north","silver","maple","quiet","amber","cedar","harbor","linden","clear","summer"].randomElement() ?? "north") + (["star","brook","field","stone","gate","wood","light","bay","hill","lane"].randomElement() ?? "star")
                if !taken.contains(word + ".example"), word + ".example" != halves[1] { house = word + ".example" }
            }
        }
        guard let house else { return nil }
        let local = halves[0], people = Array(mapping.entries.values.filter { $0.kind == .person }) + aliases
        var name:String?
        if Self.offices.contains(local) { name = local }
        for person in people where name == nil {
            let a = Self.parts(person.original.lowercased()).map(Self.plain), b = Self.parts(person.instead.lowercased()).map(Self.plain)
            for separator in [".","","-","_"] where !a.contains("") && !b.contains("") {
                if a.joined(separator:separator) == local { name = b.joined(separator:separator) }
                else if a.count > 1, a.reversed().joined(separator:separator) == local { name = b.reversed().joined(separator:separator) }
                else if a.count > 1, let x = a.first?.first, let y = b.first?.first, let last = a.last, let other = b.last, String(x) + separator + last == local { name = String(y) + separator + other }
            }
            if name == nil, a.count > 1, a.count == b.count, let at = a.firstIndex(of:local) { name = b[at] }
        }
        for _ in 0..<60 {
            let one = name ?? ["alex","robin","noa","kim","sam","mika","jules","luca","ari","toni","sasha","remy","ellis","quinn","rowan","casey"].randomElement() ?? "alex"
            // An office at another company is still another address.
            let full = one + "@" + house
            if full != key, !mapping.entries.values.contains(where:{ $0.instead.lowercased() == full }) { return full }
            name = nil
        }
        return nil
    }
    func related(_ raw:String,_ kind:ShieldKind = .person) -> String? {
        let key = raw.lowercased()
        if let values = parts[key], values.count == 1 { return values.first }
        if kind == .email { return mail(key) }
        let handle = key.first == "@"
        if handle || key.contains("@") {
            let local = String(key.split(separator:"@").first ?? "")
            for v in Array(mapping.entries.values)+aliases where v.kind == .person {
                for separator in [".","","-","_"] {
                    if Self.parts(v.original.lowercased()).joined(separator:separator) == local {
                        let replacement = Self.parts(v.instead.lowercased()).joined(separator:separator)
                        return handle ? "@"+replacement : replacement+"@leaf\(Int.random(in:100...999)).example"
                    }
                }
            }
        }
        return nil
    }
    func mentions(_ text:String,mode:ShieldMode) -> [ShieldDetector.Candidate] {
        var result:[ShieldDetector.Candidate] = []
        let ns = text as NSString
        func match(_ s:String,_ kind:ShieldKind,_ score:Int) {
            guard !s.isEmpty else { return }
            var start = 0
            while start < ns.length {
                let r = ns.range(of:s,options:.caseInsensitive,range:NSRange(location:start,length:ns.length-start))
                guard r.location != NSNotFound, r.length > 0 else { break }
                start = NSMaxRange(r)
                if !ShieldFaker.eastern(s) {
                    func letter(_ i:Int) -> Bool {
                        guard i >= 0, i < ns.length, let scalar = UnicodeScalar(ns.character(at:i)) else { return false }
                        return CharacterSet.alphanumerics.contains(scalar) && scalar.value < 0x3000
                    }
                    if letter(r.location-1) || letter(start) { continue }
                } else if s.count == 1 {
                    let suffix = ns.substring(with:NSRange(location:start,length:min(ns.length-start,3)))
                    if !["先生","小姐","老師","女士","醫師","さん","様","씨","님"].contains(where:suffix.hasPrefix) { continue }
                }
                result.append(.init(hit:.init(kind:kind,range:r),strength:score))
            }
        }
        for e in mapping.entries.values where mode != .off || e.kind == .credential {
            if parts[e.original.lowercased()]?.count ?? 0 <= 1 { match(e.original,e.kind,e.kind == .credential ? 149 : 105) }
            match(e.instead,e.kind,140)
            if e.kind == .person {
                for sep in ["",".","_","-"] { match("@"+Self.parts(e.original).joined(separator:sep),.person,108) }
            }
        }
        // Even an alias used only in a reply can later be a literal in the person's text.
        for alias in aliases { match(alias.instead,.person,140) }
        for (raw,values) in parts where values.count == 1 {
            match(raw,.person,103); match("@"+raw,.person,108)
        }
        return result
    }
}
