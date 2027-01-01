import Foundation

struct AIAsk:Sendable {
    typealias Runner = @Sendable (AIRequest) -> AsyncThrowingStream<AIEvent,Error>
    struct Environment:Sendable {
        var lowBattery:Bool?, wifi:Bool?, language:String?
        var hour = Calendar.current.component(.hour,from:Date())
    }
    var labelled:AILabelled, task:AITask, dot:UUID?, conversation:UUID?
    var chain:[AIPlace]?, origin:AIReach?, previous:UUID?
    var environment = Environment()
    var permission:(@Sendable (AIPrivacy.Question) async -> Bool)?
    var preview:(@Sendable (AIPrivacy.Preview) async -> Bool)?
    /// Show it only for services that are set to it. Otherwise everything is shown.
    var previewsOnWish = false
    var device:Runner?, cloud:Runner?
    var builtins:[AIPlace:AIModel] = [:]
    var builtinAdapters:[AIPlace:any AIAdapter] = [:]
    var cloudGrants = AIGrants()
    var summarize:AIContext.Summary?
    var resume = false
    var didFit:(@Sendable (AIPlace,AIContext.Report)->Void)?
    var didBook:(@Sendable (AICall)->Void)?
    var didChoose:(@Sendable (AIPlace)->Void)?
    var parallelProgress:AIEnsemble.Progress?
    var textTools = false, forceTextTools = false
    var fleeting = false, outward:Set<String>?
    /// The conversation whose stand-ins are used, also when nothing about it may be written down.
    var talk:UUID?
    /// Lines of the instructions the app has written itself.
    var own:Set<String> = []
    var place:UUID? { talk ?? conversation }
    var reveal:(@Sendable (ShieldQuestion) async -> Bool)?
    var unsafe:(@Sendable (ShieldQuestion) async -> Bool)?
    var didShield:(@Sendable (ShieldReceipt)->Void)?
    init(_ labelled:AILabelled,task:AITask = .chat,dot:UUID? = nil,conversation:UUID? = nil,
         chain:[AIPlace]? = nil,model:AIModelID? = nil) {
        self.labelled = labelled; self.task = task; self.dot = dot; self.conversation = conversation
        self.chain = model.map { [.model($0)] } ?? chain
    }
    func target(_ place:AIPlace,_ state:AIProviderRegistry.State) -> (AIProvider,AIModel)? {
        if case .model(let id) = place {
            guard let p = state.provider(id.provider), let m = state.model(id) else { return nil }
            return (p,m)
        }
        guard (place == .device ? device : cloud) != nil || builtinAdapters[place] != nil else { return nil }
        var p = AIProvider()
        p.id = place.id.provider; p.service = place.id.name; p.auth = .none
        p.base = place == .device ? "https://localhost" : "https://cloud.invalid"
        if place == .device {
            p.grants.masks = false
            for kind in AIDatum.allCases { p.grants.answers[kind] = .allow }
        } else { p.grants = cloudGrants }
        var m = builtins[place] ?? AIModel(name:place.id.name,provider:p.id)
        m.provider = p.id
        return (p,m)
    }
}

struct AIRouter:Sendable {
    let registry:AIProviderRegistry, health:AIHealth, usage:AIUsageBook, context:AIContext

