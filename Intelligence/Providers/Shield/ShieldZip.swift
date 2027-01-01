import Compression
import Foundation

struct ShieldZip:Sendable {
    private struct Entry:Sendable {
        let range:Range<Int>, size:Int, deflated:Bool, crc:UInt32
    }
    private let bytes:[UInt8]
    private var entries:[String:Entry] = [:]
    var names:[String] { Array(entries.keys) }

    init(_ data:Data) throws {
        let b = Array(data)
        bytes = b
        func u16(_ p:Int) -> Int { Int(b[p]) | (Int(b[p+1]) << 8) }
        func u32(_ p:Int) -> Int { u16(p) | (u16(p+2) << 16) }
        guard b.count >= 22,
              let end = stride(from:b.count-22,through:max(0,b.count-65557),by:-1).first(where:{
                  u32($0) == 0x06054b50 && $0+22+u16($0+20) == b.count
              }), u32(end+4) == 0, u16(end+8) == u16(end+10), (1...4096).contains(u16(end+10)),
              u32(end+16)+u32(end+12) == end else { throw ShieldReadError.unreadable }
        // Check the entire directory before inflating even one part.
        let directory = u32(end+16)
        var p = directory, total = 0, occupied:[Range<Int>] = []
        for _ in 0..<u16(end+10) {
            guard p+46 <= end, u32(p) == 0x02014b50, u16(p+34) == 0 else { throw ShieldReadError.unreadable }
            let flags = u16(p+8), method = u16(p+10), crc = u32(p+16)
            let packed = u32(p+20), size = u32(p+24), length = u16(p+28), local = u32(p+42)
            let next = p+46+length+u16(p+30)+u16(p+32)
            total += size
            guard next <= end, (1...1024).contains(length), flags & ~0x080e == 0,
                  method == 8 || (method == 0 && packed == size),
                  size <= 16*1024*1024, total <= 48*1024*1024, size <= packed*200 + 4096,
                  local+30 <= directory, u32(local) == 0x04034b50, u16(local+6) == flags,
                  u16(local+8) == method, u16(local+26) == length,
                  flags & 8 != 0 || (u32(local+14) == crc && u32(local+18) == packed && u32(local+22) == size)
            else { throw ShieldReadError.unreadable }
            let start = local+30+length+u16(local+28)
            let raw = b[p+46..<p+46+length]
            guard start+packed <= directory, raw.elementsEqual(b[local+30..<local+30+length]),
                  let name = String(bytes:raw,encoding:.utf8), !name.hasPrefix("/"), !name.contains("\\"),
                  !name.contains("\0"), !name.split(separator:"/").contains(".."), entries[name] == nil
            else { throw ShieldReadError.unreadable }
            occupied.append(local..<start+packed)
            entries[name] = Entry(range:start..<start+packed,size:size,deflated:method == 8,crc:UInt32(crc))
            p = next
        }
        guard p == end else { throw ShieldReadError.unreadable }
        var last = 0
        for area in occupied.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
            guard area.lowerBound >= last else { throw ShieldReadError.unreadable }
            last = area.upperBound
        }
    }

    func read(_ name:String) throws -> Data {
        guard let entry = entries[name] else { throw ShieldReadError.unreadable }
        let data:Data
        if entry.deflated {
            // One extra byte distinguishes the declared size from a truncated decompression bomb.
            var output = Data(count:entry.size+1)
            try bytes.withUnsafeBufferPointer { input in
                try output.withUnsafeMutableBytes { (buffer:UnsafeMutableRawBufferPointer) in
                    guard let src = input.baseAddress, let dst = buffer.bindMemory(to:UInt8.self).baseAddress
                    else { throw ShieldReadError.unreadable }
                    var stream = compression_stream(dst_ptr:dst,dst_size:0,src_ptr:src,src_size:0,state:nil)
                    guard compression_stream_init(&stream,COMPRESSION_STREAM_DECODE,COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
                    else { throw ShieldReadError.unreadable }
                    defer { compression_stream_destroy(&stream) }
                    stream.src_ptr = src.advanced(by:entry.range.lowerBound)
                    stream.src_size = entry.range.count
                    stream.dst_ptr = dst; stream.dst_size = buffer.count
                    let status = compression_stream_process(&stream,Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    guard status == COMPRESSION_STATUS_END, stream.dst_size == 1, stream.src_size == 0
                    else { throw ShieldReadError.unreadable }
                }
            }
            output.removeLast(); data = output
        } else { data = Data(bytes[entry.range]) }
        guard Self.checksum(data) == entry.crc else { throw ShieldReadError.unreadable }
        return data
    }

    private static let table:[UInt32] = (0..<256).map {
        var n = UInt32($0)
        for _ in 0..<8 { n = (n >> 1) ^ (n & 1 == 1 ? 0xedb88320 : 0) }
        return n
    }
    static func checksum(_ bytes:Data) -> UInt32 {
        var crc = UInt32.max
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
        return ~crc
    }
}
