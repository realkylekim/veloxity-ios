import Foundation

struct AICustomAdapter:AIAdapter {
    typealias Sign = @Sendable (URLRequest,AILine) async throws -> URLRequest
    nonisolated(unsafe) static var sign:Sign?
    static func mapping(_ p:AIProvider) throws -> AICustom {
        guard let c = p.custom else { throw AIFault(.setup,"Add a response mapping.") }
        return c
    }

    static func fill(_ template:AIJSON,_ fields:[String:AIJSON]) -> AIJSON? {
        switch template {
        case .list(let a): return .list(a.compactMap { fill($0,fields) })
        case .object(let o): return .object(o.compactMapValues { fill($0,fields) })
        case .text(let s):
            var left = s[...], result = ""
            while let start = left.range(of:"{{"),let end = left[start.upperBound...].range(of:"}}") {
                let name = String(left[start.upperBound..<end.lowerBound])
                guard let value = fields[name] else { return nil }
                if start.lowerBound == s.startIndex && end.upperBound == s.endIndex { return value }
                result += left[..<start.lowerBound] + (value.text ?? value.string)
                left = left[end.upperBound...]
            }
            return .text(result + left)
        default: return template
        }
    }

    static func fields(_ r:AIRequest,_ s:AICustom.Saying,_ streaming:Bool) -> [String:AIJSON] {
        func media(_ m:AIMedia) -> AIJSON {
            ["type":"image_url","image_url":["url":.text("data:\(m.mime);base64,\(m.data.base64EncodedString())")]]
        }
        func message(_ role:String,_ content:AIJSON) -> AIJSON {
            .object([s.role:.text(role)]).merged(.object([s.content:content]))
        }
        var messages:[AIJSON] = [], values:[String:AIJSON] = ["model":.text(r.model),"stream":.bool(streaming)]
        if !r.system.isEmpty {
            values["system"] = .text(r.system)
            if !s.separateSystem { messages.append(message(s.system,.text(r.system))) }
        }
        for m in r.messages {
            var content:[AIJSON] = [], calls:[AIJSON] = [], hasMedia = false, result = false
            for part in m.parts {
                switch part {
                case .text(let t): content.append(["type":"text","text":.text(t)])
                case .media(let m): content.append(media(m)); hasMedia = true
                case .call(let c):
                    calls.append(["id":.text(c.id),"type":"function","function":["name":.text(c.name),"arguments":.text(c.broken ?? c.arguments.string)]])
                case .result(let v):
                    result = true
                    var item = message(s.tool,v.media.isEmpty ? .text(v.text) : .list([["type":"text","text":.text(v.text)]] + v.media.map(media)))
                    item["tool_call_id"] = .text(v.id); item["name"] = .text(v.name)
                    messages.append(item)
                case .thinking: break
                }
            }
            if result && content.isEmpty && calls.isEmpty { continue }
            var item = message(m.role == .assistant ? s.assistant : m.role == .tool ? s.tool : s.user,hasMedia ? .list(content) : .text(m.text))
            if !calls.isEmpty { item["tool_calls"] = .list(calls) }
            messages.append(item)
        }
        values["messages"] = .list(messages)
        values["prompt"] = r.messages.last(where:{ $0.role == .user }).map { .text($0.text) }
        values["input"] = values["prompt"]
        values["limit"] = r.limit.map(AIJSON.int)
        values["temperature"] = r.temperature.map(AIJSON.number)
        values["topP"] = r.topP.map(AIJSON.number); values["top_p"] = values["topP"]
        values["schema"] = r.schema
        if r.schema != nil { values["schemaName"] = .text(r.schemaName) }
        if r.effort != .auto { values["effort"] = .text(r.effort.rawValue) }
        if !r.stops.isEmpty { values["stops"] = .list(r.stops.map(AIJSON.text)); values["stop"] = values["stops"] }
        if !r.tools.isEmpty {
            values["tools"] = .list(r.tools.map { ["type":"function","function":["name":.text($0.name),"description":.text($0.about),"parameters":$0.schema]] })
            switch r.choice {
            case .only(let name): values["choice"] = ["type":"function","function":["name":.text(name)]]
            case .none: values["choice"] = "none"
            case .auto: values["choice"] = "auto"
            case .required: values["choice"] = "required"
            }
        }
        values["searches"] = .bool(r.searches)
        return values
    }

