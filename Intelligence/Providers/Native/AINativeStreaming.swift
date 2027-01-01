import Foundation

struct AINativeLines {
    var bytes = Data()
    var skipLF = false
    var first = true

    mutating func push(_ byte:UInt8) throws -> Data? {
        if skipLF {
            skipLF = false
            if byte == 10 { return nil }
        }
        if byte == 13 || byte == 10 {
            skipLF = byte == 13
            defer { bytes = Data(); first = false }
            return first && bytes.starts(with:[239,187,191]) ? Data(bytes.dropFirst(3)) : bytes
        }
        guard bytes.count < AINative.eventLimit else { throw AINative.large }
        bytes.append(byte)
        return nil
    }
}

struct AINativeSSE {
    var lines = AINativeLines()
    var name = ""
    var body = Data()
    var size = 0

    mutating func push(_ byte:UInt8) throws -> (String,Data)? {
        size += 1
        guard size <= AINative.eventLimit else { throw AINative.large }
        guard let line = try lines.push(byte) else { return nil }
        if line.isEmpty {
            defer { size = 0; body = Data(); name = "" }
            guard !body.isEmpty else { return nil }
            body.removeLast()
            return (name,body)
        }
        let end = line.firstIndex(of:58) ?? line.endIndex
        var value = line.dropFirst(min(end+1,line.count))
        if value.first == 32 { value = value.dropFirst() }
        switch String(decoding:line.prefix(end),as:UTF8.self) {
        case "event": name = String(decoding:value,as:UTF8.self)
        case "data": body.append(contentsOf:value); body.append(10)
        default: break
        }
        return nil
    }
}

struct AINativeFrames {
    private static let table:[UInt32] = (0..<256).map { n in
        var x = UInt32(n)
        for _ in 0..<8 { x = x & 1 == 0 ? x >> 1 : (x >> 1) ^ 0xedb88320 }
        return x
    }
    static func crc(_ data:Data) -> UInt32 {
        ~data.reduce(UInt32.max) { ($0 >> 8) ^ table[Int(($0 ^ UInt32($1)) & 255)] }
    }
    private var frame = Data()
    private var length = 0
    private var headerEnd = 0

    private func number(_ start:Int,_ n:Int = 4) -> Int {
        frame[start..<start+n].reduce(0) { ($0 << 8) | Int($1) }
    }

    mutating func push(_ byte:UInt8) throws -> (String,Data)? {
        frame.append(byte)
        if frame.count == 12 {
            guard Self.crc(frame.prefix(8)) == number(8) else { throw AINative.bad }
            length = number(0)
            headerEnd = number(4)+12
            guard length <= AINative.eventLimit else { throw AINative.large }
            guard length >= headerEnd+4, headerEnd <= 131084 else { throw AINative.bad }
        }
        guard length > 0, frame.count == length else { return nil }
        defer { frame = Data(); length = 0 }
        guard Self.crc(frame.dropLast(4)) == number(length-4) else { throw AINative.bad }
        var i = 12, headers = [String:String]()
        while i < headerEnd {
            let n = Int(frame[i])
            i += 1
            guard n > 0, i+n < headerEnd else { throw AINative.bad }
            let key = String(decoding:frame[i..<i+n],as:UTF8.self)
            i += n
            let tag = frame[i]
            i += 1
            switch tag {
            case 6,7:
                guard i+2 <= headerEnd else { throw AINative.bad }
                let count = number(i,2)
                i += 2
                guard i+count <= headerEnd else { throw AINative.bad }
                if tag == 7 { headers[key] = String(decoding:frame[i..<i+count],as:UTF8.self) }
                i += count
            case 0...5,8,9: i += [0,0,1,2,4,8,0,0,8,16][Int(tag)]
            default: throw AINative.bad
            }
            guard i <= headerEnd else { throw AINative.bad }
        }
        if let type = headers[":message-type"], type != "event" {
            let busy = headers[":exception-type"] == "throttlingException"
            throw AIFault(busy ? .busy : .down,"Provider stream error.")
        }
        guard let name = headers[":event-type"] else { throw AINative.bad }
        return (name,Data(frame[headerEnd..<length-4]))
    }
}

