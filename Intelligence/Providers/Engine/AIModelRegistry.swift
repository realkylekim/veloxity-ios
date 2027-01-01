import Foundation

enum AICapabilities {
    struct Missing:Sendable { var no:Set<AIAbility> = [], unknown:Set<AIAbility> = [] }
    static func media(_ kind:AIMedia.Kind) -> AIAbility {
        switch kind { case .image: .vision; case .audio: .hearing; case .document: .reading; case .video: .videoSeeing }
    }
    static func needs(_ r:AIRequest) -> Set<AIAbility> {
        var set:Set<AIAbility> = [.text]
        if r.streams { set.insert(.streaming) }
        if r.searches { set.insert(.webSearch) }
        if r.schema != nil { set.insert(.structured) }
        if !r.tools.isEmpty && r.choice != .none { set.insert(.tools) }
        if ![.auto,.off].contains(r.effort) { set.insert(.reasoning) }
        for part in r.messages.flatMap(\.parts) {
            switch part {
            case .media(let m): set.insert(media(m.kind))
            case .result(let result): for m in result.media { set.insert(media(m.kind)) }
            default: break
            }
        }
        return set
    }
    static func missing(for request:AIRequest,in model:AIModel) -> Missing {
        var missing = Missing()
        for a in needs(request) {
            switch model.can(a).answer {
            case .yes: break
            case .no: missing.no.insert(a)
            case .unknown: missing.unknown.insert(a)
            }
        }
        return missing
    }
}

actor AIModelRegistry {
    let registry:AIProviderRegistry, health:AIHealth
    private let transport:any AITransport, now:AIClock
    private var loading:Set<UUID> = []
    init(_ registry:AIProviderRegistry,transport:any AITransport,health:AIHealth,now:@escaping AIClock = { Date() }) {
        self.registry = registry; self.transport = transport; self.health = health; self.now = now
    }
    static func merge(_ service:[AIModel],_ own:[AIModel],provider:UUID) -> [AIModel] {
        var models:[AIModel] = [], index:[String:Int] = [:]
        for (offset,item) in (service + own).enumerated() where !item.name.isEmpty {
            var m = item; m.provider = provider; m.own = offset >= service.count
            if let price = m.price, ![.service,.person].contains(price.source) ||
                [price.input,price.output,price.cached,price.cacheWritten].compactMap({ $0 }).contains(where:{ !$0.isFinite || $0 < 0 }) {
                m.price = nil
            }
            if let i = index[m.name] {
                let old = models[i]
                m.title = m.title ?? old.title; m.context = m.context ?? old.context; m.limit = m.limit ?? old.limit
                m.seen = old.seen ?? m.seen; m.efforts = m.efforts ?? old.efforts
                if (m.price?.source ?? .none) < (old.price?.source ?? .none) { m.price = old.price }
                m.facts = old.facts.merging(m.facts) { $0.source > $1.source ? $0 : $1 }
                models[i] = m
            } else { index[m.name] = models.count; models.append(m) }
        }
        return models
    }
    @discardableResult
    func refresh(_ id:UUID,maxAge:TimeInterval = 86400,force:Bool = false) async throws -> [AIModel] {
        let state = registry.snapshot.value, date = now()
        guard let p = state.provider(id), p.isOn else { throw AIFault(.missing,"Provider unavailable.") }
        if !force, let last = state.refreshed[id], date.timeIntervalSince(last) < maxAge { return state.models(id) }
        guard !loading.contains(id) else { return state.models(id) }
        guard AIPrivacy.online(p.reach,state.routing) else { throw AIFault(.offline,"Offline mode.") }
        loading.insert(id); defer { loading.remove(id) }
        let adapter = try AIAdapters.of(p.dialect)
        var tried:Set<UUID> = []
        while true {
            try Task.checkCancellation()
            let key = try await registry.keys.next(p,excluding:tried)
            guard registry.snapshot.value.provider(id) == p else { throw AIFault(.setup,"Provider changed.") }
            do {
                let list = try await adapter.models(AILine(provider:p,secret:key,transport:AIBoundTransport(base:transport,provider:p,snapshot:registry.snapshot)))
                try await registry.listed(list,for:p,at:date)
                return registry.snapshot.value.models(id)
            } catch let fault as AIFault {
                guard await registry.keys.failed(key,for:p,fault:fault) else { throw AIEngine.fault(fault) }
                tried.insert(key.id)
            } catch { throw AIEngine.fault(error) }
        }
    }
    struct Pick:Sendable {
        var model:AIModel, favourite:Bool, recent:Int?, latency:Double?
        var price:AIPrice? { model.price }
    }
    func search(_ text:String = "",abilities:Set<AIAbility> = [],showUnknown:Bool = false,
                favouritesOnly:Bool = false,provider:UUID? = nil) async -> [Pick] {
        let state = registry.snapshot.value
        var picks:[Pick] = []
        for p in state.providers where p.isOn && (provider == nil || provider == p.id) {
            for m in state.models(p.id) {
                let fav = state.favourites.contains(m.id)
                guard !favouritesOnly || fav, text.isEmpty || [m.name,m.title ?? "",p.name].contains(where:{ $0.localizedCaseInsensitiveContains(text) }),
                      abilities.allSatisfy({ m.can($0).answer == .yes || (showUnknown && m.can($0).answer == .unknown) }) else { continue }
                picks.append(Pick(model:m,favourite:fav,recent:state.recents.firstIndex(of:m.id),latency:await health.status(m.id).latency))
            }
        }
        return picks.sorted { a,b in a.favourite != b.favourite ? a.favourite : (a.recent ?? .max) < (b.recent ?? .max) }
    }
}
