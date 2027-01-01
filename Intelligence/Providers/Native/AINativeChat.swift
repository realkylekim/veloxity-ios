import Foundation

enum AINativeChat {
    static func body(_ r:AIRequest,_ service:String) -> AIJSON {
        let co = service == "cohere"
        var messages = [AIJSON]()
        if !r.system.isEmpty { messages.append(["role":"system","content":.text(r.system)]) }
        for m in r.messages {
            var item:AIJSON = ["role":.text(m.role.rawValue)]
            var content = [AIJSON](), calls = [AIJSON](), results = [AIJSON]()
            for part in m.parts {
                switch part {
                case .text(let s): content.append(["type":"text","text":.text(s)])
                case .media(let media):
                    if co, media.kind == .document { continue }
                    content.append(["type":"image_url","image_url":["url":.text(AINative.dataURL(media))]])
                case .thinking(let text,let sealed,let owner) where owner == service:
                    let key = co ? "tool_plan" : (sealed?["key"]?.text == "reasoning" ? "reasoning" : "reasoning_content")
                    item[key] = .text(text)
                case .call(let c):
                    calls.append(["id":.text(c.id),"type":"function","function":["name":.text(c.name),"arguments":.text(c.arguments.string)]])
                case .result(let result):
                    let value:AIJSON = co ? [["type":"document","document":["data":.text(result.text)]]] : .text(result.text)
                    results.append(["role":"tool","tool_call_id":.text(result.id),"content":value])
                default: break
                }
            }
            if !calls.isEmpty { item["tool_calls"] = .list(calls) }
            if !content.isEmpty {
                item["content"] = content.count == 1 && content[0]["text"] != nil ? content[0]["text"] : .list(content)
            }
            if !results.isEmpty { messages += results }
            else if item["content"] != nil || !calls.isEmpty { messages.append(item) }
        }
        var b:AIJSON = ["model":.text(r.model),"messages":.list(messages),"stream":.bool(r.streams)]
        b["temperature"] = r.temperature.map(AIJSON.number)
        b[co ? "p" : "top_p"] = r.topP.map(AIJSON.number)
        b["max_tokens"] = r.limit.map(AIJSON.int)
        if !r.stops.isEmpty { b[co ? "stop_sequences" : "stop"] = .list(r.stops.map(AIJSON.text)) }
        if let schema = r.schema {
            b["response_format"] = co ? ["type":"json_object","schema":schema] :
                ["type":"json_schema","json_schema":["name":.text(r.schemaName),"schema":schema]]
        }
        if !r.tools.isEmpty {
            b["tools"] = .list(r.tools.map(AINative.tool))
            switch r.choice {
            case .auto: break
            case .required: b["tool_choice"] = co ? "REQUIRED" : "required"
            case .none: b["tool_choice"] = co ? "NONE" : "none"
            case .only(let name):
                if co {
                    b["tools"] = .list(r.tools.filter { $0.name == name }.map(AINative.tool))
                    b["tool_choice"] = "REQUIRED"
                } else { b["tool_choice"] = ["type":"function","function":["name":.text(name)]] }
            }
        }
        return b
    }
}

struct AINativeToolPieces {
    var id:String?, name:String?, raw = ""
    mutating func add(_ item:AIJSON) throws {
        id = item["id"]?.text ?? id
        let fn = item["function"] ?? item
        if let s = fn["name"]?.text { var joined = name ?? ""; try AINative.append(s,to:&joined); name = joined }
        if let args = fn["arguments"] { try AINative.append(args.text ?? args.string,to:&raw) }
    }
    func event() throws -> AIEvent { .call(try AINative.call(id,name,raw.isEmpty ? [:] : .text(raw))) }
}

final class AINativeChatDecoder {
    let service:String, streams:Bool
    var calls = [Int:AINativeToolPieces](), thought = "", key = "reasoning_content"
    var stop:AIStop?
    init(_ service:String,_ streams:Bool) { self.service = service; self.streams = streams }

    func finish() throws -> [AIEvent] {
        var out = [AIEvent]()
        if !thought.isEmpty { out.append(.kept(.thinking(text:thought,sealed:["key":.text(key)],service:service))) }
        for i in calls.keys.sorted() { if let call = calls[i] { out.append(try call.event()) } }
        out.append(.stop(stop ?? (calls.isEmpty ? .done : .tools)))
        return out
    }

    func read(_ name:String,_ data:Data) throws -> [AIEvent] {
        if name == "error" { throw AIFault(.down,"Chat stream error.") }
        if data == Data("[DONE]".utf8) { return try finish() }
        let packet = try AINative.json(data)
        if packet["error"] != nil || packet["success"]?.bool == false { throw AIFault(.rejected,"Chat request failed.") }
        let j = packet["result"] ?? packet
        let choice = j["choices"]?[0]
        let msg = choice?["delta"] ?? choice?["message"] ?? j
        var out = [AIEvent]()
        if let s = msg["content"]?.text ?? msg["response"]?.text, !s.isEmpty { out.append(.text(s)) }
        if let s = msg["reasoning_content"]?.text ?? msg["reasoning"]?.text {
            if msg["reasoning"]?.text != nil { key = "reasoning" }
            try AINative.append(s,to:&thought)
            out.append(.thinking(s))
        }
        for (i,c) in (msg["tool_calls"]?.list ?? []).enumerated() { try calls[c["index"]?.int ?? i,default:AINativeToolPieces()].add(c) }
        if let u = j["usage"] {
            out.append(.usage(AIUsage(input:u["prompt_tokens"]?.int ?? 0,output:u["completion_tokens"]?.int ?? 0,
                                     cached:u["prompt_tokens_details"]?["cached_tokens"]?.int ?? 0,
                                     thinking:u["completion_tokens_details"]?["reasoning_tokens"]?.int ?? 0)))
        }
        if let reason = choice?["finish_reason"]?.text ?? j["finish_reason"]?.text, stop != .filtered {
            stop = AINative.stop(reason,tools:!calls.isEmpty)
        }
        if msg["refusal"]?.text != nil { stop = .filtered }
        if !streams { out += try finish() }
        return out
    }
}
