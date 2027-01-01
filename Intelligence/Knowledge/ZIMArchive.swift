import Compression
import Foundation

/// Reads one ZIM file in place. Only the parts that are asked for are read and unpacked, so a library of a hundred
/// gigabytes needs no more memory than a small one.
final class ZIMArchive:@unchecked Sendable {
    struct Entry:Sendable,Equatable {
        let index:Int
        let space:Character
        let path:String, title:String
        let mime:Int
        /// Where a redirect points.
        let target:Int?
        let cluster:Int, blob:Int
    }
    struct Fault:LocalizedError { let text:String; var errorDescription:String? { text } }

    let url:URL
    let id:UUID
    let count:Int
    private let clusters:Int
    private let paths:UInt64, titles:UInt64, places:UInt64
    private let main:Int?
    private let mimes:[String]
    /// Since 2021 all articles are in one namespace.
    private let modern:Bool
    private let file:Int32
    private let size:UInt64
    private let lock = NSLock()
    private let once = NSLock()
    private var cache:[Int:(data:Data,used:UInt64)] = [:], held = 0, clock:UInt64 = 0
    private var entries:[Int:Entry] = [:]
    static let room = 24 << 20

    init(_ url:URL) throws {
        self.url = url
        file = Darwin.open(url.path,O_RDONLY)
        guard file >= 0 else { throw Fault(text:"The library could not be opened.") }
        size = UInt64(max(0,lseek(file,0,SEEK_END)))
        let file = file, size = size
        func grab(_ at:UInt64,_ count:Int) throws -> Data {
            guard count >= 0, at <= size, UInt64(count) <= size - at else { throw Fault(text:"The library is not complete.") }
            var data = Data(count:count)
            let got = data.withUnsafeMutableBytes { pread(file,$0.baseAddress,count,off_t(at)) }
            guard got == count else { throw Fault(text:"The library could not be read.") }
            return data
        }
        do {
            let head = try grab(0,80)
            guard head.number(0,4) == 0x044D_495A else { throw Fault(text:"This is not a ZIM file.") }
            modern = head.number(4,2) >= 6 && head.number(6,2) >= 1
            id = head.subdata(in:8..<24).withUnsafeBytes { UUID(uuid:$0.loadUnaligned(as:uuid_t.self)) }
            count = Int(head.number(24,4)); clusters = Int(head.number(28,4))
            paths = head.number(32,8); titles = head.number(40,8); places = head.number(48,8)
            let first = Int(head.number(64,4))
            main = first < count ? first : nil
            guard count > 0, clusters > 0, paths < size, places < size else { throw Fault(text:"The library is damaged.") }
            // A list of short names, ended by an empty one.
            let start = head.number(56,8), raw = try grab(start,Int(min(65536,size - min(start,size))))
            var names = [String](), from = raw.startIndex
            while let end = raw[from...].firstIndex(of:0), end > from { names.append(String(decoding:raw[from..<end],as:UTF8.self)); from = end + 1 }
            mimes = names
        } catch { Darwin.close(file); throw error }
    }
    deinit { Darwin.close(file) }

    private func grab(_ at:UInt64,_ count:Int) throws -> Data {
        guard count >= 0, at <= size, UInt64(count) <= size - at else { throw Fault(text:"The library is damaged.") }
        var data = Data(count:count)
        guard data.withUnsafeMutableBytes({ pread(file,$0.baseAddress,count,off_t(at)) }) == count else { throw Fault(text:"The library could not be read.") }
        return data
    }

    // MARK: Entries