    static func permits(_ reach:AIReach,from start:AIReach?,task:AITask,routing:AIRouting) -> Bool {
        guard AIPrivacy.online(reach,routing) else { return false }
        guard let start, reach.level > start.level else { return true }
        return routing.mode != .privacyFirst && !routing.offline && routing.mayLeave.contains(task)
    }
    func route(_ ask:AIAsk) async throws -> AIRoute {
        let state = registry.snapshot.value, routing = state.routing, request = ask.labelled.request
        let dot = ask.dot.flatMap { routing.dots[$0] }?.choices(ask.task,request) ?? []
        let preferred = routing.chosen(ask.task)
        var targets:[AIPlace:(AIProvider,AIModel)] = [:], all:[AIPlace] = [.device,.cloud]
        for place in all { targets[place] = ask.target(place,state) }
        for p in state.providers {
            for m in state.models(p.id) {
                let place = AIPlace.model(m.id)
                targets[place] = (p,m); all.append(place)
            }
        }
        let baseline = (dot + preferred + all).lazy.compactMap { targets[$0]?.1 }.first
        let cost = baseline.flatMap { AICost.before(request,$0) }
        let rule = routing.mode == .rules && ask.chain == nil ? routing.rules.first { $0.matches(ask,cost) } : nil
        var selected = ask.chain ?? rule?.places ?? (dot + preferred)
        let configured = selected.first
        let fixed = ask.chain != nil || rule != nil || routing.mode == .manual
        if !fixed {
            // A list from a service also holds models that cannot talk at all. Only ones the person has used or
            // marked, or that are said to be able to, are taken without being chosen.
            let known = Set(state.recents).union(state.favourites)
            func vouched(_ place:AIPlace) -> Bool {
                guard case .model(let id) = place else { return true }
                return targets[place].map { $0.1.can(ask.task.ability).answer == .yes || ask.task.talks && known.contains(id) } == true
            }
            let wish = ask.task.wish
            let others = all.filter(vouched)
            selected += wish.map { w in others.filter { targets[$0]?.1.can(w).answer == .yes } + others.filter { targets[$0]?.1.can(w).answer != .yes } } ?? others
        }
        func reach(_ place:AIPlace) -> AIReach? {
            if place == .device { return .device }
            if place == .cloud { return .internet }
            return targets[place]?.0.reach ?? state.provider(place.id.provider)?.reach
        }
        func level(_ place:AIPlace) -> Int { reach(place)?.level ?? 3 }
        if !fixed {
            switch routing.mode {
            case .localFirst,.privacyFirst: selected.sort { level($0) < level($1) }
            case .cloudFirst: selected.sort { level($0) > level($1) }
            default: break
            }
        }
        let stored = try await usage.origin(ask.conversation)
        let previous = ask.previous.flatMap { id -> AIReach? in
            if id == AIPlace.device.id.provider { return .device }
            if id == AIPlace.cloud.id.provider { return .internet }
            return state.provider(id)?.reach ?? .device
        }
        let first = selected.first { targets[$0] != nil }
        let start = [stored,ask.origin,previous,configured.flatMap(reach),first.flatMap(reach)]
            .compactMap { $0 }.min { $0.level < $1.level }
        let included = Set(selected)
        var result = AIRoute(), seen:Set<AIPlace> = []
        result.origin = start
        result.action = rule?.action ?? .ordered
        for place in selected + all where seen.insert(place).inserted {
            var entry = AIRoute.Entry(place:place,reason:ask.chain != nil ? .explicit : rule != nil ? .rule :
                dot.contains(place) ? .dot : preferred.contains(place) ? .preferred : .available)
            func exclude(_ reason:AIRoute.Reason) { entry.reason = reason; result.excluded.append(entry) }
            try Task.checkCancellation()
            guard included.contains(place) else { exclude(.unselected); continue }
            guard let (p,m) = targets[place], p.isOn else { exclude(.disabled); continue }
            guard AIPrivacy.online(p.reach,routing) else { exclude(.offline); continue }
            guard Self.permits(p.reach,from:start,task:ask.task,routing:routing) else { exclude(.noPermission); continue }
            switch AIPrivacy.check(ask.labelled,provider:p,routing:routing) {
            case .refused: exclude(.noPermission); continue
            case .ask where ask.permission == nil: exclude(.noPermission); continue
            default: break
            }
            if p.grants.previews && ask.preview == nil { exclude(.noPermission); continue }
            var needs = AICapabilities.needs(request)
            if [.embeddings,.rerank,.speech,.image,.video,.transcription].contains(ask.task) { needs = [] }
            needs.insert(ask.task.ability)
            if ask.textTools { needs.remove(.tools) }
            if ask.task == .image, AICapabilities.needs(request).contains(.vision) { needs.insert(.imageEditing) }
            if request.streams && m.can(.streaming).answer == .no { needs.remove(.streaming) }
            if ask.previous != nil || stored != nil || ask.origin != nil {
                needs.subtract([.hearing,.reading,.videoSeeing,.vision])
                needs.insert(ask.task.ability)
            }
            if needs.contains(where:{ m.can($0).answer == .no }) { exclude(.missingAbility); continue }
            let status = await health.status(m.id)
            guard status.available, status.active < p.network.parallel else { exclude(.breaker); continue }
            guard let fit = try? await context.fit(request,to:m,service:p.service,previous:ask.previous) else {
                exclude(.context); continue
            }
            entry.load = status.active; entry.latency = status.latency
            entry.cost = AICost.before(fit.request,m,input:fit.report.input)
            do { try await usage.check([.init(model:m.id,dot:ask.dot,cost:entry.cost)]) }
            catch let fault as AIFault where fault.kind == .overBudget { exclude(.budget); continue }
            result.chain.append(entry)
        }
        if rule?.action == .balance { result.chain = AIBalance.leastLoaded(result.chain) }
        if !fixed {
            switch routing.mode {
            case .cost: result.chain.sort { ($0.cost ?? .infinity) < ($1.cost ?? .infinity) }
            case .performance: result.chain.sort { ($0.latency ?? .infinity) < ($1.latency ?? .infinity) }
            default: break
            }
        }
        return result
    }
}
