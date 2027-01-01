import Foundation

actor AIRealtime {
    enum Event:Sendable {
        case ready, updated, speechStarted, speechStopped, interrupted
        case text(String), transcript(String), inputTranscript(String), audio(Data)
        case call(AIToolCall), usage(AIUsage), stop(AIStop), fault(AIFault)
    }
    private let socket:any AISocket
    private var calls = [String:AIWireCall](), sent = Set<String>(), pending = ArraySlice<Event>()
    private var transcribing = Set<String>()
    private var reading = false, closed = false, size = 0, audioItem:String?, responseID:String?
    init(socket:any AISocket) { self.socket = socket }
    static func connect(model:String,_ line:AILine) async throws -> AIRealtime {
        let f = AIOpenAIFlavor(line.provider)
        let request = try f.request("realtime",line,model:model,params:["model":model])
        let socket = try await AIRetry.run(line.provider.network) { try await line.transport.socket(request,line.provider) }
        return AIRealtime(socket:socket)
    }
    nonisolated var events:AsyncStream<Event> {
        AsyncStream(unfolding:{ await self.next() },onCancel:{ Task { await self.close() } })
    }
    func send(_ event:AIJSON) async throws {
        guard !closed else { throw AIWireLimit.interrupted }
        let bytes = event.data
        try AIWireLimit.check(bytes.count)
        do { try await socket.send(bytes,text:true) }
        catch { await close(); throw AIWireFault.clean(error) }
    }
    func update(_ options:AIJSON) async throws {
        var session = options
        session["type"] = "realtime"
        try await send(["type":"session.update","session":session])
    }
    func update(instructions:String,voice:String,tools:[AIToolSpec] = [],vad:Bool = true) async throws {
        let format:AIJSON = ["type":"audio/pcm","rate":24000]
        let functions:[AIJSON] = tools.map { ["type":"function","name":.text($0.name),"description":.text($0.about),"parameters":$0.schema] }
        try await update(["instructions":.text(instructions),"output_modalities":["audio"],"tools":.list(functions),
                          "audio":["input":["format":format,"turn_detection":vad ? ["type":"server_vad"]:.null],
                                   "output":["format":format,"voice":.text(voice)]]])
    }
    func append(_ audio:Data) async throws { try await send(["type":"input_audio_buffer.append","audio":.text(audio.base64EncodedString())]) }
    func commit() async throws { try await send(["type":"input_audio_buffer.commit"]) }
    func clear() async throws { try await send(["type":"input_audio_buffer.clear"]) }
    func respond() async throws { try await send(["type":"response.create"]) }
    func text(_ value:String) async throws {
        try await send(["type":"conversation.item.create","item":["type":"message","role":"user","content":[["type":"input_text","text":.text(value)]]]])
    }
    func result(_ value:AIToolResult) async throws {
        try await send(["type":"conversation.item.create","item":["type":"function_call_output","call_id":.text(value.id),"output":.text(value.text)]])
    }
    func interrupt(playedMilliseconds:Int? = nil) async throws {
        let item = audioItem
        var cancel:AIJSON = ["type":"response.cancel"]
        cancel["response_id"] = responseID.map(AIJSON.text)
        try await send(cancel)
        if let item, let playedMilliseconds {
            try await send(["type":"conversation.item.truncate","item_id":.text(item),"content_index":0,"audio_end_ms":.int(max(0,playedMilliseconds))])
        }
    }
    func close() async {
        if !closed { closed = true; await socket.close() }
    }
    private func next() async -> Event? {
        guard !reading else { return nil }
        reading = true
        defer { reading = false }
        do {
            while !closed && !Task.isCancelled {
                if let e = pending.popFirst() { return e }
                guard let data = try await socket.receive() else { await close(); return nil }
                try AIWireLimit.check(data.count)
                try AIWireLimit.check(size+data.count,max:AIWireLimit.answer)
                size += data.count
                guard let json = try? AIJSON(data:data), let type = json["type"]?.text else { throw AIWireLimit.interrupted }
                try accept(type,json)
            }
        } catch {
            let active = !closed && !Task.isCancelled
            await close()
            if active { return .fault(AIWireFault.clean(error)) }
        }
        await close()
        return nil
    }
    private func function(_ item:AIJSON,done:Bool) throws {
        guard let key = item["call_id"]?.text ?? item["item_id"]?.text ?? item["id"]?.text, !sent.contains(key) else { return }
        calls[key,default:.init()].id = key
        if let name = item["name"]?.text { calls[key]?.name = name }
        if let raw = item["arguments"]?.text, !raw.isEmpty { calls[key]?.raw = raw }
        if let delta = item["delta"]?.text { try calls[key]?.append(delta) }
        if done, let call = calls[key], !call.name.isEmpty {
            sent.insert(key)
            calls[key] = nil
            pending.append(.call(call.call()))
        }
    }
    private func accept(_ type:String,_ json:AIJSON) throws {
        let delta = json["delta"]?.text
        switch type {
        case "session.created": pending.append(.ready)
        case "session.updated": pending.append(.updated)
        case "input_audio_buffer.speech_started": pending.append(.speechStarted)
        case "input_audio_buffer.speech_stopped": pending.append(.speechStopped)
        case "conversation.item.input_audio_transcription.delta":
            if let delta, !delta.isEmpty {
                transcribing.insert(json["item_id"]?.text ?? "")
                pending.append(.inputTranscript(delta))
            }
        case "conversation.item.input_audio_transcription.completed":
            if transcribing.remove(json["item_id"]?.text ?? "") == nil, let text = json["transcript"]?.text {
                pending.append(.inputTranscript(text))
            }
        case "response.created":
            responseID = json["response"]?["id"]?.text
            calls = [:]; sent = []; audioItem = nil; size = 0
        case "response.output_text.delta","response.text.delta": if let delta { pending.append(.text(delta)) }
        case "response.output_audio_transcript.delta","response.audio_transcript.delta": if let delta { pending.append(.transcript(delta)) }
        case "response.output_audio.delta","response.audio.delta":
            guard let delta, let data = Data(base64Encoded:delta) else { throw AIWireLimit.invalid }
            audioItem = json["item_id"]?.text ?? audioItem
            pending.append(.audio(data))
        case "response.output_item.added","response.output_item.done":
            if let item = json["item"], item["type"] == "function_call" { try function(item,done:type.hasSuffix(".done")) }
        case "response.function_call_arguments.delta","response.function_call_arguments.done":
            try function(json,done:type.hasSuffix(".done"))
        case "response.done":
            responseID = nil
            size = 0
            guard let r = json["response"] else { throw AIWireLimit.interrupted }
            for item in r["output"]?.list ?? [] where item["type"] == "function_call" { try function(item,done:true) }
            if let usage = r["usage"], !usage.isNull { pending.append(.usage(AIWireOutput.usage(usage))) }
            let details = r["status_details"]
            switch r["status"]?.text {
            case "cancelled","canceled": pending.append(.interrupted)
            case "failed": pending.append(.fault(AIWireFault.service(details)))
            default: pending.append(.stop(AIWireOutput.stop(details?["reason"]?.text,tools:!sent.isEmpty)))
            }
        case "error","conversation.item.input_audio_transcription.failed":
            transcribing.remove(json["item_id"]?.text ?? "")
            pending.append(.fault(AIWireFault.service(json)))
        default: break
        }
    }
}
