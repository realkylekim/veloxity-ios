import CryptoKit
import Foundation

/// A model, a library or a file, cut into pieces that each have a name of their own. Two devices that hold the same bytes
/// make the same parcel, so both can serve someone who wants it.
struct MeshParcel:Codable,Equatable,Sendable,Identifiable {
    enum Kind:String,Codable,CaseIterable,Sendable { case model, vision, lora, embedding, voice, library, file }
    struct File:Codable,Equatable,Sendable {
        let name:String, bytes:Int64, sum:Data
        /// Thirty-two bytes for every piece.
        let pieces:Data
    }
    var kind:Kind
    var title:String, version = "", license = "", source = "", about = ""
    var details:[String:String] = [:]
    let size:Int
    let files:[File]
    /// Who vouches for the words above. The bytes prove themselves.
    var signer:MeshCard?
    var proof:MeshProof?

    /// The name of the content alone, whoever shares it.
    var id:String { MeshCode.hash(Data("starmesh parcel 1".utf8),Data("\(size)".utf8),files.reduce(Data()) { $0 + MeshCode.hash(Data($1.name.utf8),Data("\($1.bytes)".utf8),$1.sum,$1.pieces) }).hex }
    var bytes:Int64 { files.reduce(0) { $0 + $1.bytes } }
    var count:Int { files.reduce(0) { $0 + $1.pieces.count / 32 } }

    struct Place:Sendable { let file:Int, at:Int64, length:Int, sum:Data }
    func place(_ piece:Int) -> Place? {
        var left = piece
        for (index,file) in files.enumerated() {
            let many = file.pieces.count / 32
            if left < many, left >= 0 {
                let at = Int64(left) * Int64(size)
                return Place(file:index,at:at,length:Int(min(Int64(size),file.bytes - at)),sum:Data(file.pieces[file.pieces.startIndex + left * 32 ..< file.pieces.startIndex + left * 32 + 32]))
            }
            left -= many
        }
        return nil
    }
    private var words:Data { MeshCode.hash(Data(id.utf8),Data(kind.rawValue.utf8),Data(title.utf8),Data(version.utf8),Data(license.utf8),Data(source.utf8),Data(about.utf8),Data(details.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator:"\n").utf8)) }
    mutating func sign(_ keys:MeshKeys,_ name:String) { signer = keys.card(name); proof = try? keys.me.prove(words + Data(signer!.name.utf8)) }
    /// Nothing about a parcel from elsewhere is taken for granted.
    var sound:Bool {
        guard !files.isEmpty, files.count <= 256, size >= 65_536, size <= 64 << 20, title.count <= 200, license.count <= 80, details.count <= 24, bytes > 0,
              files.allSatisfy({ file in !file.name.isEmpty && file.name.count <= 200 && !file.name.contains("/") && !file.name.hasPrefix(".") && file.sum.count == 32 && file.bytes >= 0 && file.bytes < 1 << 40 &&
                  file.pieces.count == Int((file.bytes + Int64(size) - 1) / Int64(size)) * 32 }) else { return false }
        guard let signer else { return false }
        return proof?.holds(signer.key,words + Data(signer.name.utf8)) == true
    }
    /// Larger things get larger pieces, so that the list of them stays small.
    static func size(for bytes:Int64) -> Int { var size = 1 << 20; while bytes / Int64(size) > 4096, size < 64 << 20 { size *= 2 }; return size }

    /// Reads the files once and makes the parcel.
    static func make(_ urls:[(name:String,url:URL)],kind:Kind,title:String,progress:@Sendable (Double)->Void = { _ in }) throws -> MeshParcel {
        let sizes = try urls.map { Int64(try $0.url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) }
        let all = sizes.reduce(0,+), size = Self.size(for:sizes.max() ?? 0)
        var done:Int64 = 0
        let files = try zip(urls,sizes).map { one,bytes in
            let file = try FileHandle(forReadingFrom:one.url); defer { try? file.close() }
            var whole = SHA256(), pieces = Data()
            while true {
                try Task.checkCancellation()
                var piece = SHA256(), got = 0
                while got < size {
                    let part = try autoreleasepool { try file.read(upToCount:min(1 << 20,size - got)) } ?? Data()
                    if part.isEmpty { break }
                    whole.update(data:part); piece.update(data:part); got += part.count
                }
                guard got > 0 else { break }
                pieces.append(contentsOf:piece.finalize()); done += Int64(got)
                progress(Double(done) / Double(max(1,all)))
                if got < size { break }
            }
            return File(name:one.name,bytes:bytes,sum:Data(whole.finalize()),pieces:pieces)
        }
        return MeshParcel(kind:kind,title:title,size:size,files:files)
    }
}

/// Which pieces are there.
struct MeshBits:Codable,Equatable,Sendable {
    private(set) var data:Data
    let count:Int
    init(_ count:Int,full:Bool = false) {
        self.count = count
        data = Data(repeating:full ? 255 : 0,count:(count + 7) / 8)
        if full, count % 8 != 0 { data[data.count - 1] = UInt8((1 << (count % 8)) - 1) }
    }
    init?(_ data:Data,_ count:Int) { guard data.count == (count + 7) / 8 else { return nil }; self.data = Data(data); self.count = count }
    subscript(_ at:Int) -> Bool {
        get { at >= 0 && at < count && data[at / 8] & (1 << (at % 8)) != 0 }
        set { guard at >= 0, at < count else { return }; if newValue { data[at / 8] |= 1 << (at % 8) } else { data[at / 8] &= ~(1 << (at % 8)) } }
    }
    var many:Int { data.reduce(0) { $0 + $1.nonzeroBitCount } }
    var full:Bool { many == count }
}

/// One line on someone's shelf.
struct MeshOffer:Codable,Equatable,Sendable,Identifiable {
    let id:String, kind:MeshParcel.Kind, title:String, version:String, license:String, source:String, bytes:Int64
    let details:[String:String], signer:MeshCard?
    /// How much of it that device holds.
    var part:Double
    init(_ parcel:MeshParcel,part:Double) { id = parcel.id; kind = parcel.kind; title = parcel.title; version = parcel.version; license = parcel.license; source = parcel.source; bytes = parcel.bytes; details = parcel.details; signer = parcel.signer; self.part = part }
}

/// Licences that let anyone pass a copy on.
enum MeshLicense {
    private static let open:Set<String> = ["apache-2.0","apache 2.0","mit","bsd-2-clause","bsd-3-clause","isc","zlib","unlicense","cc0-1.0","cc0","public domain","cc-by-3.0","cc-by-4.0","cc-by-sa-3.0","cc-by-sa-4.0","gfdl-1.3","gpl-3.0","lgpl-3.0","agpl-3.0","mpl-2.0","odc-by","odbl-1.0","openrail","bigscience-openrail-m"]
    static func free(_ name:String) -> Bool {
        let plain = name.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        guard !plain.isEmpty else { return false }
        if open.contains(plain) { return true }
        // Libraries write their licence in many ways.
        let bare = plain.replacing("_",with:"-").replacing(" ",with:"-")
        if open.contains(bare) { return true }
        if bare.contains("-nc") || bare.contains("noncommercial") || bare.contains("-nd") || bare.contains("noderiv") { return false }
        return bare.hasPrefix("cc-by") || bare.hasPrefix("creativecommons.org/licenses/by") || bare.contains("creative-commons-attribution") || bare.contains("creativecommons.org/licenses/by") || bare.contains("creativecommons.org/publicdomain")
    }
}