    func entry(_ index:Int) throws -> Entry {
        guard index >= 0, index < count else { throw Fault(text:"There is no such entry.") }
        if let known = lock.withLock({ entries[index] }) { return known }
        let at = try grab(paths + UInt64(index) * 8,8).number(0,8)
        guard at < size else { throw Fault(text:"The library is damaged.") }
        var length = Int(min(512,size - at)), data = try grab(at,length)
        let mime = Int(data.number(0,2)), jump = mime == 0xFFFF, start = jump ? 12 : 16
        // Almost every name fits in the first read.
        while true {
            if let first = data[min(start,data.count)...].firstIndex(of:0), let second = data[(first + 1)...].firstIndex(of:0) {
                let path = String(decoding:data[start..<first],as:UTF8.self), title = String(decoding:data[(first + 1)..<second],as:UTF8.self)
                let made = Entry(index:index,space:Character(UnicodeScalar(data[3])),path:path,title:title.isEmpty ? path : title,mime:mime,target:jump ? Int(data.number(8,4)) : nil,
                                 cluster:jump ? 0 : Int(data.number(8,4)),blob:jump ? 0 : Int(data.number(12,4)))
                lock.withLock { if entries.count > 4000 { entries.removeAll(keepingCapacity:true) }; entries[index] = made }
                return made
            }
            guard length < 16384, UInt64(length) < size - at else { throw Fault(text:"The library is damaged.") }
            length = Int(min(UInt64(length * 4),size - at)); data = try grab(at,length)
        }
    }
    /// Follows redirects a few steps, never in a circle.
    func resolve(_ entry:Entry) throws -> Entry {
        var entry = entry
        for _ in 0..<8 { guard let target = entry.target else { return entry }; entry = try self.entry(target) }
        throw Fault(text:"The entry leads nowhere.")
    }
    func mime(_ entry:Entry) -> String { mimes.indices.contains(entry.mime) ? mimes[entry.mime] : "" }
    var article:Character { modern ? "C" : "A" }
    var front:Entry? {
        if let main, let entry = try? resolve(self.entry(main)) { return entry }
        return find("W","mainPage").flatMap { try? resolve($0) }
    }

