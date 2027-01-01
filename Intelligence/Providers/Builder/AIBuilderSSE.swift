import Foundation

struct AIBuilderSSE {
    private var line = Data(), payload = Data(), cr = false, first = true, bytes = 0, total = 0
    private let flow:AICustom.Flow
    init(_ flow:AICustom.Flow) { self.flow = flow }
    mutating func feed(_ chunk:inout Data) throws -> Data? {
        while let b = chunk.popFirst() {
            total += 1; bytes += 1
            guard total <= 64 << 20,bytes <= 8 << 20 else { throw AIBuilderHTTP.large }
            if bytes % 16384 == 0 { try Task.checkCancellation() }
            if cr { cr = false; if b == 10 { continue } }
            if b == 10 || b == 13 {
                cr = b == 13
                if let result = try finishLine() { return result }
            } else { line.append(b) }
        }
        return nil
    }
    private mutating func finishLine() throws -> Data? {
        defer { line = Data() }
        if first {
            if line.starts(with:[239,187,191]) { line.removeFirst(3) }
            first = false
        }
        if flow == .lines {
            bytes = 0
            return line.allSatisfy({ $0 == 32 || $0 == 9 }) ? nil : line
        }
        if line.isEmpty {
            bytes = 0
            guard !payload.isEmpty else { return nil }
            payload.removeLast()
            defer { payload = Data() }
            return payload.isEmpty ? nil : payload
        }
        if line.starts(with:"data:".utf8) || line == Data("data".utf8) {
            var value = line.dropFirst(5)
            if value.first == 32 { value.removeFirst() }
            payload.append(value); payload.append(10)
        }
        return nil
    }
    mutating func finish() throws -> Data? {
        if flow == .lines && !line.isEmpty { return try finishLine() }
        if !payload.isEmpty || !line.isEmpty { throw AIFault(.interrupted,"Incomplete event.") }
        return nil
    }
}

struct AIReadingTrial:Sendable {
    struct Match:Sendable {
        let field:String, path:String, values:[AIJSON]
    }
    let mapping:AICustom.Reading
    private let paths:[String:AIJSONPath]
    init(_ r:AICustom.Reading) throws {
        mapping = r
        let source = ["text":r.text,"whole":r.whole,"thinking":r.thinking,"callID":r.callID,"callName":r.callName,
                      "callArguments":r.callArguments,"input":r.input,"output":r.output,"cached":r.cached,"stop":r.stop,"fault":r.fault]
        paths = try source.filter { !$0.value.isEmpty }.mapValues(AIJSONPath.init)
    }
    func run(_ sample:String,flow:AICustom.Flow = .whole) throws -> [[Match]] {
        guard sample.utf8.count <= 8 << 20 else { throw AIBuilderHTTP.large }
        var parser = AIBuilderSSE(flow), data = Data(sample.utf8), output:[[Match]] = []
        func inspect(_ bytes:Data) throws {
            if bytes == Data(mapping.end.utf8) { return }
            let v = try AIBuilderHTTP.json(bytes)
            guard output.count < 4096 else { throw AIBuilderHTTP.large }
            output.append(try paths.keys.sorted().map { key in
                let path = paths[key]!
                return Match(field:key,path:path.path,values:try path.read(v))
            })
        }
        if flow == .whole || flow == .socket { try inspect(data) }
        else {
            while let event = try parser.feed(&data) { try inspect(event) }
            if let last = try parser.finish() { try inspect(last) }
        }
        return output
    }
    func get(_ key:String,_ v:AIJSON) throws -> [AIJSON] { try paths[key]?.read(v) ?? [] }
    func usage(_ v:AIJSON,_ previous:AIUsage = AIUsage()) throws -> AIUsage {
        var result = previous
        result.input = try get("input",v).first?.int ?? previous.input
        result.output = try get("output",v).first?.int ?? previous.output
        result.cached = try get("cached",v).first?.int ?? previous.cached
        return result
    }
}

