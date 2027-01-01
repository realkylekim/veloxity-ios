import Foundation

struct AIBoundTransport:AITransport {
    let base:any AITransport, provider:AIProvider
    var snapshot:AIProviderRegistry.Snapshot? = nil
    private func verify(_ request:URLRequest) throws {
        try Task.checkCancellation()
        guard let url = request.url, url.user == nil, url.password == nil, let host = url.host()?.lowercased(),
              let root = URL(string:provider.base) else { throw AIFault(.notAllowed,"Invalid destination.") }
        if let state = snapshot?.value {
            guard AIPrivacy.online(AIReach(url.absoluteString),state.routing) else { throw AIFault(.offline,"Offline mode.") }
            if ![AIPlace.device.id.provider,AIPlace.cloud.id.provider].contains(provider.id),
               state.provider(provider.id) != provider { throw AIFault(.notAllowed,"Provider changed.") }
        }
        if host == root.host()?.lowercased(), url.scheme == root.scheme ||
            root.scheme == "https" && url.scheme == "wss" || root.scheme == "http" && url.scheme == "ws" { return }
        if url.scheme == "https" {
            switch provider.auth {
            case .oauth(let o) where URL(string:o.token) == url: return
            case .google where host == "oauth2.googleapis.com" && url.path == "/token": return
            case .aws where host == "sts.amazonaws.com" || host.hasPrefix("sts.") && host.hasSuffix(".amazonaws.com"): return
            default: break
            }
        }
        throw AIFault(.notAllowed,"Unexpected destination.")
    }
    func send(_ request:URLRequest,_ p:AIProvider) async throws -> (Data,HTTPURLResponse) {
        try verify(request); return try await base.send(request,p)
    }
    func open(_ request:URLRequest,_ p:AIProvider) async throws -> (AsyncThrowingStream<Data,Error>,HTTPURLResponse) {
        try verify(request); return try await base.open(request,p)
    }
    func socket(_ request:URLRequest,_ p:AIProvider) async throws -> any AISocket {
        try verify(request); return try await base.socket(request,p)
    }
}

extension AIEngine {
    enum Operation:Sendable {
        case chat, embed, rerank, speak(String), hear(String?), draw(String?), film(@Sendable (Double)->Void)
    }
    enum Output:Sendable {
        case chat(AIStop), vectors([[Double]],AIUsage), scores([(index:Int,score:Double)]), media([AIMedia]), text(String)
    }
    func auxiliary(_ ask:AIAsk,_ task:AITask,_ texts:[String],_ media:[AIMedia],_ op:Operation) async throws -> Output {
        var a = ask; a.task = task
        a.labelled.replace([AIMessage(.user,texts.map(AIPart.text) + media.map(AIPart.media))])
        a.labelled.request.streams = false; a.labelled.request.tools = []; a.labelled.request.system = ""
        return try await run(a,op:op) { _ in }
    }
    func embed(_ texts:[String],_ ask:AIAsk) async throws -> (vectors:[[Double]],usage:AIUsage) {
        guard case .vectors(let v,let u) = try await auxiliary(ask,.embeddings,texts,[],.embed) else { throw Self.invalid }
        return (v,u)
    }
    func rerank(_ query:String,_ texts:[String],_ ask:AIAsk) async throws -> [(index:Int,score:Double)] {
        guard case .scores(let v) = try await auxiliary(ask,.rerank,[query]+texts,[],.rerank) else { throw Self.invalid }
        return v
    }
    func speak(_ text:String,voice:String,_ ask:AIAsk) async throws -> AIMedia {
        guard case .media(let v) = try await auxiliary(ask,.speech,[text],[],.speak(voice)), let m = v.first else { throw Self.invalid }
        return m
    }
    func hear(_ audio:AIMedia,language:String? = nil,_ ask:AIAsk) async throws -> String {
        guard case .text(let v) = try await auxiliary(ask,.transcription,[],[audio],.hear(language)) else { throw Self.invalid }
        return v
    }
    func draw(_ prompt:String,from:[AIMedia] = [],size:String? = nil,_ ask:AIAsk) async throws -> [AIMedia] {
        guard case .media(let v) = try await auxiliary(ask,.image,[prompt],from,.draw(size)) else { throw Self.invalid }
        return v
    }
    func film(_ prompt:String,from:[AIMedia] = [],_ ask:AIAsk,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia {
        guard case .media(let v) = try await auxiliary(ask,.video,[prompt],from,.film(progress)), let m = v.first else { throw Self.invalid }
        return m
    }
    static let invalid = AIFault(.unreadable,"Invalid answer.")
    func invoke(_ op:Operation,_ request:AIRequest,_ adapter:any AIAdapter,_ line:AILine,_ mask:ShieldSession) async throws -> Output {
        var texts:[String] = [], media:[AIMedia] = []
        for part in request.messages.flatMap(\.parts) {
            if case .text(let text) = part { texts.append(text) }
            if case .media(let m) = part { media.append(m) }
        }
        let model = request.model, prompt = texts.first ?? ""
        switch op {
        case .chat: throw Self.invalid
        case .embed:
            let (v,u) = try await adapter.embed(texts,model:model,line)
            guard v.reduce(0,{ $0 + $1.count }) <= AIEventState.totalLimit/8 else { throw Self.invalid }
            return .vectors(v,u)
        case .rerank:
            let scores = try await adapter.rerank(prompt,Array(texts.dropFirst()),model:model,line)
            guard scores.count <= AIEventState.totalLimit/16 else { throw Self.invalid }
            return .scores(scores)
        case .speak(let voice): return try checked([try await adapter.speak(prompt,voice:voice,model:model,line)])
        case .hear(let language):
            guard let m = media.first else { throw AIFault(.unsupported,"Audio required.") }
            let text = try await adapter.hear(m,language:language,model:model,line)
            guard text.utf8.count <= AIEventState.totalLimit else { throw Self.invalid }
            return .text(try mask.restore(text,limit:AIEventState.totalLimit))
        case .draw(let size): return try checked(try await adapter.draw(prompt,from:media,size:size,model:model,line))
        case .film(let progress): return try checked([try await adapter.film(prompt,from:media,model:model,line,progress:progress)])
        }
    }
    private func checked(_ media:[AIMedia]) throws -> Output {
        guard media.reduce(0,{ $0 + $1.data.count }) <= AIEventState.totalLimit else { throw Self.invalid }
        return .media(media)
    }
}
