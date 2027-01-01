import Foundation

// MARK: The cloud

extension HybridRuntime {
    /// The cloud answers through the same written form. Words with a call in them are never shown.
    @MainActor static func converse(_ session:AgentSession,api:ChatAPI,turns:[LocalTurn],instruction:String,temporary:Bool,attachments:ChatAttachments?,dot:Bool,
                                    started:()->Void,snapshot:@escaping @MainActor @Sendable (String)->Void,event:@MainActor (Object)->Void) async throws {
        let setting = session.setting, sheet = AgentScript.sheet(session.tools), own = ShieldSession.lines(session.own(setting) + "\n" + sheet)
        let rules = [instruction,setting,sheet].filter { !$0.isEmpty }.joined(separator:"\n\n")
        guard let asked = turns.last else { return }
        await session.reads(.service(id:"cloud",name:"Veloxity Cloud"))
        var sent = turns
        for turn in 0..<session.rounds {
            var written = "", said = false, line:ShieldLine?
            try await ShieldLine.$own.withValue(own) { try await api.stream(sent,instruction:rules,temporary:temporary,attachments:attachments,dot:dot,opened:{ line = $0 }) { record in
                if let delta = ((record["choices"] as? [Object])?.first?["delta"] as? Object)?["content"] as? String, !delta.isEmpty {
                    written += delta
                    said = true
                    started()
                    let shown = AgentScript.visible(written)
                    if !shown.isEmpty { snapshot(shown) }
                }
                var rest = record
                rest["choices"] = nil
                if rest["file"] != nil || rest["activity"] != nil || rest["usage"] != nil { started(); event(rest) }
            } }
            guard said else { throw URLError(.networkConnectionLost) }
            let calls = turn == session.rounds - 1 ? [] : AgentScript.calls(in:written)
            guard !calls.isEmpty else { await session.finish(); snapshot(AgentScript.visible(written)); return }
            var replies = [String]()
            for call in calls {
                // The text above is true again. A tool that reaches outside gets the stand-ins, unless the person agrees.
                let given = try await line?.arguments(call.name,call.arguments,outward:AIHub.outward(session.tools)) ?? call.arguments
                replies.append(String((await session.call(call.name,given)).prefix(8000)))
            }
            let response = replies.map { "<tool_response>\n" + $0 + "\n</tool_response>" }.joined(separator:"\n")
            if asked.files.isEmpty {
                sent.append(LocalTurn(role:"assistant",content:written))
                sent.append(LocalTurn(role:"user",content:response))
            } else {
                // Pictures travel only with the last message.
                var again = asked
                again.content = (sent.last?.content ?? asked.content) + "\n\n" + written + "\n" + response
                sent[sent.count - 1] = again
            }
        }
    }
}
