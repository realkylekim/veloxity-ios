import dnssd
import Foundation

/// Names of the internet, asked through the system of the exit. Its settings hold, and no other service hears of it.
enum NetName {
    struct Question { let name:String, type:UInt16, bytes:Data }
    static func question(_ data:Data) -> Question? {
        let b = [UInt8](data); guard b.count > 16, b[4] == 0, b[5] == 1, b[2] & 0x80 == 0 else { return nil }
        var at = 12, labels:[String] = []
        while at < b.count, b[at] != 0 { let many = Int(b[at]); guard many < 64, at + many + 1 < b.count, let label = String(bytes:b[at + 1...at + many],encoding:.utf8) else { return nil }; labels.append(label.replacing("\\",with:"\\\\").replacing(".",with:"\\.")); at += many + 1 }
        guard at + 5 <= b.count, !labels.isEmpty else { return nil }
        return Question(name:labels.joined(separator:"."),type:UInt16(b[at + 1]) << 8 | UInt16(b[at + 2]),bytes:Data(b[12..<at + 5]))
    }
    /// An answer with a code: 2 is trouble, 3 is that there is no such name.
    static func answer(_ ask:Data,_ question:Question,_ records:[(type:UInt16,ttl:UInt32,data:Data)],code:UInt8 = 0) -> Data {
        var out:Data = Data(ask.prefix(2)) + Data([0x81,0x80 | code,0,1]) + NetPacket.two(records.count) + Data([0,0,0,0]) + question.bytes
        for one in records { out += [0xc0,12] + NetPacket.two(Int(one.type)) + [0,1]; out += NetPacket.four(one.ttl) + NetPacket.two(one.data.count); out += one.data }
        return out
    }
    /// The addresses in an answer, with the name that was asked for.
    static func read(_ data:Data) -> [(NetHost,String)] {
        let b = [UInt8](data); guard b.count > 12, b[2] & 0x80 != 0 else { return [] }
        var ask = data; ask[ask.startIndex + 2] &= 0x7f
        guard let question = question(ask) else { return [] }
        var at = 12 + question.bytes.count, out:[(NetHost,String)] = []
        for _ in 0..<(Int(b[6]) << 8 | Int(b[7])) {
            while at < b.count, b[at] != 0, b[at] < 192 { at += Int(b[at]) + 1 }
            at += at < b.count && b[at] >= 192 ? 2 : 1
            guard at + 10 <= b.count else { break }
            let type = Int(b[at]) << 8 | Int(b[at + 1]), size = Int(b[at + 8]) << 8 | Int(b[at + 9]); at += 10
            guard at + size <= b.count else { break }
            if type == 1 || type == 28, let host = NetHost(b[at..<at + size]) { out.append((host,question.name.lowercased())) }
            at += size
        }
        return out
    }
    private final class Hunt:@unchecked Sendable {
        var ref:DNSServiceRef?, records:[(type:UInt16,ttl:UInt32,data:Data)] = [], done:((DNSServiceErrorType)->Void)?
        func end(_ code:DNSServiceErrorType) { guard let done else { return }; self.done = nil; if let ref { DNSServiceRefDeallocate(ref) }; ref = nil; done(code) }
    }
    private static let queue = DispatchQueue(label:"starmesh.names")
    /// `way` is the number of the network to ask over. A device with a tunnel would otherwise ask itself.
    static func ask(_ data:Data,_ way:UInt32 = 0) async -> Data? {
        guard let question = question(data) else { return nil }
        return await withCheckedContinuation { next in
            queue.async {
                let hunt = Hunt(), wide = Int32(question.type)
                hunt.done = { code in
                    // No record of this kind is an answer too, not trouble.
                    let empty = code == DNSServiceErrorType(kDNSServiceErr_NoSuchRecord) || code == DNSServiceErrorType(kDNSServiceErr_NoError)
                    next.resume(returning:answer(data,question,hunt.records,code:empty || !hunt.records.isEmpty ? 0 : code == DNSServiceErrorType(kDNSServiceErr_NoSuchName) ? 3 : 2))
                }
                let flags = DNSServiceFlags(kDNSServiceFlagsTimeout | kDNSServiceFlagsReturnIntermediates)
                let made = DNSServiceQueryRecord(&hunt.ref,flags,way,question.name + ".",UInt16(wide),UInt16(kDNSServiceClass_IN),{ _,flags,_,code,_,type,_,size,bytes,ttl,context in
                    let hunt = Unmanaged<Hunt>.fromOpaque(context!).takeUnretainedValue()
                    if code == kDNSServiceErr_NoError, let bytes, hunt.records.count < 40 {
                        var data = Data(bytes:bytes,count:Int(size)); if type == 5 { data = Data(data) }
                        hunt.records.append((type,min(ttl,300),data))
                    }
                    if code != kDNSServiceErr_NoError || (flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 && type != 5) { NetName.queue.async { hunt.end(code) } }
                },Unmanaged.passUnretained(hunt).toOpaque())
                guard made == kDNSServiceErr_NoError, let ref = hunt.ref else { hunt.end(made); return }
                DNSServiceSetDispatchQueue(ref,queue)
                queue.asyncAfter(deadline:.now() + 8) { hunt.end(DNSServiceErrorType(kDNSServiceErr_Timeout)) }
            }
        }
    }
}
