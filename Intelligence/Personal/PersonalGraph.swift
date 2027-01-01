import CoreLocation
import Foundation

/// One thing known about the person's life, and how it is known.
struct PersonalFact:Codable,Identifiable,Equatable,Sendable {
    enum Kind:String,Codable,CaseIterable,Sendable { case person, place, event, task, goal, habit, preference, document, photo, health, memory, relationship, project }
    /// Kept apart on purpose. A guess is never shown or used as something the person said.
    enum Standing:String,Codable,Sendable { case confirmed, guess, preference }
    struct Spot:Codable,Equatable,Sendable {
        var name = ""
        var latitude:Double
        var longitude:Double
        func metres(to other:Self) -> Double { CLLocation(latitude:latitude,longitude:longitude).distance(from:CLLocation(latitude:other.latitude,longitude:other.longitude)) }
    }
    enum Relation:String,Codable,Sendable { case sameTime, samePlace, with, partOf, from, about }
    struct Link:Codable,Equatable,Hashable,Sendable { var to:String; var relation:Relation }

    var id:String
    var kind:Kind
    var title:String
    var detail = ""
    var source:PersonalSource
    var standing = Standing.confirmed
    /// From 0 to 1.
    var confidence = 1.0
    var made = Date()
    var changed = Date()
    /// When it happens, if it does.
    var starts:Date?
    var ends:Date?
    var spot:Spot?
    var people:[String] = []
    var tags:[String] = []
    var links:[Link] = []
    /// Services other than this device that may receive it. Empty means none without asking.
    var scope:[String] = []
    /// A guess goes away unless the person confirms it.
    var fades:Date?
    var sense:Sense?
    /// Stored only alongside the encrypted, authorized document fact.
    struct DocumentChunk:Codable,Equatable,Sendable {
        var digest:Data
        var index:Int
        var count:Int
    }
    var chunk:DocumentChunk?
    /// The photo, event or reminder it stands for.
    var ref:String?
    var done:Bool?

    static let guessLife:TimeInterval = 30 * 86400
}

