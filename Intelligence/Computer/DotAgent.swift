import Foundation

/// What a call to the service inside of Dot OS answers.
enum DotValue:Codable,Sendable,Equatable {
    case none, flag(Bool), number(Double), text(String), list([DotValue]), object([String:DotValue])
    init(from decoder:Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .none } else if let value = try? box.decode(Bool.self) { self = .flag(value) } else if let value = try? box.decode(Double.self) { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .text(value) } else if let value = try? box.decode([DotValue].self) { self = .list(value) } else { self = .object(try box.decode([String:DotValue].self)) }
    }
    func encode(to encoder:Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .none: try box.encodeNil()
        case .flag(let value): try box.encode(value)
        case .number(let value): if value == value.rounded(), abs(value) < 9e15 { try box.encode(Int64(value)) } else { try box.encode(value) }
        case .text(let value): try box.encode(value)
        case .list(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        }
    }
    subscript(_ key:String) -> DotValue { if case .object(let all) = self { all[key] ?? .none } else { .none } }
    var string:String { if case .text(let value) = self { value } else { "" } }
    var double:Double { if case .number(let value) = self { value } else { 0 } }
    var int:Int { Int(double.isFinite ? max(-9e15,min(9e15,double)) : 0) }
    var isOn:Bool { self == .flag(true) }
    var items:[DotValue] { if case .list(let value) = self { value } else { [] } }
    var strings:[String] { items.compactMap { if case .text(let value) = $0 { value } else { nil } } }
    var isNone:Bool { self == .none }
    /// The shortest form, for a model.
    var line:String { let coder = JSONEncoder(); coder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]; return (try? coder.encode(self)).map { String(decoding:$0,as:UTF8.self) } ?? "" }
    static func read(_ text:String) -> DotValue? { try? JSONDecoder().decode(DotValue.self,from:Data(text.utf8)) }
}
extension DotValue:ExpressibleByStringLiteral,ExpressibleByBooleanLiteral,ExpressibleByIntegerLiteral,ExpressibleByArrayLiteral,ExpressibleByDictionaryLiteral {
    init(stringLiteral value:String) { self = .text(value) }
    init(booleanLiteral value:Bool) { self = .flag(value) }
    init(integerLiteral value:Int) { self = .number(Double(value)) }
    init(arrayLiteral elements:DotValue...) { self = .list(elements) }
    init(dictionaryLiteral elements:(String,DotValue)...) { self = .object(Dictionary(elements,uniquingKeysWith:{ $1 })) }
}

/// The line to `dot-agent` inside of Dot OS: one request per line, one answer per line, and news in between.
final class DotAgent:@unchecked Sendable {
    typealias News = @Sendable (String,DotValue)->Void
    private let line = NSLock(), output = DispatchQueue(label:"computer.agent")
    private var next = 0, waiting:[Int:CheckedContinuation<DotValue,Error>] = [:], progress:[Int:@Sendable (String)->Void] = [:], over = false, rest = Data()
    private let send:Int32
    private let news:News

    /// Takes over `send` and closes it at the end.
    init(send:Int32,news:@escaping News) { self.send = send; self.news = news }

    func heard(_ data:Data) {
        rest.append(data)
        while let end = rest.firstIndex(of:10) {
            let one = rest[rest.startIndex..<end]
            rest = Data(rest[rest.index(after:end)...])
            guard let value = try? JSONDecoder().decode(DotValue.self,from:Data(one)) else { continue }
            if case .number(let id) = value["id"] {
                let next = line.withLock { progress[Int(id)] = nil; return waiting.removeValue(forKey:Int(id)) }
                if case .object = value["error"] { next?.resume(throwing:AgentProblem(value["error"]["message"].string)) } else { next?.resume(returning:value["result"]) }
            } else if value["method"] == "progress" {
                line.withLock { progress[value["params"]["id"].int] }?(value["params"]["text"].string)
            } else { news(value["method"].string,value["params"]) }
        }
    }
    func ended() {
        let left = line.withLock { () -> [CheckedContinuation<DotValue,Error>] in defer { waiting = [:]; progress = [:] }; guard !over else { return [] }; over = true; output.async { [send] in Darwin.close(send) }; return Array(waiting.values) }
        for next in left { next.resume(throwing:ComputerFault.lost) }
    }
    var isOver:Bool { line.withLock { over } }

    @discardableResult func call(_ method:String,_ params:DotValue = [:],seconds:Double = 30,told:(@Sendable (String)->Void)? = nil) async throws -> DotValue {
        let id = line.withLock { next += 1; return next }
        let data = try JSONEncoder().encode(DotValue.object(["jsonrpc":"2.0","id":.number(Double(id)),"method":.text(method),"params":params])) + [10]
        let timer = Task { try await Task.sleep(for:.seconds(seconds)); self.drop(id,ComputerFault.timeout) }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply:CheckedContinuation<DotValue,Error>) in
                let open = line.withLock { () -> Bool in guard !over else { return false }; waiting[id] = reply; progress[id] = told; return true }
                guard open else { reply.resume(throwing:ComputerFault.lost); return }
                if Task.isCancelled { drop(id,CancellationError()); return }
                output.async { [self] in
                    guard !isOver else { return }
                    let whole = data.withUnsafeBytes { bytes in var at = 0; while at < bytes.count { let n = Darwin.write(send,bytes.baseAddress! + at,bytes.count - at); if n < 0, errno == EINTR { continue }; if n <= 0 { return false }; at += n }; return true }
                    if !whole { drop(id,ComputerFault.lost) }
                }
            }
        } onCancel:{ drop(id,CancellationError()) }
    }
    private func drop(_ id:Int,_ error:any Error) { line.withLock { progress[id] = nil; return waiting.removeValue(forKey:id) }?.resume(throwing:error) }
}
