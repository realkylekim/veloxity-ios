import Foundation

actor AIWireEvents {
    private var chat:AIChatOutput, response:AIResponsesOutput
    private let responses:Bool
    private var parser = AISSEParser(), input:AsyncThrowingStream<Data,Error>.Iterator?
    private var bytes = Data(), pending = ArraySlice<AIEvent>(), ended = false, busy = false, jsonBody = false
    init(_ service:String,_ flavor:AIOpenAIFlavor,_ responses:Bool,_ request:AIRequest) {
        self.responses = responses
        chat = AIChatOutput(service:service,flavor:flavor,audioFormat:request.extra["audio"]?["format"]?.text ?? "pcm16")
        response = AIResponsesOutput(service:service)
    }
    func read(_ data:AsyncThrowingStream<Data,Error>,whole:Bool) -> AIRetry.Events {
        input = data.makeAsyncIterator()
        jsonBody = whole
        return AIRetry.Events(unfolding:{ try await self.next() })
    }
    func whole(_ data:Data) throws -> AIRetry.Events {
        try decode(data,whole:true)
        return AIRetry.Events(unfolding:{ try await self.next() })
    }
    private func decode(_ data:Data,whole:Bool,event:String = "") throws {
        try AIWireLimit.check(data.count,max:whole ? AIWireLimit.answer : AIWireLimit.event)
        guard let json = try? AIJSON(data:data), json.object != nil else { throw AIWireLimit.interrupted }
        if event == "error" || json["type"] == "error" || json["error"]?.isNull == false {
            throw AIWireFault.service(json)
        }
        let result = try responses ? response.accept(json,event:event,whole:whole) : chat.accept(json,whole:whole)
        pending.append(contentsOf:result)
        if case .stop = result.last { ended = true; input = nil }
    }
    private var frames = ArraySlice<AISSEParser.Event>()
    private func next() async throws -> AIEvent? {
        guard !busy else { throw AIWireLimit.invalid }
        busy = true
        defer { busy = false }
        while pending.isEmpty {
            try Task.checkCancellation()
            if ended { return nil }
            if let frame = frames.popFirst() {
                if frame.data == "[DONE]" {
                    guard !responses else { throw AIWireLimit.interrupted }
                    pending.append(contentsOf:try chat.finish(marker:true))
                    input = nil; ended = true
                } else if !frame.data.isEmpty { try decode(Data(frame.data.utf8),whole:false,event:frame.event) }
            } else if !bytes.isEmpty && !jsonBody {
                let piece = bytes.prefix(16384)
                bytes = bytes.dropFirst(piece.count)
                frames = ArraySlice(try parser.feed(piece))
            } else if var it = input {
                input = nil
                if let data = try await it.next(isolation:self) {
                    input = it
                    if jsonBody { try AIWireLimit.check(bytes.count+data.count,max:AIWireLimit.answer); bytes.append(data) }
                    else { bytes = data }
                } else if jsonBody {
                    try decode(bytes,whole:true)
                    bytes = Data()
                } else if responses { throw AIWireLimit.interrupted }
                else { pending.append(contentsOf:try chat.finish(marker:false)); ended = true }
            } else { throw AIWireLimit.interrupted }
        }
        let event = pending.popFirst()
        switch event {
        case .text(let text),.thinking(let text): try AIWireLimit.check(text.utf8.count)
        case .kept(.thinking(_,let sealed,_)): try AIWireLimit.check(sealed?.data.count ?? 0)
        case .call(let call): try AIWireLimit.check(call.name.utf8.count + call.id.utf8.count + (call.broken?.utf8.count ?? call.arguments.data.count))
        default: break
        }
        return event
    }
}

struct AIWireCall:Sendable {
    var id = "", name = "", raw = ""
    mutating func append(_ piece:String) throws {
        try AIWireLimit.check(raw.utf8.count+piece.utf8.count)
        raw += piece
    }
    func call() -> AIToolCall {
        let object = AIJSON(raw)?.object
        return AIToolCall(id:id.isEmpty ? UUID().uuidString : id,name:name,arguments:.object(object ?? [:]),broken:object == nil ? raw : nil)
    }
}

enum AIWireOutput {
    static func usage(_ u:AIJSON) -> AIUsage {
        let prompt = u["prompt_tokens_details"] ?? u["input_tokens_details"]
        let output = u["completion_tokens_details"] ?? u["output_tokens_details"]
        var result = AIUsage()
        result.input = u["input_tokens"]?.int ?? u["prompt_tokens"]?.int ?? u["total_tokens"]?.int ?? 0
        result.output = u["output_tokens"]?.int ?? u["completion_tokens"]?.int ?? 0
        let cached = u["cached_tokens"]?.int ?? u["prompt_cache_hit_tokens"]?.int ?? u["cache_read_input_tokens"]?.int
        result.cached = prompt?["cached_tokens"]?.int ?? cached ?? u["cached_prompt_tokens"]?.int ?? 0
        result.cacheWritten = prompt?["cache_write_tokens"]?.int ?? u["cache_creation_input_tokens"]?.int ?? 0
        result.thinking = output?["reasoning_tokens"]?.int ?? u["reasoning_tokens"]?.int ?? 0
        result.billed = u["cost"]?.double ?? u["cost"]?["total_cost"]?.double
        return result
    }
    static func source(_ citation:AIJSON) -> AIEvent? {
        let link = citation["url_citation"] ?? citation
        guard let url = link["url"]?.text ?? link.text, !url.isEmpty else { return nil }
        return .source(url:url,title:link["title"]?.text)
    }
    static func media(_ raw:String,_ kind:AIMedia.Kind,_ mime:String,name:String? = nil) throws -> AIEvent {
        var format = mime, encoded = raw
        if raw.hasPrefix("data:"), let comma = raw.firstIndex(of:",") {
            format = String(raw[..<comma].dropFirst(5).prefix { $0 != ";" })
            encoded = String(raw[raw.index(after:comma)...])
        }
        guard let data = Data(base64Encoded:encoded) else { throw AIWireLimit.invalid }
        try AIWireLimit.check(data.count)
        return .media(AIMedia(kind,format,data,name:name))
    }
    static func stop(_ reason:String?,tools:Bool) -> AIStop {
        switch reason {
        case "content_filter","content_filtered","safety","refusal","moderation": return .filtered
        case "length","max_tokens","max_output_tokens","model_length","context_length_exceeded": return .length
        case "tool_calls","function_call","tool_call": return .tools
        case "stop","end_turn","completed","stop_sequence",nil: return tools ? .tools : .done
        default: return .other(reason ?? "")
        }
    }
}