final class AINativeReader {
    enum Format { case sse, lines, frames, whole }
    typealias Decode = (String,Data) throws -> [AIEvent]
    private var iterator:AsyncThrowingStream<Data,any Error>.Iterator?
    private var chunk = Data(), offset = 0, total = 0
    private var lines = AINativeLines(), sse = AINativeSSE(), frames = AINativeFrames()
    private let format:Format
    private let decode:Decode
    private var pending:ArraySlice<AIEvent> = []
    private var done = false

    init(_ req:URLRequest,_ line:AILine,_ format:Format,decode:@escaping Decode) async throws {
        self.format = format
        self.decode = decode
        if format == .whole {
            let data = try await AINative.send(req,line).0
            pending = try decode("",data)[...]
        } else {
            var request = req
            if format == .sse { request.setValue("text/event-stream",forHTTPHeaderField:"Accept") }
            let signed = try await AISigner.sign(request,line)
            try Task.checkCancellation()
            iterator = try await line.transport.open(signed,line.provider).0.makeAsyncIterator()
        }
    }

    init(events:[AIEvent]) {
        format = .whole
        decode = { _,_ in [] }
        pending = events[...]
    }

    private func validate(_ event:AIEvent) throws {
        let size:Int
        switch event {
        case .text(let text),.thinking(let text): size = text.utf8.count
        case .call(let c): size = c.broken?.utf8.count ?? c.arguments.data.count
        case .media(let media): size = media.data.count
        case .kept(.thinking(let text,let sealed,_)): size = sealed?.data.count ?? text.utf8.count
        default: return
        }
        guard size <= AINative.eventLimit else { throw AINative.large }
    }

    func next() async throws -> AIEvent? {
        while !done {
            try Task.checkCancellation()
            if let event = pending.popFirst() {
                try validate(event)
                if case .stop = event { done = true; iterator = nil; chunk = Data() }
                return event
            }
            if offset == chunk.count {
                guard let data = try await iterator?.next() else {
                    if format == .lines, !lines.bytes.isEmpty {
                        pending = try decode("",lines.bytes)[...]
                        lines.bytes = Data()
                        continue
                    }
                    throw AINative.broken
                }
                total += data.count
                guard total <= AINative.totalLimit else { throw AINative.large }
                chunk = data
                offset = 0
            }
            while offset < chunk.count {
                if offset & 4095 == 0 { try Task.checkCancellation() }
                let byte = chunk[chunk.startIndex+offset]
                offset += 1
                let packet:(String,Data)?
                switch format {
                case .sse: packet = try sse.push(byte)
                case .lines:
                    guard let row = try lines.push(byte), !row.isEmpty else { continue }
                    packet = ("",row)
                case .frames: packet = try frames.push(byte)
                case .whole: throw AINative.bad
                }
                if let (name,data) = packet {
                    pending = try decode(name,data)[...]
                    break
                }
            }
        }
        return nil
    }
}

// AsyncThrowingStream can be copied. Only one pull may own the iterator at a time.
final class AINativeSource:@unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var start:(@Sendable () async throws -> AINativeReader)?
    private var reader:AINativeReader?
    init(_ start:@escaping @Sendable () async throws -> AINativeReader) { self.start = start }

    func next() async throws -> AIEvent? {
        guard lock.withLock({ if busy { return false }; busy = true; return true }) else { throw AINative.bad }
        defer { lock.withLock { busy = false } }
        do {
            try Task.checkCancellation()
            if let start { self.start = nil; reader = try await start() }
            let event = try await reader?.next()
            if case .stop = event { reader = nil }
            return event
        } catch {
            start = nil
            reader = nil
            throw AINative.fault(error)
        }
    }
}