    static func make(_ call:AICustom.Call,_ p:AIProvider,_ fields:[String:AIJSON],extra:AIJSON? = nil) throws -> URLRequest {
        guard let body = fill(call.body,fields) else { throw AIBuilderHTTP.invalid }
        var r = try AIBuilderHTTP.request(p,call.path,call.flow == .socket ? "GET" : call.method,call.headers,socket:call.flow == .socket)
        let value = extra.map { $0 == [:] ? body : body.merged($0) } ?? body
        if ["GET","HEAD"].contains(call.method),call.flow != .socket {
            guard var c = r.url.flatMap({ URLComponents(url:$0,resolvingAgainstBaseURL:false) }),let obj = value.object else { throw AIBuilderHTTP.invalid }
            if !obj.isEmpty {
                c.queryItems = (c.queryItems ?? []) + obj.keys.sorted().map { URLQueryItem(name:$0,value:obj[$0]?.text ?? obj[$0]?.string) }
                r.url = c.url
            }
        } else {
            r.httpBody = value.data
            if r.value(forHTTPHeaderField:"Content-Type") == nil { r.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        }
        return r
    }
    static func chat(_ request:AIRequest,_ p:AIProvider,_ custom:AICustom) throws -> URLRequest {
        try make(custom.chat,p,fields(request,custom.saying,request.streams && custom.chat.flow != .whole),extra:request.extra)
    }
    func preview(_ request:AIRequest,_ line:AILine) throws -> URLRequest {
        try AICustomAuth.apply(Self.chat(request,line.provider,Self.mapping(line.provider)),line.provider,line.secret,preview:true)
    }
    func stream(_ request:AIRequest,_ line:AILine) -> AsyncThrowingStream<AIEvent,any Error> {
        let reader = AIBuilderReader(request,line)
        return AsyncThrowingStream(unfolding:{ try await reader.next() })
    }
    private func fetch(_ call:AICustom.Call,_ line:AILine,_ values:[String:AIJSON],consume:(AIJSON)throws->Void) async throws {
        do {
            var r = try await AICustomAuth.signed(Self.make(call,line.provider,values),line)
            switch call.flow {
            case .socket:
                let data = r.httpBody ?? Data()
                r.httpBody = nil
                let socket = try await line.transport.socket(r,line.provider)
                let response:Data?
                do {
                    response = try await withTaskCancellationHandler {
                        try await socket.send(data,text:true)
                        return try await socket.receive()
                    } onCancel:{ Task { await socket.close() } }
                } catch { await socket.close(); throw error }
                await socket.close()
                guard let response else { throw AIBuilderHTTP.unreadable }
                guard response.count <= 8 << 20 else { throw AIBuilderHTTP.large }
                try consume(AIBuilderHTTP.json(response))
            case .whole:
                let (data,response) = try await line.transport.send(r,line.provider)
                try AIBuilderHTTP.check(r,response)
                try consume(AIBuilderHTTP.json(data))
            case .lines,.sse:
                let (stream,response) = try await line.transport.open(r,line.provider)
                try AIBuilderHTTP.check(r,response)
                let whole = call.flow == .sse && response.mimeType == "application/json"
                var parser = AIBuilderSSE(call.flow), accumulated = Data()
                let end = Data((line.provider.custom?.reading.end ?? "").utf8)
                for try await bytes in stream {
                    try Task.checkCancellation()
                    if whole {
                        guard bytes.count <= (64 << 20)-accumulated.count else { throw AIBuilderHTTP.large }
                        accumulated.append(bytes)
                        continue
                    }
                    var chunk = bytes
                    while let event = try parser.feed(&chunk) {
                        if event == end { return }
                        try consume(AIBuilderHTTP.json(event))
                    }
                }
                if whole { try consume(AIBuilderHTTP.json(accumulated)) }
                else if let last = try parser.finish(),last != end { try consume(AIBuilderHTTP.json(last)) }
            }
            try Task.checkCancellation()
        } catch { throw AIBuilderHTTP.safe(error) }
    }
    func models(_ line:AILine) async throws -> [AIModel] {
        let c = try Self.mapping(line.provider)
        guard let call = c.list else { throw AIFault(.unsupported,"No model list mapping.") }
        let names = try AIJSONPath(c.listNames)
        let title = c.listTitles.isEmpty ? nil : try AIJSONPath(c.listTitles)
        let context = c.listContext.isEmpty ? nil : try AIJSONPath(c.listContext)
        var models:[AIModel] = []
        try await fetch(call,line,[:]) { response in
            let titles = try title?.read(response) ?? [], contexts = try context?.read(response) ?? []
            for (i,v) in try names.read(response).enumerated() {
                guard let name = v.text,!name.isEmpty else { continue }
                guard models.count < 100_000 else { throw AIBuilderHTTP.large }
                var model = AIModel(name:name,title:titles.indices.contains(i) ? titles[i].text : nil,provider:line.provider.id)
                model.context = contexts.indices.contains(i) ? contexts[i].int : nil
                for ability in c.abilities { model.facts[ability] = .init(answer:.yes,source:.person) }
                models.append(model)
            }
        }
        return models
    }
    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let c = try Self.mapping(line.provider)
        guard let call = c.embeddings else { throw AIFault(.unsupported,"No embedding mapping.") }
        let path = try AIJSONPath(c.embeddingsVectors), input = AIJSON.list(texts.map(AIJSON.text))
        let trial = try AIReadingTrial(c.reading)
        var vectors:[[Double]] = [], usage = AIUsage(), elements = 0
        let streaming = call.flow == .sse || call.flow == .lines
        try await fetch(call,line,["model":.text(model),"texts":input,"input":input,"stream":.bool(streaming)]) { v in
            usage = try trial.usage(v,usage)
            var rows = try path.read(v)
            if rows.count == 1,let list = rows.first?.list,list.first?.list != nil { rows = list }
            if rows.first?.double != nil { rows = [.list(rows)] }
            for row in rows {
                guard let a = row.list,!a.isEmpty,a.count == (vectors.first?.count ?? a.count),
                      vectors.count < texts.count else { throw AIBuilderHTTP.unreadable }
                elements += a.count
                guard elements <= 8 << 20 else { throw AIBuilderHTTP.large }
                vectors.append(try a.map { guard let n = $0.double,n.isFinite else { throw AIBuilderHTTP.unreadable }; return n })
            }
        }
        guard vectors.count == texts.count else { throw AIBuilderHTTP.unreadable }
        return (vectors,usage)
    }
}
