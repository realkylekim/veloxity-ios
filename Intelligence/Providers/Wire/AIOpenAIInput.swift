import Foundation

extension AIOpenAIFlavor {
    static func dataURL(_ media:AIMedia) -> AIJSON { .text("data:"+media.mime+";base64,"+media.data.base64EncodedString()) }
    private func part(_ media:AIMedia,_ responses:Bool) -> AIJSON {
        let url = Self.dataURL(media), file = AIJSON.text(media.name ?? "attachment")
        if responses {
            switch media.kind {
            case .image: return ["type":"input_image","image_url":url]
            case .document: return ["type":"input_file","filename":file,"file_data":url]
            case .audio: return ["type":"input_audio","audio_url":url]
            case .video: return ["type":"input_video_reference","execution":"server","file_id":file]
            }
        }
        switch media.kind {
        case .image: return ["type":"image_url","image_url":["url":url]]
        case .audio:
            if mistral { return ["type":"input_audio","input_audio":url] }
            let format = ["audio/mpeg","audio/mp3"].contains(media.mime) ? "mp3" : (media.mime.split(separator:"/").last.map(String.init) ?? "wav")
            return ["type":"input_audio","input_audio":["data":.text(media.data.base64EncodedString()),"format":.text(format)]]
        case .video: return ["type":"video_url","video_url":["url":url]]
        case .document:
            if mistral { return ["type":"document_url","document_url":url] }
            return ["type":"file","file":["filename":file,"file_data":url]]
        }
    }
    private func tool(_ t:AIToolSpec,_ responses:Bool) -> AIJSON {
        var function:AIJSON = ["name":.text(t.name),"description":.text(t.about),"parameters":t.schema]
        if responses { function["type"] = "function"; function["strict"] = false; return function }
        return ["type":"function","function":function]
    }
    private func chatMessages(_ request:AIRequest,_ p:AIProvider) -> [AIJSON] {
        var list = [AIJSON]()
        if !request.system.isEmpty { list.append(["role":"system","content":.text(request.system)]) }
        for message in request.messages {
            var json:AIJSON = ["role":.text(message.role.rawValue)]
            var content = [AIJSON](), calls = [AIJSON](), results = [AIJSON]()
            for value in message.parts {
                switch value {
                case .text(let text): content.append(["type":"text","text":.text(text)])
                case .media(let m):
                    if message.role == .assistant, m.kind == .audio, let id = m.name { json["audio"] = ["id":.text(id)] }
                    else { content.append(part(m,false)) }
                case .call(let c):
                    let f:AIJSON = ["name":.text(c.name),"arguments":.text(c.broken ?? c.arguments.string)]
                    calls.append(["type":"function","id":.text(callID(c.id)),"function":f])
                case .result(let r):
                    var result:AIJSON = ["role":"tool","tool_call_id":.text(callID(r.id)),"content":.text(r.text)]
                    if mistral { result["name"] = .text(r.name) }
                    results.append(result)
                    if !r.media.isEmpty { results.append(["role":"user","content":.list(r.media.map { part($0,false) })]) }
                case .thinking(_,let sealed,let owner):
                    guard owner == p.service, let sealed, message.role == .assistant else { continue }
                    if router { json["reasoning_details"] = sealed["reasoning_details"] ?? sealed }
                    else if mistral { content += sealed.list ?? [sealed] }
                    else if let reasoning = sealed["reasoning_content"] { json["reasoning_content"] = reasoning }
                }
            }
            if !calls.isEmpty { json["tool_calls"] = .list(calls) }
            if !content.isEmpty || !calls.isEmpty || json["audio"] != nil {
                json["content"] = content.isEmpty ? .null : content.count == 1 && content[0]["type"] == "text" ? content[0]["text"] : .list(content)
                list.append(json)
            }
            list += results
        }
        return list
    }
    private func input(_ request:AIRequest,_ p:AIProvider) -> [AIJSON] {
        var list = [AIJSON](), custom = Set<String>()
        for message in request.messages {
            var parts = [AIJSON]()
            func flush() {
                guard !parts.isEmpty else { return }
                let plain = parts.count == 1 && parts[0]["type"] == "output_text"
                list.append(["role":.text(message.role.rawValue),"content":plain ? (parts[0]["text"] ?? "") : .list(parts)])
                parts = []
            }
            for value in message.parts {
                switch value {
                case .text(let text): parts.append(["type":message.role == .assistant ? "output_text":"input_text","text":.text(text)])
                case .media(let m): parts.append(part(m,true))
                case .thinking(_,let item,let owner):
                    if owner == p.service, let item, item["type"] == "reasoning", item["encrypted_content"]?.text != nil {
                        flush(); list.append(item)
                    }
                case .call(let c):
                    flush()
                    if c.sealed?["type"] == "custom_tool_call", c.sealed?["service"]?.text == p.service {
                        custom.insert(c.id)
                        list.append(["type":"custom_tool_call","call_id":.text(c.id),"name":.text(c.name),"input":c.arguments["input"] ?? ""])
                    } else {
                        list.append(["type":"function_call","call_id":.text(c.id),"name":.text(c.name),"arguments":.text(c.broken ?? c.arguments.string)])
                    }
                case .result(let r):
                    flush()
                    let output:AIJSON = r.media.isEmpty ? .text(r.text) : .list([["type":"input_text","text":.text(r.text)]] + r.media.map { part($0,true) })
                    list.append(["type":custom.contains(r.id) ? "custom_tool_call_output":"function_call_output","call_id":.text(r.id),"output":output])
                }
            }
            flush()
        }
        return list
    }
    func body(_ request:AIRequest,_ p:AIProvider,responses:Bool) throws -> AIJSON {
        let model = azure ? p.place["deployment"] ?? request.model : request.model
        var json:AIJSON = ["model":.text(model),"stream":.bool(request.streams)]
        json[responses ? "max_output_tokens" : limit] = request.limit.map(AIJSON.int)
        json["temperature"] = request.temperature.map(AIJSON.number)
        json["top_p"] = request.topP.map(AIJSON.number)
        var tools = request.tools.map { tool($0,responses) }
        let search = request.searches && p.models.first(where:{ $0.name == request.model })?.can(.webSearch).answer != .no
        if responses {
            for message in request.messages {
                for case .media(let m) in message.parts where m.kind == .video {
                    guard m.data.isEmpty, m.name?.hasPrefix("file") == true else {
                        throw AIFault(.setup,"Provide an uploaded video file ID for video reads.",field:"messages")
                    }
                    if !tools.contains(where:{ $0["type"] == "video_read" }) {
                        tools.append(["type":"video_read","execution":"server"])
                    }
                }
            }
            json["input"] = .list(input(request,p))
            if !request.system.isEmpty { json["instructions"] = .text(request.system) }
            if search { tools.append(["type":"web_search"]) }
        } else {
            json["messages"] = .list(chatMessages(request,p))
            if request.streams && streamUsage { json["stream_options"] = ["include_usage":true] }
            if !request.stops.isEmpty { json["stop"] = .list(request.stops.map(AIJSON.text)) }
            if search {
                if router { json["plugins"] = [["id":"web"]] }
                else if ["openai","azure","azureopenai"].contains(service) { json["web_search_options"] = [:] }
            }
        }
        if !tools.isEmpty {
            json["tools"] = .list(tools)
            switch request.choice {
            case .auto: break
            case .none: json["tool_choice"] = "none"
            case .required: json["tool_choice"] = mistral && !responses ? "any" : "required"
            case .only(let name):
                json["tool_choice"] = responses ? ["type":"function","name":.text(name)] : ["type":"function","function":["name":.text(name)]]
            }
        }
        if let schema = request.schema {
            var format:AIJSON = ["name":.text(request.schemaName),"strict":true,"schema":schema]
            if responses { format["type"] = "json_schema"; json["text"] = ["format":format] }
            else { json["response_format"] = ["type":"json_schema","json_schema":format] }
        }
        if request.effort != .auto {
            let on = request.effort != .off, effort = AIJSON.text(on ? request.effort.rawValue : "none")
            switch responses ? .nested : reason {
            case .effort: json["reasoning_effort"] = effort
            case .nested: json["reasoning"] = ["effort":effort]
            case .thinking: json["reasoning"] = ["enabled":.bool(on)]
            case .template: json["chat_template_kwargs"] = ["enable_thinking":.bool(on)]
            case .none: break
            }
        }
        guard request.extra.object != nil else { throw AIFault(.setup,"Expected extra parameters to be an object.",field:"extra") }
        json = json.merged(request.extra)
        if responses {
            json["store"] = false
            var include = json["include"]?.list ?? []
            if !include.contains("reasoning.encrypted_content") { include.append("reasoning.encrypted_content") }
            json["include"] = .list(include)
        }
        return json
    }
}
