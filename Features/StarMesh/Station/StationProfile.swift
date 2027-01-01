import CryptoKit
import Foundation
import Security

/// A configuration profile for a station. It can hold three things and no others: the Wi-Fi of the station, the access point
/// of a private network, and what that network is called. There is no way to put a certificate, a VPN or a device
/// management into it, and one that holds such a thing is not opened here.
struct StationProfile:Equatable, Sendable {
    struct Wifi:Equatable, Sendable, Codable { var name:String, pass:String, auto = true }
    struct Cellular:Equatable, Sendable, Codable { var apn:String, user = "", pass = "", six = false }
    /// Tells iOS that a SIM belongs to a private network. It does not stand in for the SIM.
    struct Private:Equatable, Sendable, Codable { var name:String, prefer = false, alone = false, latitude:Double? = nil, longitude:Double? = nil, radius = 500.0 }
    var card:StationCard, version = 1, wifi:Wifi? = nil, cellular:Cellular? = nil, net:Private? = nil, until:Date? = nil
    static let kinds = ["com.apple.wifi.managed","com.apple.cellular","com.apple.cellularprivatenetwork.managed"]
    var name:String { card.name.isEmpty ? "StarMesh Station" : card.name }
    var identifier:String { "starmesh.station." + card.id }
    var fault:String? {
        if wifi == nil, cellular == nil, net == nil { return meshText("Choose what the profile should contain.") }
        if let wifi, wifi.name.isEmpty || wifi.name.utf8.count > 32 || !(8...63).contains(wifi.pass.utf8.count) { return meshText("The Wi-Fi needs its name and a password of 8 to 63 characters.") }
        if let cellular, cellular.apn.range(of:#"^[A-Za-z0-9]([A-Za-z0-9.-]{0,98}[A-Za-z0-9])?$"#,options:.regularExpression) == nil { return meshText("This is not the name of an access point.") }
        if let net, net.name.isEmpty { return meshText("The private network needs a name.") }
        if let net, let a = net.latitude, let o = net.longitude, !(-90...90).contains(a) || !(-180...180).contains(o) || !(100...6500).contains(net.radius) { return meshText("The place of the private network is not valid.") }
        if let until, until < Date() { return meshText("The last day has passed already.") }
        return nil
    }
    /// The file as iOS reads it, not signed.
    func plist() throws -> Data {
        func part(_ kind:String,_ title:String,_ more:[String:Any]) -> [String:Any] {
            ["PayloadType":kind,"PayloadVersion":1,"PayloadIdentifier":identifier + "." + (kind.split(separator:".").dropLast(kind.hasSuffix("managed") ? 1 : 0).last.map(String.init) ?? kind),"PayloadUUID":UUID().uuidString,"PayloadDisplayName":title].merging(more) { $1 }
        }
        var parts:[[String:Any]] = []
        if let wifi { parts.append(part(Self.kinds[0],"Wi-Fi",["SSID_STR":wifi.name,"Password":wifi.pass,"EncryptionType":"WPA2","AutoJoin":wifi.auto,"HIDDEN_NETWORK":false,"ProxyType":"None"])) }
        if let cellular {
            var apn:[String:Any] = ["Name":cellular.apn,"AllowedProtocolMask":cellular.six ? 3 : 1]
            if !cellular.user.isEmpty { apn["AuthenticationType"] = "CHAP"; apn["Username"] = cellular.user; apn["Password"] = cellular.pass }
            var attach = apn; attach.removeValue(forKey:"DefaultProtocolMask"); parts.append(part(Self.kinds[1],"Cellular",["APNs":[apn],"AttachAPN":attach]))
        }
        if let net {
            var more:[String:Any] = ["DataSetName":net.name,"VersionNumber":String(version),"CellularDataPreferred":net.prefer,"EnableNRStandalone":net.alone]
            if let a = net.latitude, let o = net.longitude { more["Geofences"] = [["Latitude":a,"Longitude":o,"Radius":net.radius,"GeofenceId":card.id] as [String:Any]] }
            parts.append(part(Self.kinds[2],"Private network",more))
        }
        var all:[String:Any] = ["PayloadType":"Configuration","PayloadVersion":1,"PayloadIdentifier":identifier,"PayloadUUID":UUID().uuidString,"PayloadDisplayName":name,"PayloadOrganization":card.owner.isEmpty ? "StarMesh" : card.owner,
            "PayloadDescription":"StarMesh Station \(name), version \(version). Station key \(card.print). Remove it in Settings, General, VPN & Device Management.","PayloadRemovalDisallowed":false,"PayloadContent":parts]
        if let until { all["RemovalDate"] = until }
        return try PropertyListSerialization.data(fromPropertyList:all,format:.xml,options:0)
    }

    // MARK: Reading one, before anything is installed

    struct Seen:Equatable, Sendable {
        struct Line:Equatable, Sendable, Identifiable { let title:String, value:String; var secret = false; var id:String { title + value } }
        let name:String, owner:String, identifier:String, text:String, until:Date?, parts:[(kind:String,lines:[Line])], signer:String?, whole:Bool
        static func == (a:Seen,b:Seen) -> Bool { a.identifier == b.identifier && a.text == b.text && a.signer == b.signer }
        /// The version stands in the words, because iOS asks for a 1 in its own field.
        var version:Int { Int(text.firstMatch(of:#/version (\d+)/#).map { String($0.1) } ?? "") ?? 1 }
        /// The key of the station that the profile speaks of.
        var station:String? { identifier.hasPrefix("starmesh.station.") ? String(identifier.dropFirst(17)) : nil }
    }
    /// Shows everything that is in a profile. Nil when it holds anything besides the three things that a station needs.
    static func read(_ data:Data) -> Seen? {
        let signed = StationSeal.open(data); if data.first == 0x30, signed == nil { return nil }
        guard let all = try? PropertyListSerialization.propertyList(from:signed?.inside ?? data,format:nil) as? [String:Any], all["PayloadType"] as? String == "Configuration", let parts = all["PayloadContent"] as? [[String:Any]], !parts.isEmpty, parts.count <= 3,
              all["PayloadRemovalDisallowed"] as? Bool != true, all["EncryptedPayloadContent"] == nil else { return nil }
        let known:Set<String> = ["PayloadType","PayloadVersion","PayloadIdentifier","PayloadUUID","PayloadDisplayName","PayloadOrganization","PayloadDescription","PayloadRemovalDisallowed","PayloadContent","RemovalDate"]
        guard known.isSuperset(of:all.keys) else { return nil }
        let quiet:Set<String> = ["PayloadType","PayloadVersion","PayloadIdentifier","PayloadUUID","PayloadDisplayName"]
        // Keys that would lead traffic elsewhere or trust someone are refused by their absence from this list.
        let allowed:[String:Set<String>] = [kinds[0]:["SSID_STR","Password","EncryptionType","AutoJoin","HIDDEN_NETWORK","ProxyType"],kinds[1]:["APNs","AttachAPN"],kinds[2]:["DataSetName","VersionNumber","CellularDataPreferred","EnableNRStandalone","Geofences"]]
        let point:Set<String> = ["Name","AllowedProtocolMask","AuthenticationType","Username","Password"]
        var out:[(String,[Seen.Line])] = []
        for one in parts {
            guard let kind = one["PayloadType"] as? String, let fine = allowed[kind], fine.union(quiet).isSuperset(of:one.keys), !out.contains(where:{ $0.0 == kind }) else { return nil }
            var lines:[Seen.Line] = []
            switch kind {
            case kinds[0]:
                guard one["ProxyType"] as? String ?? "None" == "None", let name = one["SSID_STR"] as? String else { return nil }
                lines = [.init(title:meshText("Network"),value:name),.init(title:meshText("Password"),value:one["Password"] as? String ?? "",secret:true),.init(title:meshText("Joins by itself"),value:one["AutoJoin"] as? Bool == false ? meshText("No") : meshText("Yes"))]
            case kinds[1]:
                let apns = (one["APNs"] as? [[String:Any]] ?? []) + ((one["AttachAPN"] as? [String:Any]).map { [$0] } ?? [])
                guard !apns.isEmpty, apns.allSatisfy({ point.isSuperset(of:$0.keys) }), let first = apns.first, let name = first["Name"] as? String, apns.allSatisfy({ $0["Name"] as? String == name }) else { return nil }
                lines = [.init(title:meshText("Access point"),value:name)]; if let user = first["Username"] as? String { lines += [.init(title:meshText("User"),value:user),.init(title:meshText("Password"),value:first["Password"] as? String ?? "",secret:true)] }
            default:
                lines = [.init(title:meshText("Private network"),value:one["DataSetName"] as? String ?? ""),.init(title:meshText("Preferred over Wi-Fi"),value:one["CellularDataPreferred"] as? Bool == true ? meshText("Yes") : meshText("No"))]
                for place in one["Geofences"] as? [[String:Any]] ?? [] { lines.append(.init(title:meshText("Place"),value:String(format:"%.4f, %.4f, %.0f m",place["Latitude"] as? Double ?? 0,place["Longitude"] as? Double ?? 0,place["Radius"] as? Double ?? 0))) }
            }
            out.append((kind,lines))
        }
        return Seen(name:all["PayloadDisplayName"] as? String ?? "",owner:all["PayloadOrganization"] as? String ?? "",identifier:all["PayloadIdentifier"] as? String ?? "",text:all["PayloadDescription"] as? String ?? "",until:all["RemovalDate"] as? Date,parts:out,signer:signed?.name,whole:signed != nil)
    }

    // MARK: Small enough for a code

    /// Profiles go into a code squeezed. Nil when it would have too many dots to be read.
    static func code(_ data:Data) -> String? { guard let small = try? (data as NSData).compressed(using:.zlib) as Data else { return nil }; let text = "STARMESH-PROFILE:" + small.base64EncodedString(); return text.utf8.count <= 2300 ? text : nil }
    static func read(code:String) -> Data? { guard code.hasPrefix("STARMESH-PROFILE:"), let small = Data(base64Encoded:String(code.dropFirst(17))), small.count < 4000, let data = try? (small as NSData).decompressed(using:.zlib) as Data, data.count < 200_000 else { return nil }; return data }
    /// The code that the camera of every phone understands: it joins the Wi-Fi without any profile.
    static func wifiCode(_ wifi:Wifi) -> String { func safe(_ s:String) -> String { s.reduce(into:"") { if #"\;,:""#.contains($1) { $0 += "\\" }; $0.append($1) } }; return "WIFI:T:WPA;S:\(safe(wifi.name));P:\(safe(wifi.pass));;" }
}

/// Signs a profile (CMS, RFC 5652). With a certificate from an authority that iOS trusts it says who made it. With the key
/// of this device it only shows that nothing was changed since, and iOS calls it "Not Verified".
enum StationSeal {
    struct Signer:@unchecked Sendable { let certificates:[Data], name:String, sign:(Data) throws -> Data, rsa:Bool }
    // The few parts of DER that are needed.
    static func der(_ tag:UInt8,_ parts:Data...) -> Data { der(tag,parts.reduce(Data(),+)) }
    static func der(_ tag:UInt8,_ body:Data) -> Data {
        let n = body.count; if n < 128 { return Data([tag,UInt8(n)]) + body }
        let size = withUnsafeBytes(of:UInt32(n).bigEndian) { Data($0) }.drop { $0 == 0 }; return Data([tag,0x80 | UInt8(size.count)]) + size + body
    }
    private static func number(_ d:Data) -> Data { let short = Data(d.drop { $0 == 0 }); return der(2,(short.isEmpty || short[0] > 127 ? Data([0]) : Data()) + short) }
    private static func oid(_ hex:String) -> Data { der(6,Data(hex:hex)!) }
    private static let data = oid("2a864886f70d010701"), signed = oid("2a864886f70d010702"), kindOf = oid("2a864886f70d010903"), digest = oid("2a864886f70d010904"), time = oid("2a864886f70d010905"), ecdsa = der(0x30,oid("2a8648ce3d040302")), rsa = der(0x30,oid("2a864886f70d01010b"),Data([5,0])), sha = der(0x30,oid("608648016503040201"))
    private static func stamp(_ date:Date) -> Data { let f = DateFormatter(); f.locale = Locale(identifier:"en_US_POSIX"); f.timeZone = .gmt; f.dateFormat = "yyMMddHHmmss'Z'"; return der(0x17,Data(f.string(from:date).utf8)) }

    static func close(_ inside:Data,_ by:Signer,_ now:Date = Date()) throws -> Data {
        guard let first = by.certificates.first, let id = issuer(first) else { throw MeshFault.broken }
        let words = [der(0x30,kindOf,der(0x31,data)),der(0x30,time,der(0x31,stamp(now))),der(0x30,digest,der(0x31,der(4,Data(SHA256.hash(data:inside)))))].sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(),+)
        let sign = try by.sign(der(0x31,words)), info = der(0x30,der(2,Data([1])),id,sha,der(0xa0,words),by.rsa ? der(0x30,oid("2a864886f70d010101"),Data([5,0])) : ecdsa,der(4,sign))
        let body = der(0x30,der(2,Data([1])),der(0x31,sha),der(0x30,data,der(0xa0,der(4,inside))),der(0xa0,by.certificates.reduce(Data(),+)),der(0x31,info))
        return der(0x30,signed,der(0xa0,body))
    }
    /// A certificate that this device makes for itself. It goes along in the signature and is never installed.
    static func own(_ key:P256.Signing.PrivateKey,_ name:String,_ now:Date = Date()) throws -> Signer {
        let who = der(0x30,der(0x31,der(0x30,oid("550403"),der(0x0c,Data(StationLine.short(name.isEmpty ? "StarMesh" : name,60).utf8)))))
        let open = der(0x30,der(0x30,oid("2a8648ce3d0201"),oid("2a8648ce3d030107")),der(3,Data([0]) + key.publicKey.x963Representation))
        let body = der(0x30,der(0xa0,der(2,Data([2]))),number(MeshCode.hash(Data("starmesh signer".utf8),key.publicKey.rawRepresentation).prefix(16)),ecdsa,who,der(0x30,stamp(now - 86_400),stamp(now + 3 * 365 * 86_400)),who,open)
        let made = der(0x30,body,ecdsa,der(3,Data([0]) + (try key.signature(for:body)).derRepresentation))
        return Signer(certificates:[made],name:name,sign:{ try key.signature(for:$0).derRepresentation },rsa:false)
    }
    /// A certificate of the person's own, from a file with its key.
    static func file(_ data:Data,_ password:String) throws -> Signer {
        var items:CFArray?; guard SecPKCS12Import(data as CFData,[kSecImportExportPassphrase as String:password,kSecImportToMemoryOnly as String:true] as CFDictionary,&items) == errSecSuccess, let one = (items as? [[String:Any]])?.first, let raw = one[kSecImportItemIdentity as String] else { throw MeshFault.refused }
        let identity = raw as! SecIdentity; var key:SecKey?, leaf:SecCertificate?; SecIdentityCopyPrivateKey(identity,&key); SecIdentityCopyCertificate(identity,&leaf)
        guard let key, let leaf else { throw MeshFault.refused }
        let chain = (one[kSecImportItemCertChain as String] as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }, mine = SecCertificateCopyData(leaf) as Data, rsa = (SecKeyCopyAttributes(key) as? [String:Any])?[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String
        return Signer(certificates:[mine] + chain.filter { $0 != mine },name:SecCertificateCopySubjectSummary(leaf) as String? ?? "",sign:{ data in
            var error:Unmanaged<CFError>?; guard let made = SecKeyCreateSignature(key,rsa ? .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256,data as CFData,&error) else { throw MeshFault.refused }; return made as Data
        },rsa:rsa)
    }

    // MARK: Opening

    private struct Node { let tag:UInt8, body:Data, whole:Data }
    private static func nodes(_ data:Data) -> [Node]? {
        var out:[Node] = [], at = data.startIndex
        while at < data.endIndex {
            let start = at, tag = data[at]; at += 1; guard at < data.endIndex else { return nil }
            var size = Int(data[at]); at += 1
            if size > 127 { let many = size & 127; guard (1...4).contains(many), data.endIndex - at >= many else { return nil }; size = data[at..<at + many].reduce(0) { $0 << 8 | Int($1) }; at += many }
            guard data.endIndex - at >= size, out.count < 4000 else { return nil }
            out.append(Node(tag:tag,body:data[at..<at + size],whole:Data(data[start..<at + size]))); at += size
        }
        return out
    }
    private static func body(_ certificate:Data) -> [Node]? { nodes(certificate)?.first.flatMap { nodes($0.body)?.first }.flatMap { nodes($0.body) } }
    /// Issuer and serial number, which is how a signature names its certificate.
    private static func issuer(_ certificate:Data) -> Data? { guard let all = body(certificate) else { return nil }; let at = all.first?.tag == 0xa0 ? 1 : 0; guard all.count > at + 2 else { return nil }; return der(0x30,all[at + 2].whole,all[at].whole) }
    /// What is inside, when the signature holds for the certificate that came along. Who that is, iOS judges when installing.
    static func open(_ sealed:Data) -> (inside:Data,name:String)? {
        guard sealed.first == 0x30, let top = nodes(sealed)?.first.flatMap({ nodes($0.body) }), top.count == 2, top[0].whole == signed, let all = nodes(top[1].body)?.first.flatMap({ nodes($0.body) }), all.count >= 5,
              let content = nodes(all[2].body), content.count == 2, let inside = nodes(content[1].body)?.first, inside.tag == 4, let certificates = all.first(where:{ $0.tag == 0xa0 }).flatMap({ nodes($0.body) }), let info = all.last.flatMap({ nodes($0.body) })?.first.flatMap({ nodes($0.body) }), info.count >= 6 else { return nil }
        let words = info[3]; guard words.tag == 0xa0, let list = nodes(words.body) else { return nil }
        let sum = list.compactMap { nodes($0.body) }.first { $0.first?.whole == digest }?.last.flatMap { nodes($0.body)?.first?.body }
        guard sum.map({ Data($0) }) == Data(SHA256.hash(data:Data(inside.body))), let mine = certificates.first(where:{ issuer($0.whole) == info[1].whole }), let certificate = SecCertificateCreateWithData(nil,mine.whole as CFData), let key = SecCertificateCopyKey(certificate) else { return nil }
        let rsa = (SecKeyCopyAttributes(key) as? [String:Any])?[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String
        guard SecKeyVerifySignature(key,rsa ? .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256,der(0x31,Data(words.body)) as CFData,Data(info[5].body) as CFData,nil) else { return nil }
        return (Data(inside.body),SecCertificateCopySubjectSummary(certificate) as String? ?? "")
    }
}
