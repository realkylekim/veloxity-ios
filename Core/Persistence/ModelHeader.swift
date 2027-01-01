import Foundation

/// The first pages of a GGUF file: what the model says about itself. Read by hand, because the file may come from anyone.
struct ModelHeader:Equatable,Sendable {
    var architecture = "", name = "", license = "", quant:String?, context:Int?, weights:Int64 = 0, tensors = 0, projector = false
    /// The numbers the makers of the format gave to the ways of storing weights.
    private static let kinds:[Int:String] = [0:"F32",1:"F16",2:"Q4_0",3:"Q4_1",7:"Q8_0",8:"Q5_0",9:"Q5_1",10:"Q2_K",11:"Q3_K_S",12:"Q3_K_M",13:"Q3_K_L",14:"Q4_K_S",15:"Q4_K_M",16:"Q5_K_S",17:"Q5_K_M",18:"Q6_K",25:"IQ4_NL",30:"IQ4_XS",32:"BF16"]
    static func read(_ url:URL) throws -> ModelHeader {
        let file = try FileHandle(forReadingFrom:url); defer { try? file.close() }
        var reader = Reader(file:file), out = ModelHeader()
        guard try reader.take(4) == Data("GGUF".utf8) else { throw LocalFailure("Not a GGUF file.") }
        let version = try reader.number(4); guard version == 2 || version == 3 else { throw LocalFailure("Not a GGUF file.") }
        let tensors = try reader.number(8), pairs = try reader.number(8)
        guard tensors > 0, tensors < 200_000, pairs < 100_000 else { throw LocalFailure("Not a GGUF file.") }
        var words:[String:String] = [:], numbers:[String:UInt64] = [:]
        for _ in 0..<pairs {
            let key = String(decoding:try reader.text(1 << 16),as:UTF8.self), kind = try reader.number(4)
            if kind == 8 { let data = try reader.text(64 << 20); if key.hasPrefix("general."), data.count < 4096 { words[key] = String(decoding:data,as:UTF8.self) } }
            else if kind == 9 { try reader.list(0) }
            else { let value = try reader.number(Reader.width(kind)); if [0,2,4,10].contains(kind) { numbers[key] = value } }
        }
        for _ in 0..<tensors {
            _ = try reader.text(4096); let many = try reader.number(4); guard many <= 8 else { throw LocalFailure("Not a GGUF file.") }
            var all:Int64 = 1; for _ in 0..<many { let (next,over) = all.multipliedReportingOverflow(by:Int64(clamping:try reader.number(8))); guard !over else { throw LocalFailure("Not a GGUF file.") }; all = next }
            _ = try reader.number(4); _ = try reader.number(8); out.weights = out.weights.addingReportingOverflow(all).partialValue
        }
        out.tensors = Int(tensors); out.architecture = words["general.architecture"] ?? ""; out.name = words["general.name"] ?? ""; out.license = (words["general.license"] ?? "").lowercased()
        out.projector = out.architecture == "clip" || words["general.type"] == "mmproj"
        out.quant = numbers["general.file_type"].flatMap { kinds[Int(clamping:$0)] }; out.context = numbers[out.architecture + ".context_length"].map { Int(clamping:$0) }
        return out
    }
    private struct Reader {
        let file:FileHandle; var page = Data(), at = 0
        mutating func take(_ count:Int) throws -> Data {
            guard count >= 0, count <= 64 << 20 else { throw LocalFailure("Not a GGUF file.") }
            if page.count - at < count { page = page.dropFirst(at) + (try file.read(upToCount:max(1 << 20,count)) ?? Data()); page = Data(page); at = 0 }
            guard page.count - at >= count else { throw LocalFailure("Incomplete download.") }
            defer { at += count }; return page.subdata(in:at..<at + count)
        }
        mutating func number(_ width:Int) throws -> UInt64 { try take(width).reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        mutating func text(_ most:Int) throws -> Data { let many = try number(8); guard many <= UInt64(most) else { throw LocalFailure("Not a GGUF file.") }; return try take(Int(many)) }
        static func width(_ kind:UInt64) throws -> Int { switch kind { case 0,1,7: 1; case 2,3: 2; case 4,5,6: 4; case 10,11,12: 8; default: throw LocalFailure("Not a GGUF file.") } }
        mutating func list(_ depth:Int) throws {
            let kind = try number(4), many = try number(8); guard many < 1 << 24, depth < 4 else { throw LocalFailure("Not a GGUF file.") }
            if kind == 8 { for _ in 0..<many { _ = try text(1 << 24) } } else if kind == 9 { for _ in 0..<many { try list(depth + 1) } } else { var left = Int(many) * (try Self.width(kind)); while left > 0 { let part = min(left,1 << 20); _ = try take(part); left -= part } }
        }
    }
}
