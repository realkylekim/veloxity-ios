import Foundation

/// The shield for questions that do not go through the engine: the account's own cloud, and plans people bring along.
/// They end at models of other companies too, so nothing true goes there either.
struct ShieldLine:Sendable {
    private let session:ShieldSession, provider:AIProvider
    /// Lines of the instructions the app has written itself.
    @TaskLocal static var own:Set<String> = []
    private var stream:ShieldRestorer
    let receipt:ShieldReceipt
    private(set) var request:AIRequest

    /// Covers everything of the request, or asks, or refuses, exactly as the engine does for a service of one's own.
    static func open(_ request:AIRequest,to name:String,id:UUID,service:String) async throws -> ShieldLine {
        var provider = AIProvider(); provider.id = id; provider.name = name; provider.service = service; provider.base = "https://" + service + ".invalid"
        var ask = CustomProvider.shielding(AIAsk(AILabelled(request)))
        ask.labelled.request = request; ask.own = own.union(ShieldSession.lines(AnswerArt.guide))
        let shield = try AIHub.shared.engine().shield
        let plan = try await shield.prepare(request,provider,ask,.chat,previous:nil,now:Date())
        if shield.book.snapshot.previews, !plan.receipt.counts.isEmpty {
            let size = plan.request.system.utf8.count + plan.request.messages.reduce(0) { $0 + $1.text.utf8.count }
            let shown = AIPrivacy.Preview(provider:provider,request:plan.request,wire:nil,bytes:size,tokens:AIContext.estimate(plan.request),masked:plan.session.count,report:.init())
            guard await AIConsent.shared.show(shown) else { throw AIFault.kept("Preview declined.") }
        }
        try? await shield.vault.record(plan.receipt,scope:plan.scope); ask.didShield?(plan.receipt)
        return ShieldLine(session:plan.session,provider:provider,stream:ShieldRestorer(plan.session),receipt:plan.receipt,request:plan.request)
    }
    /// For work that is carried out on a server. A letter to a made-up person helps nobody, so nothing is exchanged there:
    /// the person decides, and without a yes it is not sent.
    static func permit(_ texts:[String],to name:String) async throws {
        var provider = AIProvider(); provider.id = AIPlace.cloud.id.provider; provider.name = "Veloxity Cloud"; provider.service = "cloud"
        let shield = try AIHub.shared.engine().shield, settings = shield.book.snapshot, place = HybridRuntime.placement
        let mode = settings.mode(provider:provider.id,dot:place.dot,conversation:place.conversation)
        var session = ShieldSession(mode:mode,kinds:settings.kinds,words:settings.words,known:mode == .off ? [] : await AIHub.known(),keep:AIHub.keep(),names:AIHub.naming)
        for text in texts { _ = session.preview(text) }
        guard session.count > 0 else { return }
        let question = ShieldQuestion(provider:provider,reason:.outward,counts:session.counts,items:session.items,tool:name)
        guard mode != .localOnly, await AIConsent.shared.shielded(question) else { throw AIFault(.shielded,"Not sent.") }
    }
    mutating func feed(_ text:String) throws -> String { try stream.feed(text) }
    mutating func finish() -> String { stream.finish() }
    /// The whole answer so far, as services send it that repeat themselves with every piece. What could still become a stand-in waits.
    func whole(_ text:String,final:Bool) throws -> String { var one = ShieldRestorer(session); let head = try one.feed(text); return final ? head + one.finish() : head }

    /// What a tool is given. Outside of this device covered details stay covered until the person says otherwise.
    func arguments(_ tool:String,_ given:AgentArguments,outward:Set<String>) async throws -> AgentArguments {
        guard outward.contains(tool), let json = AIJSON(any:given.raw) else { return given }
        var again = session
        let hidden = again.cover(AIRequest(model:"",system:"",messages:[AIMessage(.assistant,[.call(AIToolCall(id:"0",name:tool,arguments:json))])]))
        guard case .call(let call)? = hidden.messages.first?.parts.first, call.arguments != json else { return given }
        let real = try await ToolPrivacyGateway(session:again,provider:provider,ask:CustomProvider.shielding(AIAsk(AILabelled(AIRequest(model:"",system:""))))).resolve(call)
        return AgentArguments(json:real.arguments.string) ?? given
    }

    /// A request body with messages as most services take them: text, pictures and files as data addresses.
    static func cover(_ body:Object,to name:String,id:UUID,service:String) async throws -> (Object,ShieldLine) {
        guard let messages = body["messages"] as? [Object] else { throw AIFault(.setup,"No messages.") }
        var request = AIRequest(model:body["model"] as? String ?? "",system:""), places:[Int?] = []
        for one in messages {
            let role = one["role"] as? String
            if role == "system", let text = one["content"] as? String { request.system += (request.system.isEmpty ? "" : "\n\n") + text; places.append(nil); continue }
            var parts:[AIPart] = []
            if let text = one["content"] as? String { parts = [.text(text)] }
            for part in one["content"] as? [Object] ?? [] {
                if let text = part["text"] as? String { parts.append(.text(text)) }
                else if let address = (part["image_url"] as? Object)?["url"] as? String ?? (part["file"] as? Object)?["file_data"] as? String, let media = media(address) { parts.append(.media(media)) }
                // What is not understood is not sent on unseen.
                else { throw AIFault(.shielded,"Unknown part.") }
            }
            places.append(request.messages.count); request.messages.append(AIMessage(role == "assistant" ? .assistant : .user,parts))
        }
        let line = try await open(request,to:name,id:id,service:service)
        var out = body, all:[Object] = [], told = false
        for (one,place) in zip(messages,places) {
            var next = one
            guard let place else { if !told { next["content"] = line.request.system; all.append(next); told = true }; continue }
            let parts = line.request.messages[place].parts
            if one["content"] is String { next["content"] = line.request.messages[place].text }
            else {
                next["content"] = parts.compactMap { part -> Object? in
                    switch part {
                    case .text(let t): return ["type":"text","text":t]
                    case .media(let m):
                        let address = "data:" + m.mime + ";base64," + m.data.base64EncodedString()
                        return m.kind == .image ? ["type":"image_url","image_url":["url":address]] : ["type":"file","file":["file_data":address]]
                    default: return nil
                    }
                }
            }
            all.append(next)
        }
        out["messages"] = all; return (out,line)
    }
    private static func media(_ address:String) -> AIMedia? {
        guard address.hasPrefix("data:"), let comma = address.firstIndex(of:","), let data = Data(base64Encoded:String(address[address.index(after:comma)...])) else { return nil }
        let mime = String(address[address.index(address.startIndex,offsetBy:5)..<comma].split(separator:";").first ?? "")
        return AIMedia(mime.hasPrefix("image/") ? .image : mime.hasPrefix("audio/") ? .audio : mime.hasPrefix("video/") ? .video : .document,mime,data)
    }
}
