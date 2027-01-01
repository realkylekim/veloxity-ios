import Foundation

// One consumer request unlocks one event. The producer owns its adapter iterator.
final class AIEventPipe:@unchecked Sendable {
    typealias Emit = @Sendable (AIEvent) async throws -> Void
    typealias Body = @Sendable (@escaping Emit) async throws -> Void
    private final class Slot:@unchecked Sendable {
        let lock = NSLock()
        var waiter:CheckedContinuation<AIEvent?,Error>?
        var finished = false
        let demand = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingOldest(1))
        func take() async throws -> AIEvent? {
            try await withCheckedThrowingContinuation { c in
                let accepted = lock.withLock {
                    if finished || waiter != nil { return false }
                    waiter = c; return true
                }
                if accepted { demand.continuation.yield(()) } else { c.resume(returning:nil) }
            }
        }
        func send(_ value:Result<AIEvent?,Error>,final:Bool) {
            let c = lock.withLock {
                if final { finished = true }
                defer { waiter = nil }; return waiter
            }
            if final { demand.continuation.finish() }
            c?.resume(with:value)
        }
        func wait() async throws {
            var iterator = demand.stream.makeAsyncIterator()
            guard await iterator.next() != nil else { throw CancellationError() }
            try Task.checkCancellation()
        }
    }
    private let slot:Slot
    private let task:Task<Void,Never>
    private init(_ body:@escaping Body) {
        let slot = Slot(); self.slot = slot
        task = Task {
            do {
                try await slot.wait()
                try await body { event in
                    try Task.checkCancellation()
                    if case .stop = event { slot.send(.success(event),final:true); return }
                    slot.send(.success(event),final:false)
                    try await slot.wait()
                }
                slot.send(.success(nil),final:true)
            } catch { slot.send(.failure(error),final:true) }
        }
    }
    deinit { task.cancel() }
    static func stream(_ body:@escaping Body) -> AsyncThrowingStream<AIEvent,Error> {
        let pipe = AIEventPipe(body)
        return AsyncThrowingStream(unfolding:{
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await pipe.slot.take()
            } onCancel: { pipe.task.cancel() }
        })
    }
}

struct AIEventState:Sendable {
    var usage = AIUsage(), first:Date?, visible = false, textOnly = true, answer = ""
    var size = 0, delivered = 0
    var hidden:[AIEvent] = [], usageSent = false
    var overlap = "", prior = "", toolText = ""
    private var display:ShieldRestorer?, thinking:ShieldRestorer?, gateway:ToolPrivacyGateway?, textTools = false
    mutating func configure(_ mask:ShieldSession,provider:AIProvider,ask:AIAsk,textTools:Bool) {
        let stream = ShieldRestorer(mask)
        display = stream; thinking = stream
        gateway = ToolPrivacyGateway(session:mask,provider:provider,ask:ask)
        self.textTools = textTools
    }
    static let eventLimit = 8 << 20, totalLimit = 64 << 20
    static func bytes(_ e:AIEvent) -> Int {
        switch e {
        case .text(let s),.thinking(let s),.stop(.other(let s)): s.utf8.count
        case .media(let m): m.data.count + m.mime.utf8.count + (m.name?.utf8.count ?? 0)
        case .source(let url,let title): url.utf8.count + (title?.utf8.count ?? 0)
        case .call(let c): (try? JSONEncoder().encode(c).count) ?? Int.max
        case .kept(let p): (try? JSONEncoder().encode(p).count) ?? Int.max
        default: 1
        }
    }
    mutating func check(_ e:AIEvent,out:Bool) throws {
        let bytes = Self.bytes(e)
        guard bytes <= Self.eventLimit else { throw AIFault(.tooLong,"Event size limit.") }
        if out { delivered += max(1,bytes) } else { size += max(1,bytes) }
        if max(size,delivered) > Self.totalLimit { throw AIFault(.tooLong,"Answer size limit.") }
    }
    mutating func trim(_ text:String,final:Bool = false) -> String {
        guard !prior.isEmpty else { return text }
        overlap += text
        if !final && overlap.utf8.count < prior.utf8.count && prior.contains(overlap) { return "" }
        defer { prior = ""; overlap = "" }
        // Prefix function over UTF-8 finds the longest suffix without quadratic retries.
        let pattern = Array(overlap.utf8.prefix(prior.utf8.count))
        if pattern.isEmpty { return "" }
        var table = [Int](repeating:0,count:pattern.count), j = 0
        for i in 1..<pattern.count {
            while j > 0 && pattern[i] != pattern[j] { j = table[j-1] }
            if pattern[i] == pattern[j] { j += 1 }; table[i] = j
        }
        j = 0
        for b in prior.utf8 {
            while j > 0 && (j == pattern.count || b != pattern[j]) { j = table[j-1] }
            if b == pattern[j] { j += 1 }
        }
        return String(decoding:overlap.utf8.dropFirst(j),as:UTF8.self)
    }
    mutating func accept(_ event:AIEvent,now:Date,emit:AIEventPipe.Emit) async throws {
        try check(event,out:false)
        var outgoing:[AIEvent] = []
        switch event {
        case .usage(let u):
            usage = u
            if visible { try await emit(event); usageSent = true }
            return
        case .kept where !visible:
            guard hidden.count < 4096 else { throw AIFault(.tooLong,"Too many retained parts.") }
            textOnly = false; hidden.append(event); return
        case .text(let s):
            var delta = s
            if textTools {
                toolText += s
                let prefix = toolText.drop(while:\.isWhitespace)
                if prefix.isEmpty || prefix.first == "{" { return }
                textTools = false; delta = toolText; toolText = ""
            }
            let t = trim(try display?.feed(delta) ?? delta)
            if !t.isEmpty { outgoing.append(.text(t)) }
        case .thinking(let s):
            textOnly = false
            let t = try thinking?.feed(s) ?? s
            if !t.isEmpty { outgoing.append(.thinking(t)) }
        case .call(let c): textOnly = false; outgoing.append(.call(try await gateway?.resolve(c) ?? c))
        case .stop:
            // Parse the unmodified model text before display restoration can expose it to a tool.
            if textTools, let json = AIJSON(toolText), let name = json["tool"]?.text {
                let c = AIToolCall(id:UUID().uuidString,name:name,arguments:json["arguments"] ?? .null)
                outgoing.append(.call(try await gateway?.resolve(c) ?? c)); toolText = ""
            }
            let last = try display?.feed(toolText) ?? toolText
            let t = trim(last + (display?.finish() ?? ""),final:true)
            let reasoning = thinking?.finish() ?? ""
            if !t.isEmpty { outgoing.append(.text(t)) }
            if !reasoning.isEmpty { outgoing.append(.thinking(reasoning)) }
        default: textOnly = false; outgoing.append(event)
        }
        if !hidden.isEmpty {
            if case .stop = event { outgoing.insert(contentsOf:hidden,at:0); hidden = [] }
            else if !outgoing.isEmpty { outgoing.insert(contentsOf:hidden,at:0); hidden = [] }
        }
        for item in outgoing {
            try check(item,out:true)
            if case .text(let s) = item { answer += s }
            if case .kept = item {} else { first = first ?? now }
            visible = true
            try await emit(item)
        }
    }
}