/// Everything known, on this device. Each source has its own encrypted files, so turning one off removes exactly it.
actor PersonalGraph {
    static let shared = PersonalGraph(box:.shared)
    private let box:PersonalBox
    private var facts:[String:PersonalFact] = [:]
    private var words:[String:Set<String>] = [:]
    private var loaded = false
    private var dirty = Set<String>()
    private static let shelf = 400

    init(box:PersonalBox) { self.box = box }

    private func open() {
        guard !loaded else { return }
        for name in box.names("facts-") {
            for fact in (try? box.read([PersonalFact].self,name)) ?? [] { place(fact) }
        }
        loaded = true
        fade()
    }
    private func place(_ fact:PersonalFact) {
        if let old = facts[fact.id] { for word in Self.words(old) { words[word]?.remove(fact.id) } }
        facts[fact.id] = fact
        for word in Self.words(fact) { words[word,default:[]].insert(fact.id) }
    }
    private static func words(_ fact:PersonalFact) -> Set<String> {
        PersonalFacts.terms(([fact.title,String(fact.detail.prefix(1200)),fact.spot?.name ?? ""] + fact.tags + fact.people).joined(separator:" "))
    }
    /// A stable shelf for an id, so a change rewrites one small file.
    private static func shelfName(_ fact:PersonalFact) -> String {
        let spread = fact.source == .photos ? 48 : 4
        return "facts-" + fact.source.rawValue + "-" + String(fact.id.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } % UInt32(spread))
    }

    func put(_ list:[PersonalFact]) {
        open()
        for var fact in list {
            if let old = facts[fact.id] {
                // What the person confirmed stays confirmed.
                if old.standing != .guess, fact.standing == .guess { continue }
                fact.made = old.made
                fact.links = Array(Set(old.links + fact.links))
                if fact.sense == nil, old.title == fact.title, old.detail == fact.detail { fact.sense = old.sense }
                if Self.same(old,fact) { continue }
            }
            if fact.standing == .guess, fact.fades == nil { fact.fades = Date().addingTimeInterval(PersonalFact.guessLife) }
            place(fact)
            dirty.insert(Self.shelfName(fact))
        }
        relate(list.compactMap { facts[$0.id] })
    }
    /// Recheck the grant at commit time. A removed bookmark must win over
    /// a scan that started while the file was still shared with the app.
    func replaceIndexed(_ list:[PersonalFact],source:PersonalSource) -> Bool {
        guard !Task.isCancelled, PersonalSettings.load().mode(source) != .disabled else { return false }
        let allowed:Set<String>? = source == .documents ? Set(DocumentSource.entries().map(\.id)) : nil
        let authorized = list.filter { fact in
            guard fact.source == source else { return false }
            if let allowed { return fact.ref.map(allowed.contains) == true }
            return true
        }
        let fresh = Set(authorized.map(\.id))
        remove(ids(source).subtracting(fresh).filter { !$0.hasPrefix("own-") })
        put(authorized)
        save()
        return true
    }
    func updatePhotoEmbeddings(_ values:[(PersonalFact,Sense)]) {
        guard !Task.isCancelled, PersonalSettings.load().mode(.photos) != .disabled else { return }
        for (prior,value) in values {
            guard let current = facts[prior.id], current.source == .photos, current == prior else { continue }
            facts[prior.id]?.sense = value
            dirty.insert(Self.shelfName(current))
        }
    }

    private static func same(_ a:PersonalFact,_ b:PersonalFact) -> Bool { var c = b; c.changed = a.changed; return a == c }

    /// Joins what happened together, in one place, or with the same people.
    private func relate(_ fresh:[PersonalFact]) {
        let events = facts.values.filter { $0.kind == .event && $0.starts != nil }, people = facts.values.filter { $0.kind == .person }
        for fact in fresh {
            var links = Set(fact.links)
            if let start = fact.starts, fact.kind != .event {
                for event in events.filter({ start >= $0.starts!.addingTimeInterval(-1800) && start <= ($0.ends ?? $0.starts!).addingTimeInterval(1800) }).prefix(3) {
                    links.insert(.init(to:event.id,relation:.sameTime))
                }
            }
            if let spot = fact.spot {
                for other in facts.values where other.id != fact.id && other.kind == .place && other.spot.map({ $0.metres(to:spot) < 250 }) == true { links.insert(.init(to:other.id,relation:.samePlace)) }
            }
            if fact.kind != .person, !fact.people.isEmpty {
                for person in people where fact.people.contains(where:{ $0.localizedCaseInsensitiveCompare(person.title) == .orderedSame }) { links.insert(.init(to:person.id,relation:.with)) }
            }
            guard links.count != fact.links.count else { continue }
            facts[fact.id]?.links = Array(links)
            dirty.insert(Self.shelfName(fact))
        }
    }
    func confirm(_ id:String,as standing:PersonalFact.Standing = .confirmed) {
        open()
        guard var fact = facts[id] else { return }
        fact.standing = standing; fact.confidence = 1; fact.fades = nil; fact.changed = Date()
        place(fact); dirty.insert(Self.shelfName(fact))
    }
    func fact(_ id:String) -> PersonalFact? { open(); return facts[id] }
    func all(_ kinds:Set<PersonalFact.Kind> = [],sources:Set<PersonalSource>? = nil) -> [PersonalFact] {
        open()
        return facts.values.filter { (kinds.isEmpty || kinds.contains($0.kind)) && sources?.contains($0.source) != false }
    }
    func ids(_ source:PersonalSource) -> Set<String> { open(); return Set(facts.values.filter { $0.source == source }.map(\.id)) }

    func remove(_ ids:some Sequence<String>) {
        open()
        for id in ids {
            guard let old = facts.removeValue(forKey:id) else { continue }
            for word in Self.words(old) { words[word]?.remove(id) }
            dirty.insert(Self.shelfName(old))
        }
    }
    /// Turning a source off takes what was worked out from it as well.
    func forget(_ source:PersonalSource) {
        open()
        let gone = Set(facts.values.filter { $0.source == source }.map(\.id))
        for id in gone { if let old = facts.removeValue(forKey:id) { for word in Self.words(old) { words[word]?.remove(id) } } }
        for fact in facts.values where fact.links.contains(where:{ gone.contains($0.to) }) {
            if fact.standing == .guess, fact.links.contains(where:{ $0.relation == .from && gone.contains($0.to) }) { remove([fact.id]); continue }
            facts[fact.id]?.links.removeAll { gone.contains($0.to) }
            dirty.insert(Self.shelfName(fact))
        }
        box.remove("facts-" + source.rawValue)
        dirty = dirty.filter { !$0.hasPrefix("facts-" + source.rawValue + "-") }
        save()
    }
    private func fade(_ now:Date = Date()) { remove(facts.values.filter { $0.standing == .guess && ($0.fades ?? .distantFuture) < now }.map(\.id)) }

    func save() {
        guard !dirty.isEmpty else { return }
        let shelves = Dictionary(grouping:facts.values,by:Self.shelfName)
        for name in dirty {
            if let list = shelves[name], !list.isEmpty { try? box.write(list,name) } else { box.remove(name) }
        }
        dirty = []
    }
    func erase() { facts = [:]; words = [:]; dirty = []; loaded = true; box.remove("facts-") }
    func counts() -> [PersonalSource:Int] { open(); return facts.values.reduce(into:[:]) { $0[$1.source,default:0] += 1 } }
    nonisolated func size(_ source:PersonalSource) -> Int { box.size("facts-" + source.rawValue) }

    struct Hit:Sendable { let fact:PersonalFact; let score:Double }
    struct Query:Sendable {
        var text = ""
        var kinds:Set<PersonalFact.Kind> = []
        var from:Date?
        var to:Date?
        var tags:[String] = []
        var near:PersonalFact.Spot?
        var limit = 12
        /// Only what this agent may see.
        var sources:Set<PersonalSource>
    }
    /// Words first, then sense, then how close in time.
    func search(_ query:Query,now:Date = Date()) async -> [Hit] {
        open(); fade(now)
        let asked = PersonalFacts.terms(query.text)
        let sense = query.text.isEmpty ? nil : await Meaning.shared.vector(query.text)
        let total = Double(max(1,facts.count))
        var hits:[Hit] = []
        let wanted = Set(query.tags.map { $0.lowercased() })
        for fact in facts.values {
            guard query.sources.contains(fact.source), query.kinds.isEmpty || query.kinds.contains(fact.kind) else { continue }
            if query.from != nil || query.to != nil {
                guard let start = fact.starts, start < query.to ?? .distantFuture, (fact.ends ?? start) >= query.from ?? .distantPast else { continue }
            }
            if !wanted.isEmpty, wanted.isDisjoint(with:fact.tags.map { $0.lowercased() }) { continue }
            if let near = query.near, (fact.spot?.metres(to:near) ?? .infinity) > 2000 { continue }
            var score = 0.0
            for word in asked where words[word]?.contains(fact.id) == true {
                score += log(1 + total / Double(words[word]!.count)) / log(1 + total)
            }
            if !asked.isEmpty { score /= Double(asked.count) }
            if let sense, let own = fact.sense { score += max(0,sense.near(own) - 0.55) * 1.6 }
            guard asked.isEmpty || score > 0.06 else { continue }
            if let start = fact.starts { score += 0.12 / (1 + abs(start.timeIntervalSince(now)) / (30 * 86400)) }
            if fact.standing == .guess { score *= 0.8 }
            hits.append(Hit(fact:fact,score:score))
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(query.limit))
    }
    func neighbours(_ id:String) -> [PersonalFact] {
        open()
        guard let fact = facts[id] else { return [] }
        let out = fact.links.compactMap { facts[$0.to] }
        let back = facts.values.filter { $0.links.contains { $0.to == id } }
        return Array((out + back).reduce(into:[String:PersonalFact]()) { $0[$1.id] = $1 }.values.prefix(12))
    }
}
