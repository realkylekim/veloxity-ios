import CryptoKit
import Foundation

/// The notation of BitTorrent: numbers, bytes, lists and dictionaries. Everything here comes from strangers.
indirect enum Bencode:Equatable,Sendable {
    case int(Int64), bytes(Data), list([Bencode]), dict([Data:Bencode])
    subscript(_ key:String) -> Bencode? { if case .dict(let d) = self { d[Data(key.utf8)] } else { nil } }
    var int:Int64? { if case .int(let n) = self { n } else { nil } }
    var data:Data? { if case .bytes(let d) = self { d } else { nil } }
    var text:String? { data.flatMap { String(data:$0,encoding:.utf8) } }
    var list:[Bencode]? { if case .list(let l) = self { l } else { nil } }

    /// `end` is where the value stopped, for messages with raw bytes behind it.
    static func read(_ data:Data) -> (value:Bencode,end:Int)? { var reader = Reader(Array(data)); return reader.value(0).map { ($0,reader.at) } }
    /// The bytes of one entry of the outer dictionary, exactly as they were written: their checksum is the name of a torrent.
    static func raw(_ key:String,in data:Data) -> Data? {
        let all = Array(data); var reader = Reader(all); guard all.first == UInt8(ascii:"d") else { return nil }
        reader.at = 1
        while reader.at < all.count, all[reader.at] != UInt8(ascii:"e") {
            guard case .bytes(let name)? = reader.value(1) else { return nil }
            let from = reader.at; guard reader.value(1) != nil else { return nil }
            if name == Data(key.utf8) { return Data(all[from..<reader.at]) }
        }
        return nil
    }
    var written:Data {
        switch self {
        case .int(let n): Data("i\(n)e".utf8)
        case .bytes(let d): Data("\(d.count):".utf8) + d
        case .list(let l): l.reduce(Data("l".utf8)) { $0 + $1.written } + Data("e".utf8)
        case .dict(let d): d.sorted { $0.key.lexicographicallyPrecedes($1.key) }.reduce(Data("d".utf8)) { $0 + Bencode.bytes($1.key).written + $1.value.written } + Data("e".utf8)
        }
    }
    private struct Reader {
        let all:[UInt8]; var at = 0, count = 0
        init(_ all:[UInt8]) { self.all = all }
        mutating func number(_ stop:UInt8) -> Int64? {
            var text = ""
            while at < all.count, all[at] != stop { guard text.count < 20, all[at] == 45 || (48...57).contains(all[at]) else { return nil }; text.append(Character(UnicodeScalar(all[at]))); at += 1 }
            guard at < all.count else { return nil }; at += 1; return Int64(text)
        }
        mutating func value(_ depth:Int) -> Bencode? {
            count += 1; guard at < all.count, depth < 24, count < 400_000 else { return nil }
            switch all[at] {
            case UInt8(ascii:"i"): at += 1; return number(UInt8(ascii:"e")).map(Bencode.int)
            case UInt8(ascii:"l"):
                at += 1; var out:[Bencode] = []
                while at < all.count, all[at] != UInt8(ascii:"e") { guard let one = value(depth + 1) else { return nil }; out.append(one) }
                guard at < all.count else { return nil }; at += 1; return .list(out)
            case UInt8(ascii:"d"):
                at += 1; var out:[Data:Bencode] = [:]
                while at < all.count, all[at] != UInt8(ascii:"e") { guard case .bytes(let key)? = value(depth + 1), let one = value(depth + 1) else { return nil }; out[key] = one }
                guard at < all.count else { return nil }; at += 1; return .dict(out)
            case 48...57:
                guard let many = number(UInt8(ascii:":")), many >= 0, many <= all.count - at else { return nil }
                defer { at += Int(many) }; return .bytes(Data(all[at..<at + Int(many)]))
            default: return nil
            }
        }
    }
}

enum TorrentFault:Error,Equatable { case link, newer, broken, noPeers, noModel, space, tor }

