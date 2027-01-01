import Foundation

struct AIResponsesOutput:Sendable {
    let service:String
    private var ids = [String:Int](), calls = [Int:AIWireCall](), sent = Set<Int>(), kept = Set<Int>(), images = Set<Int>()
    private var seen = Set<String>(), sources = Set<String>(), refused = false
    private var partial = [Int:String]()
    private var custom = Set<Int>()
    init(service:String) { self.service = service }

    private mutating func append(_ value:String?,_ key:String,_ delta:Bool,_ thought:Bool = false) -> [AIEvent] {
        guard let value, !value.isEmpty, delta || !seen.contains(key) else { return [] }
        seen.insert(key)
        return [thought ? .thinking(value) : .text(value)]
    }
    private mutating func link(_ value:AIJSON) -> [AIEvent] {
        guard let event = AIWireOutput.source(value), case .source(let url,_) = event, sources.insert(url).inserted else { return [] }
        return [event]
    }
    private mutating func part(_ value:AIJSON,_ key:String) -> [AIEvent] {
        var result = [AIEvent]()
        if value["type"] == "refusal" { refused = true }
        result += append(value["text"]?.text ?? value["refusal"]?.text,key,false)
        for annotation in value["annotations"]?.list ?? [] { result += link(annotation) }
        return result
    }
    private mutating func call(_ index:Int) throws -> [AIEvent] {
        guard let c = calls[index], !sent.contains(index) else { return [] }
        guard !c.name.isEmpty else { throw AIWireLimit.interrupted }
        sent.insert(index)
        var value = c.call()
        if custom.contains(index) {
            value.arguments = ["input":.text(c.raw)]
            value.broken = nil
            value.sealed = ["type":"custom_tool_call","service":.text(service)]
        }
        return [.call(value)]
    }
    private mutating func item(_ value:AIJSON,_ i:Int,done:Bool) throws -> [AIEvent] {
        var out = [AIEvent]()
        if let id = value["id"]?.text { ids[id] = i }
        switch value["type"]?.text {
        case "function_call","custom_tool_call":
            if value["type"] == "custom_tool_call" { custom.insert(i) }
            if let id = value["call_id"]?.text { calls[i,default:.init()].id = id }
            if let name = value["name"]?.text { calls[i,default:.init()].name = name }
            if let raw = value["arguments"]?.text ?? value["input"]?.text, !raw.isEmpty {
                try AIWireLimit.check(raw.utf8.count)
                calls[i,default:.init()].raw = raw
            }
            if done { out += try call(i) }
        case "reasoning":
            for (n,s) in (value["summary"]?.list ?? []).enumerated() {
                out += append(s["text"]?.text,"s\(i):\(n)",false,true)
            }
            for (n,s) in (value["content"]?.list ?? []).enumerated() {
                out += append(s["text"]?.text,"r\(i):\(n)",false,true)
            }
            if done, value["encrypted_content"]?.text != nil, kept.insert(i).inserted {
                out.append(.kept(.thinking(text:"",sealed:value,service:service)))
            }
        case "message":
            for (n,p) in (value["content"]?.list ?? []).enumerated() { out += part(p,"t\(i):\(n)") }
        case "image_generation_call":
            if done, let raw = value["result"]?.text ?? partial[i], images.insert(i).inserted {
                out.append(try AIWireOutput.media(raw,.image,"image/"+(value["output_format"]?.text ?? "png")))
                partial[i] = nil
            }
        case "web_search_call":
            for s in value["action"]?["sources"]?.list ?? [] { out += link(s) }
        default: break
        }
        return out
    }
    mutating func accept(_ json:AIJSON,event:String,whole:Bool) throws -> [AIEvent] {
        let type = whole ? "response.completed" : json["type"]?.text ?? event
        let i = json["output_index"]?.int ?? json["item_id"]?.text.flatMap { ids[$0] } ?? 0
        let n = json["content_index"]?.int ?? 0, summary = json["summary_index"]?.int ?? 0
        let delta = type.hasSuffix(".delta"), t = "t\(i):\(n)"
        let r = json["response"] ?? json
        var out = [AIEvent]()
        switch type {
        case "response.failed","error": throw AIWireFault.service(r)
        case "response.cancelled","response.canceled": throw AIWireLimit.interrupted
        case "response.output_text.delta","response.output_text.done","response.refusal.delta","response.refusal.done",
             "response.audio.transcript.delta","response.audio.transcript.done","response.audio_transcript.delta","response.audio_transcript.done":
            if type.contains("refusal") { refused = true }
            out += append(json["delta"]?.text ?? json["text"]?.text ?? json["refusal"]?.text ?? json["transcript"]?.text,t,delta)
        case "response.output_text.annotation.added":
            if let a = json["annotation"] { out += link(a) }
        case "response.content_part.added","response.content_part.done":
            if let p = json["part"] {
                if p["type"] == "reasoning_text" { out += append(p["text"]?.text,"r\(i):\(n)",false,true) }
                else { out += part(p,t) }
            }
        case "response.reasoning_summary_text.delta","response.reasoning_summary_text.done",
             "response.reasoning_summary_part.added","response.reasoning_summary_part.done":
            out += append(json["delta"]?.text ?? json["text"]?.text ?? json["part"]?["text"]?.text,"s\(i):\(summary)",delta,true)
        case "response.reasoning_text.delta","response.reasoning_text.done":
            out += append(json["delta"]?.text ?? json["text"]?.text,"r\(i):\(n)",delta,true)
        case "response.function_call_arguments.delta","response.custom_tool_call_input.delta":
            if type.contains("custom_tool") { custom.insert(i) }
            try calls[i,default:.init()].append(json["delta"]?.text ?? "")
        case "response.function_call_arguments.done","response.custom_tool_call_input.done":
            if type.contains("custom_tool") { custom.insert(i) }
            if let raw = json["arguments"]?.text ?? json["input"]?.text { calls[i,default:.init()].raw = raw }
            if let name = json["name"]?.text { calls[i,default:.init()].name = name }
            if let id = json["call_id"]?.text { calls[i,default:.init()].id = id }
        case "response.output_item.added","response.output_item.done":
            if let v = json["item"] { out += try item(v,i,done:type.hasSuffix(".done")) }
        case "response.image_generation_call.partial_image":
            partial[i] = json["partial_image_b64"]?.text
        case "response.audio.delta","response.output_audio.delta":
            if let data = json["delta"]?.text { out.append(try AIWireOutput.media(data,.audio,"audio/pcm")) }
        case "response.completed","response.incomplete","response.done":
            let status = r["status"]?.text
            if r["error"]?.isNull == false || status == "failed" { throw AIWireFault.service(r) }
            if let status, !["completed","incomplete"].contains(status) { throw AIWireLimit.interrupted }
            guard !whole || r["output"]?.list != nil || r["output_text"]?.text != nil || status == "incomplete" else { throw AIWireLimit.interrupted }
            for (index,v) in (r["output"]?.list ?? []).enumerated() {
                out += try item(v,v["id"]?.text.flatMap { ids[$0] } ?? index,done:true)
            }
            if !seen.contains(where:{ $0.hasPrefix("t") }) { out += append(r["output_text"]?.text,t,false) }
            for index in calls.keys.sorted() { out += try call(index) }
            if let usage = r["usage"], !usage.isNull { out.append(.usage(AIWireOutput.usage(usage))) }
            let incomplete = type == "response.incomplete" || status == "incomplete"
            let reason = r["incomplete_details"]?["reason"]?.text ?? (incomplete ? "incomplete" : nil)
            out.append(.stop(refused ? .filtered : AIWireOutput.stop(reason,tools:!calls.isEmpty)))
        default:
            // Lifecycle, progress and hosted-tool traces have no AIEvent equivalent.
            if let usage = r["usage"], !usage.isNull { out.append(.usage(AIWireOutput.usage(usage))) }
        }
        return out
    }
}
