import Foundation

actor AIProviderRegistry {
    static let changed = Notification.Name("AIProviderRegistry.changed")
    struct State:Codable,Sendable {
        var providers:[AIProvider] = []
        var listed:[UUID:[AIModel]] = [:], refreshed:[UUID:Date] = [:]
        var favourites:Set<AIModelID> = [], recents:[AIModelID] = []
        var routing = AIRouting()
        func provider(_ id:UUID) -> AIProvider? { providers.first { $0.id == id } }
        func models(_ id:UUID) -> [AIModel] {
            guard let p = provider(id) else { return [] }
            return AIModelRegistry.merge(listed[id] ?? [],p.models,provider:id)
        }
        func model(_ id:AIModelID) -> AIModel? { models(id.provider).first { $0.id == id } }
        mutating func clear(_ id:UUID) {
            listed[id] = nil; refreshed[id] = nil
            favourites = favourites.filter { $0.provider != id }
            recents.removeAll { $0.provider == id }
            routing.remove(id)
        }
    }
    final class Snapshot:@unchecked Sendable {
        private let lock = NSLock()
        private var state:State
        fileprivate init(_ state:State) { self.state = state }
        var value:State { lock.withLock { state } }
        fileprivate func set(_ new:State) { lock.withLock { state = new } }
    }
    nonisolated let snapshot:Snapshot
    nonisolated let keys:AIKeyRing
    private let file:AIFile
    init(folder:URL = AIFile.root,vault:AIVault = AIVault(),now:@escaping AIClock = { Date() }) throws {
        let file = try AIFile(folder,"providers.json")
        var state = try file.load(State())
        if Set(state.providers.map(\.id)).count != state.providers.count ||
            state.providers.contains(where:{ !Self.valid($0) }) {
            try file.quarantine()
            state = State()
        }
        self.file = file; snapshot = Snapshot(state); keys = AIKeyRing(vault,now:now)
    }
    private static func valid(_ p:AIProvider) -> Bool {
        func address(_ value:String) -> Bool {
            guard let u = URLComponents(string:value), u.host?.isEmpty == false,
                  u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { return false }
            return u.scheme == "https" || (u.scheme == "http" && AIReach(value) != .internet && p.network.plain)
        }
        func safe(_ key:String) -> Bool {
            let k = key.lowercased().filter(\.isLetter)
            if ["maxtokens","maxoutputtokens","maxcompletiontokens","tokenlimit","tokenizer"].contains(k) { return true }
            return !["authorization","apikey","password","secret","cookie","credential","signature","accesskey"].contains(where:k.contains)
                && !k.hasSuffix("token") && !["key","auth","sig","xauth","xkey"].contains(k)
        }
        func clean(_ json:AIJSON) -> Bool {
            switch json {
            case .object(let o): return o.allSatisfy { safe($0.key) && clean($0.value) }
            case .list(let l): return l.allSatisfy(clean)
            case .text(let s): return !AIMask.containsCredential(s)
            default: return true
            }
        }
        guard address(p.base), ![AIPlace.device.id.provider,AIPlace.cloud.id.provider].contains(p.id) else { return false }
        if let proxy = p.network.proxy {
            guard let u = URLComponents(string:proxy), u.user == nil, u.password == nil, u.query == nil,
                  u.fragment == nil, !proxy.contains("@") else { return false }
        }
        if case .oauth(let o) = p.auth {
            guard address(o.token), address(o.authorize), o.device.map(address) != false,
                  let redirect = URLComponents(string:o.redirect), redirect.user == nil,
                  redirect.password == nil, redirect.query == nil, redirect.fragment == nil else { return false }
        }
        if case .header(_,let prefix) = p.auth {
            guard prefix.isEmpty || prefix.range(of:#"^[A-Za-z][A-Za-z0-9_-]{0,24} $"#,options:.regularExpression) != nil,
                  !AIMask.containsCredential(prefix) else { return false }
        }
        guard p.extra.map({ $0.object != nil && clean($0) }) != false else { return false }
        var fields = [p.headers,p.query,p.place]
        if let c = p.custom {
            for call in [c.chat,c.list,c.embeddings].compactMap({ $0 }) {
                guard clean(call.body), !call.path.contains("?"), !call.path.contains("://"), !call.path.hasPrefix("//") else { return false }
                fields.append(call.headers)
            }
        }
        let reserved:String?
        switch p.auth {
        case .header(let name,_),.query(let name): reserved = name.lowercased()
        default: reserved = nil
        }
        if let reserved, fields.contains(where:{ $0.keys.contains { $0.lowercased() == reserved } }) { return false }
        guard p.models.allSatisfy({ !AIMask.containsCredential($0.name) && !AIMask.containsCredential($0.title ?? "") }),
              !AIMask.containsCredential(p.service), !AIMask.containsCredential(p.icon ?? "") else { return false }
        return fields.allSatisfy { $0.allSatisfy { safe($0.key) && !AIMask.containsCredential($0.value) } }
            && !AIMask.containsCredential(p.base) && !AIMask.containsCredential(p.name)
    }
    private func commit(_ state:State) throws {
        try file.save(state); snapshot.set(state)
        NotificationCenter.default.post(name:Self.changed,object:self)
    }
    func put(_ provider:AIProvider,at index:Int? = nil) throws {
        guard Self.valid(provider) else { throw AIFault(.setup,"Invalid address or secret in settings.") }
        var state = snapshot.value, p = provider
        p.models = AIModelRegistry.merge([],p.models,provider:p.id)
        let oldIndex = state.providers.firstIndex { $0.id == p.id }
        if let i = oldIndex {
            let old = state.providers.remove(at:i)
            if old.base != p.base || old.auth != p.auth || old.dialect != p.dialect {
                try keys.vault.replace(p.id,with:[])
                state.clear(p.id)
            }
        }
        state.providers.insert(p,at:max(0,min(index ?? oldIndex ?? state.providers.count,state.providers.count)))
        try commit(state)
    }
    func enable(_ id:UUID,_ enabled:Bool) throws {
        guard var p = snapshot.value.provider(id) else { throw AIFault(.missing,"Provider missing.") }
        p.isOn = enabled; try put(p)
    }
    func remove(_ id:UUID) throws {
        var state = snapshot.value
        try keys.vault.replace(id,with:[])
        state.providers.removeAll { $0.id == id }; state.clear(id)
        try commit(state)
    }
    func configure(_ routing:AIRouting) throws {
        var state = snapshot.value; state.routing = routing; try commit(state)
    }
    func listed(_ models:[AIModel],for p:AIProvider,at date:Date) throws {
        var state = snapshot.value
        guard state.provider(p.id) == p, (state.refreshed[p.id] ?? .distantPast) <= date else { return }
        state.listed[p.id] = models.filter {
            !AIMask.containsCredential($0.name) && !AIMask.containsCredential($0.title ?? "")
        }.map { item in
            var m = item; m.provider = p.id; m.own = false; m.seen = date
            m.facts = m.facts.mapValues { AIFact(answer:$0.answer,source:.service) }
            if m.price?.source != .service { m.price = nil }
            return m
        }
        state.refreshed[p.id] = date; try commit(state)
    }
    func mark(_ id:AIModelID,favourite:Bool? = nil) throws {
        var state = snapshot.value
        guard state.provider(id.provider) != nil else { return }
        if let favourite {
            if favourite { state.favourites.insert(id) } else { state.favourites.remove(id) }
        } else {
            state.recents.removeAll { $0 == id }; state.recents.insert(id,at:0)
            state.recents = Array(state.recents.prefix(50))
        }
        try commit(state)
    }
}
