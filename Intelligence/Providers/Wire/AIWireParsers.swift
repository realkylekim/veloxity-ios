import Foundation

enum AIWireLimit {
    static let event = 8 << 20, answer = 64 << 20
    static func check(_ count:Int, max:Int = event) throws {
        if count > max { throw AIFault(.tooLong,"Response exceeded the size limit.") }
    }
    static var interrupted:AIFault { AIFault(.interrupted,"The response ended unexpectedly.") }
    static var invalid:AIFault { AIFault(.unreadable,"Invalid response format.") }
}

private struct AIWireLines:Sendable {
    var bytes = Data(), cr = false, first = true, total = 0
    mutating func feed(_ data:Data,_ emit:(Data)throws -> Void) throws {
        try AIWireLimit.check(data.count, max:AIWireLimit.answer - total)
        total += data.count
        var start = data.startIndex
        for i in data.indices {
            let b = data[i]
            if cr {
                cr = false
                if b == 10 { start = i+1; continue }
            }
            if b == 10 || b == 13 {
                try append(data[start..<i])
                try emit(take())
                cr = b == 13
                start = i+1
            }
        }
        try append(data[start...])
    }
    mutating func append(_ part:Data) throws {
        try AIWireLimit.check(bytes.count + part.count)
        bytes.append(part)
    }
    mutating func take() -> Data {
        defer { bytes = Data(); first = false }
        return first && bytes.starts(with:[239,187,191]) ? Data(bytes.dropFirst(3)) : bytes
    }
}

struct AILineParser:Sendable {
    private var lines = AIWireLines()
    mutating func feed(_ piece:Data) throws -> [Data] {
        var result = [Data]()
        try lines.feed(piece) { if !$0.isEmpty { result.append($0) } }
        return result
    }
    mutating func finish() -> [Data] {
        let tail = lines.take()
        return tail.isEmpty ? [] : [tail]
    }
}

struct AISSEParser:Sendable {
    struct Event:Equatable,Sendable {
        var event:String, id:String, data:String
    }
    private struct Fields:Sendable {
        var name = "", id = "", data = Data(), retry:Int?, size = 0
        mutating func read(_ line:Data) throws -> Event? {
            if line.isEmpty {
                defer { size = 0; data = Data(); name = "" }
                guard !data.isEmpty else { return nil }
                return Event(event:name.isEmpty ? "message" : name,id:id,data:String(decoding:data.dropLast(),as:UTF8.self))
            }
            size += line.count + 1
            try AIWireLimit.check(size)
            guard line.first != 58 else { return nil }
            let split = line.firstIndex(of:58) ?? line.endIndex
            var value = line[split...].dropFirst()
            if value.first == 32 { value = value.dropFirst() }
            switch String(decoding:line[..<split],as:UTF8.self) {
            case "data": data.append(value); data.append(10)
            case "event": name = String(decoding:value,as:UTF8.self)
            case "id" where !value.contains(0): id = String(decoding:value,as:UTF8.self)
            case "retry" where value.allSatisfy({ (48...57).contains($0) }):
                if let n = Int(String(decoding:value,as:UTF8.self)) { retry = n }
            default: break
            }
            return nil
        }
    }
    private var lines = AIWireLines(), fields = Fields()
    var retry:Int? { fields.retry }
    var lastEventID:String { fields.id }
    mutating func feed(_ piece:Data) throws -> [Event] {
        var result = [Event]()
        try lines.feed(piece) { if let e = try fields.read($0) { result.append(e) } }
        try AIWireLimit.check(fields.size + lines.bytes.count)
        return result
    }
    // SSE discards the final block unless a blank line dispatched it.
    mutating func finish() -> [Event] { _ = lines.take(); fields.data = Data(); fields.name = ""; fields.size = 0; return [] }
}

struct AIEventStreamParser:Sendable {
    struct Frame:Equatable,Sendable {
        var headers:[String:String], payload:Data
        var types:[String:UInt8]
    }
    private var bytes = Data(), total = 0, expected = 12
    private static let table:[UInt32] = (0..<256).map { index in
        var v = UInt32(index)
        for _ in 0..<8 { v = v & 1 == 1 ? (v >> 1) ^ 0xedb88320 : v >> 1 }
        return v
    }
    static func crc32(_ bytes:Data) -> UInt32 {
        ~bytes.reduce(UInt32.max) { ($0 >> 8) ^ table[Int(($0 ^ UInt32($1)) & 255)] }
    }
    private func word(_ offset:Int) -> Int {
        bytes[offset..<offset+4].reduce(0) { $0 << 8 | Int($1) }
    }
    mutating func feed(_ piece:Data) throws -> [Frame] {
        try AIWireLimit.check(piece.count,max:AIWireLimit.answer - total)
        total += piece.count
        var start = piece.startIndex, frames = [Frame]()
        while start < piece.endIndex {
            let end = min(piece.endIndex,start + expected - bytes.count)
            bytes.append(piece[start..<end])
            start = end
            guard bytes.count == expected else { continue }
            if expected == 12 {
                guard Self.crc32(bytes.prefix(8)) == word(8), word(0) >= 16, word(4) <= word(0)-16 else { throw AIWireLimit.interrupted }
                try AIWireLimit.check(word(0))
                expected = word(0)
            } else {
                guard Self.crc32(bytes.dropLast(4)) == word(expected-4) else { throw AIWireLimit.interrupted }
                frames.append(try frame())
                bytes = Data()
                expected = 12
            }
        }
        return frames
    }
    mutating func finish() throws {
        if !bytes.isEmpty { throw AIWireLimit.interrupted }
    }
    private func frame() throws -> Frame {
        var offset = 12
        let end = 12 + word(4)
        var result = Frame(headers:[:],payload:Data(bytes[end..<expected-4]),types:[:])
        func read(_ n:Int) throws -> Data {
            guard offset+n <= end else { throw AIWireLimit.invalid }
            defer { offset += n }
            return bytes[offset..<offset+n]
        }
        func number(_ n:Int) throws -> UInt64 {
            try read(n).reduce(0) { $0 << 8 | UInt64($1) }
        }
        func string(_ n:Int) throws -> String {
            guard let value = String(data:try read(n),encoding:.utf8) else { throw AIWireLimit.invalid }
            return value
        }
        while offset < end {
            let key = try string(Int(number(1))), type = try UInt8(number(1))
            guard !key.isEmpty, result.headers[key] == nil else { throw AIWireLimit.invalid }
            result.types[key] = type
            let value:String
            switch type {
            case 0,1: value = type == 0 ? "true" : "false"
            case 2...5,8:
                let n = type == 8 ? 8 : 1 << Int(type-2), shift = 64 - 8*n
                value = try String(Int64(bitPattern:number(n) << shift) >> shift)
            case 6: value = try read(Int(number(2))).base64EncodedString()
            case 7: value = try string(Int(number(2)))
            case 9: value = try read(16).withUnsafeBytes { UUID(uuid:$0.loadUnaligned(as:uuid_t.self)).uuidString }
            default: throw AIWireLimit.invalid
            }
            result.headers[key] = value
        }
        return result
    }
}
