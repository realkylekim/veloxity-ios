import Foundation

struct ToolPrivacyGateway:Sendable {
    let session:ShieldSession, provider:AIProvider, ask:AIAsk
    func resolve(_ call:AIToolCall) async throws -> AIToolCall {
        let spec = ask.labelled.request.tools.first { $0.name == call.name }
        let outward = spec == nil || (ask.outward?.contains(call.name) ?? true)
        var hits:[ShieldSession.Entry] = [], room = AIEventState.eventLimit
        let stream = ShieldRestorer(session,local:true,excludeCredentials:outward)
        func decode(_ value:String) throws -> String {
            var channel = stream
            let text = try channel.feed(value) + channel.finish()
            hits += channel.hits
            guard text.utf8.count <= room else { throw AIFault(.tooLong,"Tool arguments too large.") }
            room -= text.utf8.count; return text
        }
        func transform(_ json:AIJSON) throws -> AIJSON {
            switch json {
            case .object(let object): return .object(try object.mapValues(transform))
            case .list(let list): return .list(try list.map(transform))
            case .text(let s): return .text(try decode(s))
            default: return json
            }
        }
        var result = call
        result.arguments = try transform(call.arguments); result.broken = try call.broken.map(decode)
        if !outward { return result }
        guard !hits.isEmpty else { return call }
        // A call that will be turned down anyway is no reason to ask anybody for their real details.
        if let spec, result.broken != nil || (try? AILoop.validate(result.arguments,schema:spec.schema)) == nil { return call }
        let counts = hits.reduce(into:[ShieldKind:Int]()) { $0[$1.kind,default:0] += 1 }
        let question = ShieldQuestion(provider:provider,reason:.outward,counts:counts,items:hits.map(\.original),tool:call.name)
        return await ask.reveal?(question) == true ? result : call
    }
}
