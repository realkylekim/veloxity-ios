import Foundation

final class AICapture<Value:Sendable>:@unchecked Sendable {
    private let lock = NSLock()
    private var stored:Value
    init(_ value:Value) { stored = value }
    var value:Value { lock.withLock { stored } }
    func change(_ body:(inout Value)->Void) { lock.withLock { body(&stored) } }
}

struct AILoop:Sendable {
    typealias Perform = @Sendable (AIToolCall) async -> AIToolResult
    actor Control {
        private var paused = false
        private var personal:[String:AIToolResult] = [:]
        private var waiters:[UUID:CheckedContinuation<Void,Never>] = [:]
        func pause() { paused = true }
        func resume() {
            paused = false
            let pending = waiters; waiters.removeAll()
            for c in pending.values { c.resume() }
        }
        func takeOver(_ answer:AIToolResult) { personal[answer.id] = answer; resume() }
        private func cancel(_ id:UUID) { waiters.removeValue(forKey:id)?.resume() }
        func check(_ id:String) async throws -> AIToolResult? {
            while paused {
                try Task.checkCancellation()
                let token = UUID()
                await withTaskCancellationHandler {
                    await withCheckedContinuation { c in waiters[token] = c }
                } onCancel: { Task { await self.cancel(token) } }
            }
            try Task.checkCancellation()
            return personal.removeValue(forKey:id)
        }
    }
    struct Step:Sendable { var answer:AIAnswer, results:[AIToolResult] }
    struct Result:Sendable { var answer:AIAnswer, steps:[Step], request:AIRequest }
    let engine:AIEngine
    var control = Control()
    var rounds = 8, resultTokens = 2048
    var safeReads:Set<String> = []
    var onCalls:(@Sendable ([AIToolCall],Control) async -> Void)?
    var onStep:(@Sendable (Step)->Void)?
    /// The words of the round being written. A call written as text is not shown.
    var onText:(@Sendable (String) async -> Void)?
    /// What a tool's result is about, so that the service's permissions for it count.
    var about:@Sendable (String) -> Set<AIDatum> = { _ in [] }
    /// The tools sent from the start. Any others wait until the model wants them.
    var everyday:Set<String>?
    /// Another model for work of this kind, asked once, before anything was read.
    var redirect:(@Sendable ([AIToolCall]) -> (AITask,[AIPlace])?)?

