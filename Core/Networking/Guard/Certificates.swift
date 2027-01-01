import Foundation
import Security

/// Judges the certificate of every connection. It has to be valid, and no authority in its chain may be a Chinese one.
enum Certificates {
    enum Verdict:Equatable, Sendable { case fine, broken(String), chinese(String) }

    /// Checking may ask the network, so this never runs on the main thread.
    static func judge(_ trust:SecTrust) async -> Verdict {
        nonisolated(unsafe) let trust = trust
        return await withCheckedContinuation { done in DispatchQueue.global(qos:.userInitiated).async { done.resume(returning:verdict(trust)) } }
    }
    static func verdict(_ trust:SecTrust) -> Verdict {
        var fault:CFError?
        let valid = SecTrustEvaluateWithError(trust,&fault)
        let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
        // The authority comes first: it is the reason that counts, valid or not.
        for part in chain { if let name = chinese(part) { return .chinese(name) } }
        guard valid, !chain.isEmpty else { return .broken((fault as Error?)?.localizedDescription ?? "") }
        return .fine
    }
    /// The name of the authority when whoever signed this certificate is Chinese. Whose site it is does not matter.
    static func chinese(_ certificate:SecCertificate) -> String? {
        guard let data = SecCertificateCopyNormalizedIssuerSequence(certificate) as Data? else { return nil }
        let name = fields([UInt8](data))
        let shown = name[.organization] ?? name[.common] ?? "CN"
        if name[.country]?.uppercased() == "CN" { return shown }
        let words = [name[.organization],name[.unit],name[.common]].compactMap { $0?.lowercased() }.joined(separator:" ")
        return authorities.contains { words.contains($0) } ? shown : nil
    }
    /// Chinese authorities, for certificates that name no country or another one.
    static let authorities = ["cfca","china financial certification","cnnic","china internet network information","wosign","wotrus","startcom","trustasia","gdca","global digital cybersecurity authority","guang dong certificate","unitrust","sheca","shanghai electronic certificate","itruschina","vtrus","bjca","beijing certificate authority","shecca","xinnet","hangzhou ntsw","ctca","zhejiang ca","sichuan ca"]

    enum Field:UInt8 { case common = 3, country = 6, organization = 10, unit = 11 }
    /// Reads a distinguished name: a sequence of sets of pairs of an identifier (2.5.4.x) and a text.
    static func fields(_ bytes:[UInt8]) -> [Field:String] {
        var found:[Field:String] = [:]
        func walk(_ range:Range<Int>) {
            var at = range.lowerBound, field:Field?
            while at + 1 < range.upperBound {
                let tag = bytes[at]
                var size = Int(bytes[at + 1]), start = at + 2
                if size & 0x80 != 0 {
                    let count = size & 0x7f
                    guard (1...3).contains(count), start + count <= range.upperBound else { return }
                    size = bytes[start..<start + count].reduce(0) { $0 << 8 | Int($1) }
                    start += count
                }
                let end = start + size
                guard end <= range.upperBound else { return }
                switch tag {
                case 0x30,0x31: walk(start..<end)
                case 0x06: field = size == 3 && bytes[start] == 0x55 && bytes[start + 1] == 0x04 ? Field(rawValue:bytes[start + 2]) : nil
                default: if let field, found[field] == nil { found[field] = String(bytes:bytes[start..<end],encoding:tag == 0x1e ? .utf16BigEndian : .utf8) ?? "" }
                }
                at = end
            }
        }
        // The normalized form may come without its outer sequence.
        walk(0..<bytes.count)
        return found
    }
}
