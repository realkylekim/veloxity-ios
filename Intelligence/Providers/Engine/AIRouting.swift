import Foundation

enum AITask:String,Codable,CaseIterable,Sendable {
    case chat, reasoning, coding, computer, companion, vision, voice, memory, embeddings, research
    case background, personal, speech, transcription, image, video, rerank
    /// What a model must not be known to lack.
    var ability:AIAbility {
        switch self {
        case .vision: .vision
        case .speech: .speech
        case .transcription: .transcription
        case .image: .imageMaking
        case .video: .videoMaking
        case .rerank: .reranking
        case .embeddings: .embeddings
        default: .text
        }
    }
    /// What puts one model before another, without shutting any out.
    var wish:AIAbility? {
        switch self {
        case .reasoning, .research, .coding: .reasoning
        case .computer, .personal, .background: .tools
        case .voice: .realtime
        default: nil
        }
    }
    /// Tasks that any model which writes can do take the chat's model when they have none of their own.
    var talks:Bool { ability == .text || self == .vision }
}
enum AIRouteMode:String,Codable,CaseIterable,Sendable {
    case manual, automatic, localFirst, cloudFirst, privacyFirst, performance, cost, rules
}
enum AIPlace:Hashable,Codable,Sendable {
    case device, cloud, model(AIModelID)
    var id:AIModelID {
        switch self {
        case .model(let id): id
        case .device: AIModelID(provider:UUID(uuidString:"00000000-0000-0000-0000-000000000001")!,name:"device")
        case .cloud: AIModelID(provider:UUID(uuidString:"00000000-0000-0000-0000-000000000002")!,name:"cloud")
        }
    }
}
struct AIDotModels:Codable,Sendable {
    var main:AIPlace?, spare:AIPlace?, reasoning:AIPlace?, vision:AIPlace?, voice:AIPlace?, tools:AIPlace?
    func choices(_ task:AITask,_ request:AIRequest) -> [AIPlace] {
        var result:[AIPlace?] = []
        if !request.tools.isEmpty { result.append(tools) }
        if task == .vision || AICapabilities.needs(request).contains(.vision) { result.append(vision) }
        if [.voice,.speech,.transcription].contains(task) { result.append(voice) }
        if task == .reasoning || AICapabilities.needs(request).contains(.reasoning) { result.append(reasoning) }
        return (result + [main,spare]).compactMap { $0 }
    }
    mutating func remove(_ id:UUID) {
        for path in [\Self.main,\.spare,\.reasoning,\.vision,\.voice,\.tools] where self[keyPath:path]?.id.provider == id {
            self[keyPath:path] = nil
        }
    }
}
struct AIRule:Sendable,Codable {
    enum Action:String,Codable,Sendable { case ordered, balance, parallel }
    var task:AITask?, dot:UUID?, pictures:Bool?, length:ClosedRange<Int>?, labels:Set<AIDatum>?
    var lowBattery:Bool?, wifi:Bool?, startHour:Int?, endHour:Int?, costOver:Double?, language:String?
    var places:[AIPlace], action = Action.ordered

    func matches(_ ask:AIAsk,_ cost:Double?) -> Bool {
        let env = ask.environment, a = startHour ?? 0, b = endHour ?? 24
        let hour = env.hour
        if let task, task != ask.task { return false }
        if let dot, dot != ask.dot { return false }
        if let pictures, pictures != AICapabilities.needs(ask.labelled.request).contains(.vision) { return false }
        if let length, !length.contains(AIContext.estimate(ask.labelled.request)) { return false }
        if let labels, !labels.isSubset(of:ask.labelled.kinds) { return false }
        if let lowBattery, lowBattery != env.lowBattery { return false }
        if let wifi, wifi != env.wifi { return false }
        if let language, language != env.language { return false }
        if let costOver, (cost ?? -.infinity) <= costOver { return false }
        return a <= b ? hour >= a && hour < b : hour >= a || hour < b
    }
}
struct AIRouting:Sendable,Codable {
    var mode = AIRouteMode.manual
    var choices:[AITask:[AIPlace]] = [:]
    func chosen(_ task:AITask) -> [AIPlace] {
        let own = choices[task] ?? []
        guard task != .chat, task.talks else { return own }
        return own + (choices[.chat] ?? []).filter { !own.contains($0) }
    }
    var dots:[UUID:AIDotModels] = [:]
    var mayLeave:Set<AITask> = []
    var rules:[AIRule] = []
    var offline = false, allowNetwork = false
    mutating func remove(_ id:UUID) {
        for k in choices.keys { choices[k]?.removeAll { $0.id.provider == id } }
        for k in dots.keys { dots[k]?.remove(id) }
        for i in rules.indices { rules[i].places.removeAll { $0.id.provider == id } }
    }
}
extension AIReach {
    var level:Int { self == .device ? 0 : self == .network ? 1 : 2 }
}
struct AIRoute:Sendable {
    enum Reason:String,Sendable {
        case explicit, dot, preferred, rule, available, disabled, missingAbility, noPermission
        case breaker, budget, offline, context, unselected
    }
    struct Entry:Sendable {
        var place:AIPlace, reason:Reason
        var cost:Double?, latency:Double?
        var load = 0
    }
    var chain:[Entry] = [], excluded:[Entry] = []
    var origin:AIReach?
    var action = AIRule.Action.ordered
    var failure:AIFault {
        let reasons = excluded.map(\.reason)
        if reasons.contains(.noPermission) { return AIFault(.notAllowed,"Permission required.") }
        if reasons.contains(.offline) { return AIFault(.offline,"Offline mode.") }
        if reasons.contains(.budget) { return AIFault(.overBudget,"Budget exceeded.") }
        if reasons.contains(.context) { return AIFault(.tooLong,"Context too small.") }
        if reasons.contains(.breaker) { return AIFault(.busy,"Temporarily unavailable.") }
        return AIFault(.unsupported,"No suitable model.")
    }
}