    /// The first place in the sorted list of paths that is not before the given one. Names are compared by their bytes.
    private func place(_ space:Character,_ path:String) throws -> Int {
        let want = Array(String(space).utf8) + Array(path.utf8)
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2, entry = try entry(middle)
            if (Array(String(entry.space).utf8) + Array(entry.path.utf8)).lexicographicallyPrecedes(want) { low = middle + 1 } else { high = middle }
        }
        return low
    }
    func find(_ space:Character,_ path:String) -> Entry? {
        guard let at = try? place(space,path), at < count, let entry = try? entry(at), entry.space == space, entry.path == path else { return nil }
        return entry
    }
    func article(_ path:String) -> Entry? { find(article,path) ?? (path.removingPercentEncoding).flatMap { $0 == path ? nil : find(article,$0) } ?? (modern ? nil : find("-",path) ?? find("I",path)) }
    /// Articles whose path begins with the given letters.
    func beginning(_ prefix:String,most:Int) -> [Entry] {
        guard !prefix.isEmpty, var at = try? place(article,prefix) else { return [] }
        var out = [Entry]()
        while at < count, out.count < most, let entry = try? entry(at), entry.space == article, entry.path.hasPrefix(prefix) { if isText(entry) { out.append(entry) }; at += 1 }
        return out
    }
    func isText(_ entry:Entry) -> Bool { entry.target != nil || mime(entry).hasPrefix("text/html") }

    /// Titles in order, when the file has such a list.
    private lazy var order:(at:UInt64,count:Int,inside:Data?)? = {
        if titles > 0, titles != .max, titles < size, titles + UInt64(count) * 4 <= size { return (titles,count,nil) }
        for name in ["listing/titleOrdered/v1","listing/titleOrdered/v0"] { if let entry = find("X",name), let data = try? content(entry), data.count >= 4 { return (0,data.count / 4,data) } }
        return nil
    }()
    private func titled(_ place:Int) throws -> Entry? {
        guard let order = self.order, place < order.count else { return nil }
        let index = try order.inside.map { $0.number(place * 4,4) } ?? grab(order.at + UInt64(place) * 4,4).number(0,4)
        return try entry(Int(index))
    }
    /// Articles whose title begins with the given letters.
    func titled(_ prefix:String,most:Int) -> [Entry] {
        guard !prefix.isEmpty, let order = once.withLock({ order }) else { return [] }
        let want = [UInt8(ascii:"\0")] + Array(prefix.utf8), space = Array(String(article).utf8)
        func key(_ entry:Entry) -> [UInt8] { let own = Array(String(entry.space).utf8); return (own == space ? [0] : own.lexicographicallyPrecedes(space) ? [] : [1]) + Array(entry.title.utf8) }
        var low = 0, high = order.count
        while low < high { let middle = (low + high) / 2; guard let entry = try? titled(middle) else { return [] }; if key(entry).lexicographicallyPrecedes(want) { low = middle + 1 } else { high = middle } }
        var out = [Entry]()
        while low < order.count, out.count < most, let entry = try? titled(low), entry.space == article, entry.title.hasPrefix(prefix) { if isText(entry) { out.append(entry) }; low += 1 }
        return out
    }

    // MARK: Content

    func content(_ entry:Entry) throws -> Data {
        let entry = try resolve(entry)
        guard entry.cluster < clusters else { throw Fault(text:"The library is damaged.") }
        let at = try grab(places + UInt64(entry.cluster) * 8,8).number(0,8)
        let next = entry.cluster + 1 < clusters ? try grab(places + UInt64(entry.cluster + 1) * 8,8).number(0,8) : size
        guard at < size else { throw Fault(text:"The library is damaged.") }
        let info = try grab(at,1)[0], kind = info & 15, wide = info & 16 != 0 ? 8 : 4
        if kind < 2 {
            // Not packed: pictures and films are read on their own, without the rest.
            let first = Int(try grab(at + 1,wide).number(0,wide)) / wide
            guard entry.blob + 1 < first else { throw Fault(text:"The library is damaged.") }
            let ends = try grab(at + 1 + UInt64(entry.blob * wide),wide * 2), from = ends.number(0,wide), to = ends.number(wide,wide)
            guard to >= from, to - from < 256 << 20 else { throw Fault(text:"The entry is too large.") }
            return try grab(at + 1 + from,Int(to - from))
        }
        let whole = try unpacked(entry.cluster,at:at,end:next > at ? min(next,size) : size,kind:kind)
        guard whole.count >= wide else { throw Fault(text:"The library is damaged.") }
        let first = Int(whole.number(0,wide)) / wide
        guard entry.blob + 1 < first, (entry.blob + 2) * wide <= whole.count else { throw Fault(text:"The library is damaged.") }
        let from = Int(whole.number(entry.blob * wide,wide)), to = Int(whole.number((entry.blob + 1) * wide,wide))
        guard from <= to, to <= whole.count else { throw Fault(text:"The library is damaged.") }
        return whole.subdata(in:from..<to)
    }
    private func unpacked(_ index:Int,at:UInt64,end:UInt64,kind:UInt8) throws -> Data {
        lock.lock()
        if let known = cache[index] { clock += 1; cache[index]!.used = clock; lock.unlock(); return known.data }
        lock.unlock()
        guard end - at < 128 << 20 else { throw Fault(text:"A part of the library is too large.") }
        let packed = try grab(at + 1,Int(end - at - 1))
        guard kind == 4 || kind == 5 else { throw Fault(text:"This library uses a packing that is no longer supported.") }
        let data = try kind == 5 ? Self.zstd(packed) : Self.xz(packed)
        lock.withLock {
            clock += 1
            guard data.count < Self.room else { return }
            cache[index] = (data,clock); held += data.count
            // The ones not used for longest leave first.
            while held > Self.room, let oldest = cache.min(by:{ $0.value.used < $1.value.used }) { held -= oldest.value.data.count; cache[oldest.key] = nil }
        }
        return data
    }
    func release() { lock.withLock { cache = [:]; held = 0; entries = [:] } }

    static func zstd(_ data:Data) throws -> Data {
        var out:UnsafeMutablePointer<UInt8>?, length = 0
        let ok = data.withUnsafeBytes { vx_zstd_unpack($0.bindMemory(to:UInt8.self).baseAddress!,data.count,256 << 20,&out,&length) }
        guard ok == 1, let out else { throw Fault(text:"A part of the library is damaged.") }
        return Data(bytesNoCopy:out,count:length,deallocator:.free)
    }
    static func xz(_ data:Data) throws -> Data {
        var out = Data(), from = 0
        let filter = try InputFilter(.decompress,using:.lzma,bufferCapacity:1 << 16) { (count:Int) -> Data? in
            guard from < data.count else { return nil }
            defer { from += count }
            return data.subdata(in:from..<min(data.count,from + count))
        }
        while let piece = try filter.readData(ofLength:1 << 18), !piece.isEmpty { out += piece; guard out.count < 256 << 20 else { throw Fault(text:"A part of the library is too large.") } }
        return out
    }

    // MARK: About the library

    func metadata(_ name:String) -> String? { find("M",name).flatMap { try? content($0) }.map { String(decoding:$0,as:UTF8.self) } }
    func picture() -> Data? { for name in ["Illustration_48x48@1","Favicon"] { if let entry = find("M",name) ?? find("-",name.lowercased()), let data = try? content(entry) { return data } }; return nil }
}

extension Data {
    /// A little-endian number. The caller has checked that it is inside.
    fileprivate func number(_ at:Int,_ size:Int) -> UInt64 {
        var value:UInt64 = 0
        for index in 0..<size where at + index < count { value |= UInt64(self[startIndex + at + index]) << (8 * index) }
        return value
    }
}
