import Foundation

actor AIContext {
    typealias Summary = @Sendable ([AIMessage]) async throws -> String
    struct Report:Sendable {
        var dropped:[Int] = [], media:[AIMedia.Kind] = []
        var thinking = 0, orphans = 0, summarized = false, input = 0, output = 0
    }
    struct Fit:Sendable { var request:AIRequest, report:Report }
    private let file:AIFile
    private var scales:[AIModelID:Double]
    init(folder:URL = AIFile.root) throws {
        let file = try AIFile(folder,"estimates.json")
        self.file = file; scales = try file.load([AIModelID:Double]())
    }
    static func tokens(_ text:String) -> Int {
        var total = 0.0, code = false
        for line in text.split(separator:"\n",omittingEmptySubsequences:false) {
            if line.hasPrefix("\u{60}\u{60}\u{60}") { code.toggle() }
            let dense = code || line.contains(where:{ "{};=<>".contains($0) })
            for c in line.unicodeScalars {
                switch c.value {
                case 0x2E80...0x9FFF,0xAC00...0xD7AF,0xF900...0xFAFF,0x20000...0x323AF: total += 1.35
                case 0...127: total += dense ? 0.43 : 0.26
                default: total += 0.85
                }
            }
            total += 0.25
        }
        return text.isEmpty ? 0 : Int(ceil(total))
    }
    static func weight(_ m:AIMessage) -> Int {
        var n = 4
        for part in m.parts {
            switch part {
            case .text(let s): n += tokens(s)
            case .thinking(let s,let sealed,_): n += tokens(s) + tokens(sealed?.string ?? "")
            case .media(let media): n += max(64,media.data.count / 256)
            case .call(let c): n += tokens(c.arguments.string) + tokens(c.name) + tokens(c.sealed?.string ?? "")
            case .result(let r): n += tokens(r.text) + r.media.reduce(0) { $0 + max(64,$1.data.count / 256) }
            }
        }
        return n
    }
    static func estimate(_ r:AIRequest) -> Int {
        var n = 3 + tokens(r.system) + tokens(r.schema?.string ?? "") + tokens(r.extra.string)
        for tool in r.tools { n += tokens(tool.name + tool.about + tool.schema.string) }
        for m in r.messages { n += weight(m) }
        return n
    }
    static func output(_ r:AIRequest,_ m:AIModel) -> Int {
        let fallback = min(1024,max(1,(m.context ?? 4096)/4))
        return max(1,min(r.limit ?? fallback,m.limit ?? Int.max))
    }
    func estimate(_ r:AIRequest,for id:AIModelID) -> Int {
        Int(ceil(Double(Self.estimate(r)) * (scales[id] ?? 1)))
    }
    func calibrate(_ r:AIRequest,for id:AIModelID,reported:Int) throws {
        guard reported > 0 else { return }
        let ratio = Double(reported) / Double(Self.estimate(r))
        scales[id] = (scales[id] ?? 1) * 0.75 + min(4,max(0.25,ratio)) * 0.25
        try file.save(scales)
    }
    private struct Unit { var indices:[Int], messages:[AIMessage] }
    func fit(_ request:AIRequest,to model:AIModel,service:String,previous:UUID? = nil,
             summarize:Summary? = nil) async throws -> Fit {
        var r = request, report = Report(), units:[Unit] = []
        let same = previous == model.provider
        r.model = model.name; r.messages = []
        if let previous, previous != model.provider { r.extra = [:] }
        report.output = Self.output(r,model); r.limit = report.output
        func supported(_ m:AIMedia) -> Bool { model.can(AICapabilities.media(m.kind)).answer != .no }
        func omit(_ m:AIMedia) -> String {
            report.media.append(m.kind)
            return "[\(m.kind.rawValue) omitted: unsupported input]"
        }
        var i = 0
        while i < request.messages.count {
            let first = i, message = request.messages[i]
            i += 1
            var parts:[AIPart] = [], results:[AIPart] = [], ids:Set<String> = []
            var matching:[String:AIToolResult] = [:]
            if message.role == .assistant, message.parts.contains(where:{ if case .call = $0 { true } else { false } }) {
                while i < request.messages.count, request.messages[i].role == .tool {
                    for part in request.messages[i].parts {
                        if case .result(let result) = part { matching[result.id] = result }
                    }
                    i += 1
                }
            }
            for part in message.parts {
                switch part {
                case .media(let m) where !supported(m): parts.append(.text(omit(m)))
                case .thinking(_,_,let owner):
                    if owner == service && (same || previous == nil && service != "other") { parts.append(part) }
                    else { report.thinking += 1 }
                case .call(var call):
                    guard let result = matching[call.id], result.name == call.name, ids.insert(call.id).inserted else {
                        report.orphans += 1; continue
                    }
                    if !same { call.sealed = nil }
                    var cleaned = result
                    cleaned.media = result.media.filter(supported)
                    for m in result.media where !supported(m) { cleaned.text += "\n" + omit(m) }
                    parts.append(.call(call)); results.append(.result(cleaned))
                case .result: report.orphans += 1
                default: parts.append(part)
                }
            }
            report.orphans += matching.count - ids.count
            guard !parts.isEmpty, message.role != .tool else { report.dropped += Array(first..<i); continue }
            var messages = [AIMessage(message.role,parts)]
            if !results.isEmpty { messages.append(AIMessage(.tool,results)) }
            units.append(Unit(indices:Array(first..<i),messages:messages))
        }
        let scale = scales[model.id] ?? 1, capacity = model.context ?? Int.max
        guard capacity > report.output else { throw AIFault(.tooLong,"No input space.") }
        let available = capacity - report.output
        func count(_ value:Int) -> Int { Int(ceil(Double(value) * scale)) }
        var total = Self.estimate(r), start = units.count
        for index in units.indices.reversed() {
            let next = total + units[index].messages.reduce(0) { $0 + Self.weight($1) }
            let prefix = units[index].messages.first?.role == .assistant ? 5 : 0
            if count(next + prefix) > available { break }
            total = next; start = index
        }
        guard count(total) <= available, units.isEmpty || start < units.count else {
            throw AIFault(.tooLong,"System and newest turn exceed context.")
        }
        let discarded = units.prefix(start)
        report.dropped += discarded.flatMap(\.indices); report.dropped.sort()
        for m in units.dropFirst(start).flatMap(\.messages) {
            if r.messages.isEmpty && m.role == .assistant { r.messages.append(AIMessage(.user,"…")) }
            if r.messages.last?.role == m.role && m.role != .tool {
                let last = r.messages.count - 1
                r.messages[last].parts += [.text("\n")] + m.parts
            } else { r.messages.append(m) }
        }
        if let summarize, !discarded.isEmpty {
            let summary = try await summarize(discarded.flatMap(\.messages))
            var candidate = r; candidate.system += "\n" + summary
            if !summary.isEmpty && count(Self.estimate(candidate)) <= available { r = candidate; report.summarized = true }
        }
        report.input = count(Self.estimate(r))
        guard report.input <= available else { throw AIFault(.tooLong,"Context too small.") }
        return Fit(request:r,report:report)
    }
}