// A single iterator owns the connection. No producer runs between calls to next().
final class AIBuilderReader:@unchecked Sendable {
    private let request:AIRequest, line:AILine
    private var trial:AIReadingTrial?, parser = AIBuilderSSE(.sse)
    private var input:AsyncThrowingStream<Data,any Error>.Iterator?
    private var socket:(any AISocket)?
    private var chunk = Data(), received = 0, output = 0, pending = ArraySlice<AIEvent>()
    private var whole = false, ended = false, reason:AIStop?, usage = AIUsage(), emittedText = false
    private struct Call { var id = "", name = "", args = "" }
    private var calls:[Call] = [], slots:[Int:Int] = [:], ids:[String:Int] = [:]
    private let lock = NSLock()
    private var busy = false
    init(_ request:AIRequest,_ line:AILine) { self.request = request; self.line = line }
    deinit { if let socket { Task { await socket.close() } } }
    private func close() async {
        input = nil; chunk = Data()
        if let socket { self.socket = nil; await socket.close() }
    }
    private func start() async throws {
        let p = line.provider, c = try AICustomAdapter.mapping(p)
        trial = try AIReadingTrial(c.reading)
        var r = try await AICustomAuth.signed(AICustomAdapter.chat(request,p,c),line)
        whole = c.chat.flow == .whole || (!request.streams && c.chat.flow != .socket)
        if whole {
            let (data,response) = try await line.transport.send(r,p)
            try AIBuilderHTTP.check(r,response)
            guard data.count <= 64 << 20 else { throw AIBuilderHTTP.large }
            chunk = data
        } else if c.chat.flow == .socket {
            let data = r.httpBody ?? Data()
            r.httpBody = nil
            let connection = try await line.transport.socket(r,p)
            socket = connection
            try await withTaskCancellationHandler { try await connection.send(data,text:true) }
                onCancel:{ Task { await connection.close() } }
        } else {
            let (stream,response) = try await line.transport.open(r,p)
            try AIBuilderHTTP.check(r,response)
            input = stream.makeAsyncIterator()
            parser = AIBuilderSSE(c.chat.flow)
        }
    }
    private func piece() async throws -> Data? {
        if whole { defer { chunk = Data() }; return chunk.isEmpty ? nil : chunk }
        if let socket {
            let data = try await withTaskCancellationHandler { try await socket.receive() }
                onCancel:{ Task { await socket.close() } }
            received += data?.count ?? 0
            guard received <= 64 << 20,(data?.count ?? 0) <= 8 << 20 else { throw AIBuilderHTTP.large }
            return data
        }
        while true {
            if let data = try parser.feed(&chunk) { return data }
            try Task.checkCancellation()
            guard let data = try await input?.next() else { return try parser.finish() }
            guard data.count <= 64 << 20 else { throw AIBuilderHTTP.large }
            chunk = data
        }
    }
    private func consume(_ data:Data,_ trial:AIReadingTrial) throws {
        let v = try AIBuilderHTTP.json(data)
        func values(_ key:String) throws -> [AIJSON] { try trial.get(key,v) }
        if let error = try values("fault").first,!error.isNull,error.bool != false,error.text != "" {
            throw AIFault(.rejected,"Service reported an error.")
        }
        for t in try values("thinking").compactMap(\.text) { output += t.utf8.count; pending.append(.thinking(t)) }
        var texts = try values(whole ? "whole" : "text").compactMap(\.text)
        if texts.isEmpty && !emittedText { texts = try values(whole ? "text" : "whole").compactMap(\.text) }
        for t in texts where !t.isEmpty { output += t.utf8.count; pending.append(.text(t)); emittedText = true }
        let names = try values("callName"), arguments = try values("callArguments"), keys = try values("callID")
        for i in 0..<max(names.count,arguments.count,keys.count) {
            let id = keys.indices.contains(i) ? keys[i].text ?? "" : ""
            let n = (id.isEmpty ? slots[i] : ids[id]) ?? calls.count
            if n == calls.count {
                guard n < 4096 else { throw AIBuilderHTTP.large }
                calls.append(Call(id:id)); if !id.isEmpty { ids[id] = n }
            }
            slots[i] = n
            if names.indices.contains(i),let name = names[i].text,calls[n].name != name {
                output += name.utf8.count; calls[n].name += name
            }
            if arguments.indices.contains(i),!arguments[i].isNull {
                let fragment = arguments[i].text ?? arguments[i].string
                output += fragment.utf8.count; calls[n].args += fragment
            }
            guard calls[n].args.utf8.count <= 8 << 20 else { throw AIBuilderHTTP.large }
        }
        guard output <= 64 << 20 else { throw AIBuilderHTTP.large }
        let next = try trial.usage(v,usage)
        if next != usage { usage = next; pending.append(.usage(usage)) }
        if let stop = try values("stop").first,!stop.isNull,stop.bool != false {
            let raw = stop.text ?? stop.string
            switch trial.mapping.stops[raw] ?? raw {
            case "done","true","stop": reason = .done
            case "tools","tool_calls": reason = .tools
            case "length": reason = .length
            case "filtered": reason = .filtered
            default: reason = .other(raw)
            }
        }
    }
    private func finish() async throws {
        ended = true
        await close()
        for (i,c) in calls.enumerated() {
            let raw = c.args.isEmpty ? "{}" : c.args
            let obj = AIJSON(raw)?.object
            pending.append(.call(.init(id:c.id.isEmpty ? "call_\(i)" : c.id,name:c.name,arguments:.object(obj ?? [:]),broken:obj == nil ? raw : nil)))
        }
        pending.append(.stop(reason ?? (calls.isEmpty ? .done : .tools)))
    }
    func next() async throws -> AIEvent? {
        guard lock.withLock({ if busy { return false }; busy = true; return true }) else { throw AIBuilderHTTP.invalid }
        defer { lock.withLock { busy = false } }
        do {
            try Task.checkCancellation()
            if trial == nil && !ended { try await start() }
            while pending.isEmpty && !ended,let trial {
                try Task.checkCancellation()
                guard let data = try await piece() else {
                    guard reason != nil || trial.mapping.end.isEmpty else { throw AIFault(.interrupted,"Missing end marker.") }
                    try await finish(); break
                }
                if !trial.mapping.end.isEmpty && data == Data(trial.mapping.end.utf8) { try await finish(); break }
                try consume(data,trial)
                if whole || (reason != nil && trial.mapping.end.isEmpty) || (socket != nil && (reason != nil || !request.streams)) { try await finish() }
            }
            try Task.checkCancellation()
            return pending.popFirst()
        } catch {
            ended = true; pending.removeAll(); await close()
            throw AIBuilderHTTP.safe(error)
        }
    }
}