/// A magnet link: the checksum of what is wanted, and hints where to ask.
struct Magnet:Codable,Equatable,Sendable {
    var hash:Data, name = "", trackers:[String] = [], peers:[String] = []
    /// The description itself, when it came from a torrent file.
    var info:Data?
    init(_ text:String) throws {
        let text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.utf8.count <= 16_384, let parts = URLComponents(string:text), parts.scheme?.lowercased() == "magnet" else { throw TorrentFault.link }
        let items = parts.queryItems ?? [], topics = items.filter { $0.name == "xt" || $0.name.hasPrefix("xt.") }.compactMap(\.value)
        guard let one = topics.first(where:{ $0.lowercased().hasPrefix("urn:btih:") }) else { throw topics.contains { $0.lowercased().hasPrefix("urn:btmh:") } ? TorrentFault.newer : TorrentFault.link }
        guard let hash = Self.digits(String(one.dropFirst(9))) else { throw TorrentFault.link }
        self.hash = hash
        name = String((items.first { $0.name == "dn" }?.value ?? "").replacing("+",with:" ").prefix(200))
        trackers = Array(items.filter { $0.name == "tr" || $0.name.hasPrefix("tr.") }.compactMap(\.value).prefix(24))
        peers = Array(items.filter { $0.name == "x.pe" }.compactMap(\.value).prefix(24))
    }
    init(torrent data:Data) throws {
        guard data.count <= 32 << 20, let info = Bencode.raw("info",in:data), let all = Bencode.read(data)?.value else { throw TorrentFault.link }
        _ = try TorrentInfo(info)
        self.info = info; hash = Data(Insecure.SHA1.hash(data:info)); name = String((all["info"]?["name"]?.text ?? "").prefix(200))
        trackers = Array(([all["announce"]?.text].compactMap { $0 } + (all["announce-list"]?.list ?? []).flatMap { $0.list ?? [] }.compactMap(\.text)).prefix(24))
    }
    var id:String { hash.map { String(format:"%02x",$0) }.joined() }
    static func digits(_ text:String) -> Data? {
        let all = Array(text.uppercased().utf8)
        if all.count == 40 { let out = stride(from:0,to:40,by:2).compactMap { UInt8(String(decoding:all[$0..<$0 + 2],as:UTF8.self),radix:16) }; return out.count == 20 ? Data(out) : nil }
        guard all.count == 32 else { return nil }
        var out = Data(), hold = 0, bits = 0
        for c in all { let v:Int; switch c { case 65...90: v = Int(c) - 65; case 50...55: v = Int(c) - 24; default: return nil }; hold = hold << 5 | v; bits += 5; if bits >= 8 { bits -= 8; out.append(UInt8(hold >> bits & 255)) } }
        return out
    }
}

/// What the torrent holds. It is only believed when its checksum is the one in the link.
struct TorrentInfo:Sendable,Equatable {
    struct File:Sendable,Equatable { let path:[String], length:Int64, start:Int64; var name:String { path.last ?? "" } }
    let name:String, size:Int, sums:Data, files:[File], total:Int64
    var count:Int { sums.count / 20 }
    init(_ raw:Data) throws {
        guard let info = Bencode.read(raw)?.value, let size = info["piece length"]?.int, let sums = info["pieces"]?.data, let name = info["name"]?.text else { throw TorrentFault.newer }
        guard size >= 16_384, size <= 64 << 20, !sums.isEmpty, sums.count % 20 == 0 else { throw TorrentFault.broken }
        func plain(_ part:String) throws -> String { guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), part.rangeOfCharacter(from:.controlCharacters) == nil, part.count <= 255 else { throw TorrentFault.broken }; return part }
        var files:[File] = [], at:Int64 = 0
        func add(_ path:[String],_ length:Int64?) throws { guard let length, length >= 0, length < 1 << 42, at < 1 << 43 else { throw TorrentFault.broken }; files.append(File(path:path,length:length,start:at)); at += length }
        if let list = info["files"]?.list {
            guard list.count <= 20_000 else { throw TorrentFault.broken }
            for one in list { guard let path = one["path"]?.list, !path.isEmpty, path.count <= 24 else { throw TorrentFault.broken }; try add(path.map { try plain($0.text ?? "") },one["length"]?.int) }
        } else { try add([plain(name)],info["length"]?.int) }
        guard at > 0, Int64(sums.count / 20) == (at + size - 1) / size else { throw TorrentFault.broken }
        self.name = name; self.size = Int(size); self.sums = sums; self.files = files; total = at
    }
    func length(_ piece:Int) -> Int { Int(min(Int64(size),total - Int64(piece) * Int64(size))) }
    func sum(_ piece:Int) -> Data { sums.subdata(in:sums.startIndex + piece * 20 ..< sums.startIndex + piece * 20 + 20) }
    func pieces(_ file:File) -> Range<Int> { file.length == 0 ? 0..<0 : Int(file.start / Int64(size))..<Int((file.start + file.length - 1) / Int64(size)) + 1 }
    var models:[Int] { files.indices.filter { files[$0].name.lowercased().hasSuffix(".gguf") && files[$0].length > 32 } }
}
