import Foundation

struct AIChatOutput:Sendable {
    let service:String, flavor:AIOpenAIFlavor, audioFormat:String
    private var calls = [Int:AIWireCall](), reason:String?, started = false, inThought = false, tail = ""
    private var audio = Data(), audioID:String?, details = [AIJSON](), chunks = [AIJSON](), reasoning = ""
    private var citations = [AIJSON](), sources = Set<String>(), refused = false
    init(service:String,flavor:AIOpenAIFlavor,audioFormat:String) {
        self.service = service; self.flavor = flavor; self.audioFormat = audioFormat
    }
    private mutating func text(_ input:String) -> [AIEvent] {
        guard !input.isEmpty else { return [] }
        if !flavor.tags { return [.text(input)] }
        var rest = (tail + input)[...], events = [AIEvent]()
        tail = ""
        while !rest.isEmpty {
            let tag = inThought ? "</think>" : "<think>"
            if let range = rest.range(of:tag) {
                let value = String(rest[..<range.lowerBound])
                if !value.isEmpty { events.append(inThought ? .thinking(value) : .text(value)) }
                inThought.toggle()
                rest = rest[range.upperBound...]
            } else {
                for n in (1..<tag.count).reversed() where rest.hasSuffix(tag.prefix(n)) {
                    tail = String(rest.suffix(n)); rest = rest.dropLast(n); break
                }
                if !rest.isEmpty { events.append(inThought ? .thinking(String(rest)) : .text(String(rest))) }
                break
            }
        }
        return events
    }
    private mutating func addCall(_ item:AIJSON,position:Int) throws {
        let f = item["function"] ?? item
        let idx = item["index"]?.int ?? position
        if let id = item["id"]?.text, !id.isEmpty { calls[idx,default:.init()].id = id }
        if let name = f["name"]?.text, name != calls[idx]?.name {
            try AIWireLimit.check((calls[idx]?.name.utf8.count ?? 0) + name.utf8.count)
            calls[idx,default:.init()].name += name
        }
        if let data = f["arguments"] { try calls[idx,default:.init()].append(data.text ?? data.string) }
    }
    private mutating func addSource(_ x:AIJSON) -> AIEvent? {
        guard let event = AIWireOutput.source(x), case .source(let url,_) = event, sources.insert(url).inserted else { return nil }
        return event
    }
    mutating func accept(_ json:AIJSON,whole:Bool) throws -> [AIEvent] {
        var out = [AIEvent]()
        let choice = json["choices"]?.list?.first { ($0["index"]?.int ?? 0) == 0 }
        if let choice {
            started = true
            if let why = choice["finish_reason"]?.text { reason = why }
            let delta = choice["delta"] ?? choice["message"] ?? choice
            let thought = delta["reasoning_content"]?.text ?? delta["reasoning"]?.text ?? delta["thinking"]?.text ?? delta["thinking"]?["text"]?.text
            if let thought, !thought.isEmpty {
                out.append(.thinking(thought))
                if delta["reasoning_content"] != nil { reasoning += thought }
            }
            for detail in delta["reasoning_details"]?.list ?? [] {
                if thought == nil, let value = detail["text"]?.text ?? detail["summary"]?.text { out.append(.thinking(value)) }
                if flavor.router { details.append(detail) }
            }
            if let value = delta["content"]?.text ?? delta["text"]?.text { out += text(value) }
            for part in delta["content"]?.list ?? [] {
                switch part["type"]?.text {
                case "thinking","reasoning":
                    let values = part["thinking"]?.list?.compactMap { $0["text"]?.text ?? $0.text }
                    if let thought = values?.joined() ?? part["thinking"]?.text ?? part["text"]?.text { out.append(.thinking(thought)) }
                    if flavor.mistral { chunks.append(part) }
                case "image_url","image":
                    if let value = part["image_url"]?["url"]?.text ?? part["image_url"]?.text, value.hasPrefix("data:") {
                        out.append(try AIWireOutput.media(value,.image,"image/png"))
                    }
                case "refusal": refused = true
                default: if let value = part["text"]?.text ?? part.text { out += text(value) }
                }
            }
            if let refusal = delta["refusal"]?.text, !refusal.isEmpty { refused = true; out.append(.text(refusal)) }
            for image in delta["images"]?.list ?? [] {
                if let url = image["image_url"]?["url"]?.text, url.hasPrefix("data:") { out.append(try AIWireOutput.media(url,.image,"image/png")) }
            }
            if let a = delta["audio"] {
                if let id = a["id"]?.text { audioID = id }
                if let t = a["transcript"]?.text { out.append(.text(t)) }
                if let raw = a["data"]?.text {
                    guard let bytes = Data(base64Encoded:raw) else { throw AIWireLimit.invalid }
                    try AIWireLimit.check(audio.count + bytes.count)
                    audio.append(bytes)
                }
            }
            for (i,item) in (delta["tool_calls"]?.list ?? []).enumerated() { try addCall(item,position:i) }
            if let f = delta["function_call"], !f.isNull { try addCall(f,position:0) }
            for a in delta["annotations"]?.list ?? [] { if let event = addSource(a) { out.append(event) } }
        }
        for source in json["search_results"]?.list ?? [] { if let event = addSource(source) { out.append(event) } }
        if let urls = json["citations"]?.list { citations += urls }
        let nested = json["x_groq"]?["usage"] ?? choice?["usage"] ?? json["usage_metadata"]
        if let u = json["usage"]?.object.map(AIJSON.object) ?? nested {
            out.append(.usage(AIWireOutput.usage(u)))
        } else if let t = json["timings"], t["prompt_n"] != nil {
            let cached = max(0,t["cache_n"]?.int ?? 0), fresh = max(0,t["prompt_n"]?.int ?? 0)
            guard fresh <= Int.max - cached else { throw AIWireLimit.invalid }
            out.append(.usage(AIUsage(input:fresh+cached,output:t["predicted_n"]?.int ?? 0,cached:cached)))
        }
        if whole { out += try finish(marker:true) }
        return out
    }
    mutating func finish(marker:Bool) throws -> [AIEvent] {
        guard started, marker || reason != nil else { throw AIWireLimit.interrupted }
        var out = [AIEvent]()
        if !tail.isEmpty { out.append(inThought ? .thinking(tail) : .text(tail)) }
        for url in citations { if let event = addSource(url) { out.append(event) } }
        if !details.isEmpty { out.append(.kept(.thinking(text:"",sealed:.list(details),service:service))) }
        if !chunks.isEmpty { out.append(.kept(.thinking(text:"",sealed:.list(chunks),service:service))) }
        if !reasoning.isEmpty && !calls.isEmpty {
            out.append(.kept(.thinking(text:"",sealed:["reasoning_content":.text(reasoning)],service:service)))
        }
        if !audio.isEmpty {
            let mime = ["pcm16":"audio/pcm","mp3":"audio/mpeg"][audioFormat] ?? "audio/"+audioFormat
            out.append(.media(AIMedia(.audio,mime,audio,name:audioID)))
        }
        for index in calls.keys.sorted() {
            guard let item = calls[index], !item.name.isEmpty else { throw AIWireLimit.interrupted }
            var call = item.call()
            call.id = flavor.callID(call.id)
            out.append(.call(call))
        }
        out.append(.stop(refused ? .filtered : AIWireOutput.stop(reason,tools:!calls.isEmpty)))
        return out
    }
}