    static func textForm(_ input:AIRequest) -> AIRequest {
        var r = input
        let specs = r.tools.map { AIJSON.object(["name":.text($0.name),"description":.text($0.about),"parameters":$0.schema]) }
        r.system += "\nTools: " + AIJSON.list(specs).string
        r.system += "\nFor a tool reply only with JSON {\"tool\":\"name\",\"arguments\":{}}. Otherwise answer normally."
        r.tools = []; r.choice = .none
        r.messages = r.messages.map { message in
            AIMessage(message.role == .tool ? .user : message.role,message.parts.map { part in
                switch part {
                case .call(let c): .text(AIJSON.object(["tool":.text(c.name),"arguments":c.arguments]).string)
                case .result(let v): .text(AIJSON.object(["result":.text(v.text),"name":.text(v.name),"failed":.bool(v.failed)]).string)
                default: part
                }
            })
        }
        return r
    }
    static func validate(_ value:AIJSON,schema:AIJSON,depth:Int = 0) throws -> AIJSON {
        let invalid = AIFault(.rejected,"Invalid tool arguments.")
        guard depth < 48, schema != .bool(false) else { throw invalid }
        var v = value
        if let variants = schema["anyOf"]?.list ?? schema["oneOf"]?.list {
            let valid = variants.compactMap { try? validate(v,schema:$0,depth:depth+1) }
            guard let first = valid.first, schema["oneOf"] == nil || valid.count == 1 else { throw invalid }
            v = first
        }
        if let types = schema["type"]?.list {
            guard let x = types.compactMap({ try? validate(v,schema:["type":$0],depth:depth+1) }).first else { throw invalid }
            v = x
        }
        switch schema["type"]?.text {
        case "integer": guard let i = v.int else { throw invalid }; v = .int(i)
        case "number": guard let d = v.double, d.isFinite else { throw invalid }; if v.text != nil { v = .number(d) }
        case "boolean":
            if let s = v.text, let b = Bool(s.lowercased()) { v = .bool(b) }
            guard v.bool != nil else { throw invalid }
        case "string": guard v.text != nil else { throw invalid }
        case "object": guard v.object != nil else { throw invalid }
        case "array": guard v.list != nil else { throw invalid }
        case "null": guard v.isNull else { throw invalid }
        case nil: break
        default: throw invalid
        }
        if var object = v.object {
            for name in schema["required"]?.list?.compactMap(\.text) ?? [] where object[name] == nil { throw invalid }
            for (k,x) in object {
                if let rule = schema["properties"]?[k] ?? schema["additionalProperties"] {
                    object[k] = try validate(x,schema:rule,depth:depth+1)
                }
            }
            v = .object(object)
        }
        if let list = v.list {
            if list.count < (schema["minItems"]?.int ?? 0) || list.count > (schema["maxItems"]?.int ?? .max) { throw invalid }
            if let rule = schema["items"] { v = .list(try list.map { try validate($0,schema:rule,depth:depth+1) }) }
        }
        if let n = v.double, v.text == nil {
            if n < (schema["minimum"]?.double ?? -.infinity) || n > (schema["maximum"]?.double ?? .infinity) { throw invalid }
        }
        if let s = v.text, s.count < (schema["minLength"]?.int ?? 0) || s.count > (schema["maxLength"]?.int ?? .max) { throw invalid }
        if let allowed = schema["enum"]?.list, !allowed.contains(v) { throw invalid }
        if let constant = schema["const"], constant != v { throw invalid }
        return v
    }
    private func execute(_ call:AIToolCall,perform:Perform) async throws -> AIToolResult {
        let manual = try await control.check(call.id)
        var r:AIToolResult
        if let manual { r = manual } else { r = await perform(call) }
        try Task.checkCancellation()
        r.id = call.id; r.name = call.name
        let limit = max(1,resultTokens)
        if AIContext.tokens(r.text) > limit {
            var n = min(r.text.count,limit * 4)
            while n > 0 && AIContext.tokens(String(r.text.prefix(n)) + "…") > limit { n = n * 3/4 }
            r.text = String(r.text.prefix(n)) + "…"
        }
        var remaining = limit - AIContext.tokens(r.text)
        r.media = r.media.filter { m in
            let cost = max(64,m.data.count / 256)
            if cost > remaining { return false }
            remaining -= cost; return true
        }
        return r
    }
    private func batch(_ calls:[AIToolCall],perform:@escaping Perform) async throws -> [AIToolResult] {
        try await withThrowingTaskGroup(of:(Int,AIToolResult).self) { group in
            for (i,c) in calls.enumerated() {
                group.addTask { (i,try await execute(c,perform:perform)) }
            }
            var values:[(Int,AIToolResult)] = []
            for try await item in group { values.append(item) }
            return values.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
    func run(_ input:AIAsk,tools:[AIToolSpec],perform:@escaping Perform) async throws -> Result {
        var ask = input, steps:[Step] = [], seen:[String:Int] = [:], text = false, last = false, looked = false
        var shelf = AIToolShelf(tools,everyday:everyday ?? Set(tools.map(\.name)))
        ask.textTools = true; ask.labelled.request.tools = shelf.specs
        ask.conversation = ask.conversation ?? UUID()
        let place = AICapture<AIPlace?>(nil)
        ask.didChoose = { chosen in place.change { $0 = chosen }; input.didChoose?(chosen) }
        while true {
            // When the rounds are used up the model still gets to say what it found.
            if steps.count >= rounds { last = true }
            try Task.checkCancellation()
            var answer = AIAnswer(), round = ask
            if text { round.labelled.additional = ask.labelled.kinds; round.forceTextTools = true }
            if last { round.labelled.request.choice = .none }
            do {
                for try await e in engine.stream(round) {
                    answer.add(e)
                    if case .text = e, let onText, !(text && answer.text.drop(while:\.isWhitespace).hasPrefix("{")) { await onText(answer.text) }
                }
            } catch let f as AIFault where f.status == 400 && !text && answer.calls.isEmpty && answer.text.isEmpty && answer.thinking.isEmpty && answer.media.isEmpty && answer.sources.isEmpty && !tools.isEmpty {
                text = true; continue
            }
            guard answer.stop != nil else { throw AIFault(.interrupted,"Incomplete tool answer.") }
            if let chosen = place.value {
                let target = ask.target(chosen,engine.registry.snapshot.value)
                ask.previous = chosen.id.provider
                if target?.1.can(.tools).answer == .no { text = true }
            }
            if last { answer.calls = [] }
            if answer.calls.isEmpty {
                let step = Step(answer:answer,results:[])
                steps.append(step); onStep?(step)
                return Result(answer:answer,steps:steps,request:ask.labelled.request)
            }
            if !looked, answer.calls.contains(where:{ $0.name != AIToolShelf.name }) {
                looked = true
                // The one who will do the work decides anew, from the question alone.
                if let (task,places) = redirect?(answer.calls), let next = places.first, next != place.value {
                    ask.task = task; ask.chain = places; ask.previous = nil; continue
                }
            }
            await onCalls?(answer.calls,control)
            var results:[AIToolResult] = [], reads:[AIToolCall] = []
            for var c in answer.calls {
                if c.name == AIToolShelf.name, everyday != nil {
                    let kind = c.arguments["kind"]?.text ?? "", ready = shelf.open(kind)
                    // Already open, or no such kind.
                    results.append(AIToolResult(id:c.id,name:c.name,text:ready ?? "Nothing more of that kind. Use the tools you have.",failed:ready == nil))
                    continue
                }
                let spec = shelf.take(c.name)
                let valid = spec.flatMap { try? Self.validate(c.arguments,schema:$0.schema) }
                if c.broken != nil || valid?.object == nil {
                    if !reads.isEmpty { results += try await batch(reads,perform:perform); reads = [] }
                    results.append(AIToolResult(id:c.id,name:c.name,text:spec == nil ? "Unknown tool." : "Invalid arguments. Check the schema.",failed:true))
                    continue
                }
                c.arguments = valid!
                if safeReads.contains(c.name) { reads.append(c); continue }
                if !reads.isEmpty { results += try await batch(reads,perform:perform); reads = [] }
                results.append(try await execute(c,perform:perform))
            }
            if !reads.isEmpty { results += try await batch(reads,perform:perform) }
            // Looking twice is fine. The same call with the same outcome again and again leads nowhere.
            for (i,r) in results.enumerated() {
                guard let c = answer.calls.first(where:{ $0.id == r.id }) else { continue }
                let key = c.name + "\n" + c.arguments.string + "\n" + r.text
                seen[key,default:0] += 1
                if seen[key]! == 3 { results[i].text += "\nThis call gave the same result three times. Try something else, or answer." }
                if seen[key]! > 3 { last = true }
            }
            let step = Step(answer:answer,results:results)
            steps.append(step); onStep?(step)
            let count = ask.labelled.request.messages.count
            while ask.labelled.labels.count < count { ask.labelled.labels.append([]) }
            ask.labelled.labels += [[],results.map { Array(about($0.name)) }]
            ask.labelled.request.messages += [answer.message,AIMessage(.tool,results.map(AIPart.result))]
            ask.labelled.request.tools = shelf.specs
            // What was read was shown to this one service. It stays there.
            if let chosen = place.value { ask.chain = [chosen] }
        }
    }
}
