import Foundation
import Network
import Observation
import Security
#if canImport(CoreTelephony) && os(iOS)
import CoreTelephony
#endif

/// The code that a phone needs to fetch one eSIM: the address of the server that has it and the number under which it lies
/// there (SGP.22, 4.1). It is only taken when it has that form.
struct SimCode:Equatable, Sendable {
    let server:String, match:String, confirm:Bool, text:String
    init?(_ raw:String) {
        var text = raw.trimmingCharacters(in:.whitespacesAndNewlines); if text.uppercased().hasPrefix("LPA:") { text = String(text.dropFirst(4)) }
        guard text.utf8.count <= 1024, !text.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return nil }
        let parts = text.split(separator:"$",omittingEmptySubsequences:false).map(String.init)
        guard (3...5).contains(parts.count), parts[0] == "1", parts[1].range(of:#"^(?=.{4,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$"#,options:.regularExpression) != nil, !parts[2].isEmpty, parts[2].range(of:"^[0-9A-Z-]{1,255}$",options:.regularExpression) != nil else { return nil }
        if parts.count == 5, parts[4] != "1" { return nil }
        if parts.count >= 4, !(parts[3].isEmpty && parts.count == 5) {
            guard parts[3].range(of:#"^[0-2](\.[0-9]+)+$"#,options:.regularExpression) != nil else { return nil }
        }
        server = parts[1]; match = parts[2]; confirm = parts.count == 5 && parts[4] == "1"; self.text = "LPA:" + text
    }
    init?(server:String,match:String,confirm:Bool) {
        guard !server.contains("$"), !match.contains("$") else { return nil }
        self.init("1$\(server)$\(match)" + (confirm ? "$$1" : ""))
    }
    /// Tie duplicate detection to this device without saving a reusable activation code in the book.
    func token(_ stations:StationHub) -> Data { MeshCode.hash(stations.me.rawRepresentation,Data(server.lowercased().utf8),Data(match.utf8)) }
    static func validConfirmation(_ value:String) -> Bool { value.utf8.count <= 16 && value.allSatisfy { $0.isASCII && $0.isNumber } }
    /// Apple's own page for this. It opens the installation of iOS.
    var link:URL? { var c = URLComponents(string:"https://esimsetup.apple.com/esim_qrcode_provisioning"); c?.queryItems = [.init(name:"carddata",value:text)]; return c?.url }
}
/// The number of the chip in a phone that eSIMs are put into. Its last two digits are a check.
enum SimChip { static func fine(_ eid:String) -> Bool { eid.count == 32 && eid.allSatisfy { $0.isASCII && $0.isNumber } && eid.reduce(0) { ($0 * 10 + $1.wholeNumberValue!) % 97 } == 1 } }

/// A private network whose eSIMs are given out from here.
struct SimNetwork:Codable, Identifiable, Sendable, Equatable {
    var id = UUID().uuidString, name = "", apn = ""
    /// The provisioning server that the operator of the network runs or rents. Phones only accept one that is certified by the
    /// GSMA; one in a laboratory works with test chips.
    var server = "", me = "", kind = ""
    /// A place inside the network that answers when the connection works.
    var service = "", port = 7474
    var lab = false, station:String?
}
/// One subscription: one device, one identity.
struct SimLine:Codable, Identifiable, Sendable, Equatable {
    enum State:String, Codable, Sendable { case ordered, ready, sent, installed, suspended, revoked }
    var id = UUID().uuidString
    let network:String
    var person:MeshPersonID?, name:String, eid = "", iccid = "", state = State.ordered, made = Date(), until:Date?, invite:String?
    /// What stands in for this one after a change of device.
    var next:String?, log:[Note] = [], token:Data?
    struct Note:Codable, Sendable, Equatable { let at:Date, what:String }
    init(network:String,person:MeshPersonID?,name:String,eid:String = "",state:State = .ordered,until:Date?,log:[Note] = []) { self.network = network; self.person = person; self.name = name; self.eid = eid; self.state = state; self.until = until; self.log = log }
    var over:Bool { until.map { $0 <= Date() } ?? false }
}

/// Asks a provisioning server for eSIMs over the interface that operators use (SGP.22, ES2+). Both sides show a certificate.
struct SimServer:Sendable {
    struct Refusal:Error { let text:String }
    let base:String, me:String
    /// The rules for certificates that hold in the whole app.
    typealias Judge = @Sendable (URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?)
    nonisolated(unsafe) static var judge:Judge = { _ in (.cancelAuthenticationChallenge,nil) }
    private let session:URLSession
    init(_ network:SimNetwork,identity:URLCredential?,pin:Data?) { base = network.server; me = network.me; let set = URLSessionConfiguration.ephemeral; set.timeoutIntervalForRequest = 25; set.httpCookieStorage = nil; session = URLSession(configuration:set,delegate:SimDoor(identity,pin,Self.judge),delegateQueue:nil) }
    private func ask(_ what:String,_ body:[String:Any]) async throws -> [String:Any] {
        guard let url = URL(string:base.hasSuffix("/") ? String(base.dropLast()) : base), url.scheme == "https", url.host() != nil else { throw Refusal(text:meshText("The address of the server must begin with https.")) }
        var request = URLRequest(url:url.appending(path:"gsma/rsp2/es2plus/" + what)); request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type"); request.setValue("gsma/rsp/v2.5.0",forHTTPHeaderField:"X-Admin-Protocol")
        request.httpBody = try JSONSerialization.data(withJSONObject:body.merging(["header":["functionRequesterIdentifier":me,"functionCallIdentifier":UUID().uuidString]]) { a,_ in a })
        let (data,back) = try await session.data(for:request)
        guard (back as? HTTPURLResponse)?.statusCode == 200, let said = try? JSONSerialization.jsonObject(with:data) as? [String:Any], let status = (said["header"] as? [String:Any])?["functionExecutionStatus"] as? [String:Any], let word = status["status"] as? String else { throw Refusal(text:meshText("The server gave no answer that can be used.")) }
        guard ["Executed-Success","Executed-WithWarning"].contains(word) else {
            let why = status["statusCodeData"] as? [String:Any]
            throw Refusal(text:meshText("The server refused: %@",(why?["message"] as? String).map { String($0.prefix(160)) } ?? [why?["subjectCode"],why?["reasonCode"]].compactMap { $0 as? String }.joined(separator:" ")))
        }
        return said
    }
    /// Sets one eSIM aside, for one chip when its number is known.
    func order(eid:String,kind:String) async throws -> String {
        var body:[String:Any] = [:]; if !eid.isEmpty { body["eid"] = eid }; if !kind.isEmpty { body["profileType"] = kind }
        guard let iccid = try await ask("downloadOrder",body)["iccid"] as? String, (18...20).contains(iccid.count), iccid.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw Refusal(text:meshText("The server gave no answer that can be used.")) }
        return iccid
    }
    /// Lets it be fetched, once, under a number that the server makes up.
    func confirm(iccid:String,eid:String,confirm:String) async throws -> SimCode {
        var body:[String:Any] = ["iccid":iccid,"releaseFlag":true]; if !eid.isEmpty { body["eid"] = eid }; if !confirm.isEmpty { body["confirmationCode"] = confirm }
        let said = try await ask("confirmOrder",body)
        guard let match = said["matchingId"] as? String, let code = SimCode(server:said["smdpAddress"] as? String ?? URL(string:base)?.host() ?? "",match:match,confirm:!confirm.isEmpty) else { throw Refusal(text:meshText("The server gave no answer that can be used.")) }
        return code
    }
    func cancel(iccid:String,eid:String,match:String,again:Bool) async throws { var body:[String:Any] = ["iccid":iccid,"finalProfileStatusIndicator":again ? "Available" : "Unavailable"]; if !eid.isEmpty { body["eid"] = eid }; if !match.isEmpty { body["matchingId"] = match }; _ = try await ask("cancelOrder",body) }
}
/// A server of this kind often has a certificate of its own circle. It is then trusted by that very certificate, which the
/// owner chose, and by nothing else.
private final class SimDoor:NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let identity:URLCredential?, pin:Data?, judge:SimServer.Judge
    init(_ identity:URLCredential?,_ pin:Data?,_ judge:@escaping SimServer.Judge) { self.identity = identity; self.pin = pin; self.judge = judge }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate { return identity.map { (.useCredential,$0) } ?? (.performDefaultHandling,nil) }
        if let pin, let trust = challenge.protectionSpace.serverTrust {
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first, SecCertificateCopyData(leaf) as Data == pin else { return (.cancelAuthenticationChallenge,nil) }
            return (.useCredential,URLCredential(trust:trust))
        }
        return await judge(challenge)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? { nil }
}

/// The books of the private networks that are run from here. The secrets lie in the keychain.
@MainActor @Observable final class SimDesk {
    private struct Book:Codable { var networks:[SimNetwork] = [], lines:[SimLine] = [] }
    private var book:Book { didSet { try? MeshCode.pack(book).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) } }
    var networks:[SimNetwork] { book.networks }
    var lines:[SimLine] { book.lines }
    @ObservationIgnored private let file:URL
    @ObservationIgnored private let vault:any MeshVault
    @ObservationIgnored let stations:StationHub
    @ObservationIgnored private var busy:Set<String> = []
    init(_ stations:StationHub,vault:any MeshVault,home:URL) {
        self.stations = stations; self.vault = vault; file = home.appending(path:"Stations").appending(path:"sims"); book = (try? Data(contentsOf:file)).flatMap { MeshCode.open(Book.self,$0) } ?? Book()
        stations.onStep = { [weak self] invite,step in self?.stepped(invite,step) }
    }
    func network(_ id:String) -> SimNetwork? { book.networks.first { $0.id == id } }
    func keep(_ one:SimNetwork) { if let at = book.networks.firstIndex(where:{ $0.id == one.id }) { book.networks[at] = one } else { book.networks.append(one) } }
    func remove(_ id:String) { for what in ["key","pin"] { vault.write("sim \(what) \(id)",nil) }; for one in book.lines where one.network == id { vault.write("sim code " + one.id,nil) }; book.lines.removeAll { $0.network == id }; book.networks.removeAll { $0.id == id } }

    // MARK: How the server knows this app

    func setIdentity(_ data:Data,_ password:String,_ id:String) throws { guard Self.credential(data,password) != nil else { throw MeshFault.refused }; vault.write("sim key " + id,MeshCode.pack([data,Data(password.utf8)])) }
    func setPin(_ data:Data?,_ id:String) -> Bool { guard let data else { vault.write("sim pin " + id,nil); return true }; let der = Self.der(data); guard SecCertificateCreateWithData(nil,der as CFData) != nil else { return false }; vault.write("sim pin " + id,der); return true }
    func hasIdentity(_ id:String) -> Bool { vault.read("sim key " + id) != nil }
    func hasPin(_ id:String) -> Bool { vault.read("sim pin " + id) != nil }
    private static func der(_ data:Data) -> Data { guard let text = String(data:data,encoding:.utf8), text.contains("-----BEGIN CERTIFICATE-----") else { return data }; return Data(base64Encoded:text.components(separatedBy:"-----BEGIN CERTIFICATE-----")[1].components(separatedBy:"-----END")[0],options:.ignoreUnknownCharacters) ?? data }
    private static func credential(_ data:Data,_ password:String) -> URLCredential? {
        var items:CFArray?; guard SecPKCS12Import(data as CFData,[kSecImportExportPassphrase as String:password,kSecImportToMemoryOnly as String:true] as CFDictionary,&items) == errSecSuccess, let raw = (items as? [[String:Any]])?.first?[kSecImportItemIdentity as String] else { return nil }
        return URLCredential(identity:raw as! SecIdentity,certificates:nil,persistence:.forSession)
    }
    private func server(_ network:SimNetwork) -> SimServer {
        let both = vault.read("sim key " + network.id).flatMap { MeshCode.open([Data].self,$0) }
        return SimServer(network,identity:both.flatMap { $0.count == 2 ? Self.credential($0[0],String(decoding:$0[1],as:UTF8.self)) : nil },pin:vault.read("sim pin " + network.id))
    }

    // MARK: Lines

    private func edit(_ id:String,_ note:String? = nil,_ change:(inout SimLine)->Void) { guard let at = book.lines.firstIndex(where:{ $0.id == id }) else { return }; var one = book.lines[at]; change(&one); if let note { one.log.append(.init(at:Date(),what:note)) }; book.lines[at] = one }
    func code(_ line:SimLine) -> (code:SimCode,confirm:String)? {
        guard let current = book.lines.first(where:{ $0.id == line.id }), !current.over, current.state == .ready || current.state == .sent else { return nil }
        if let id = current.invite, !stations.passes.contains(where:{ $0.id == id && $0.mine && $0.live }) { return nil }
        return stored(current)
    }
    private func duplicate(_ code:SimCode) -> Bool {
        let token = code.token(stations)
        return book.lines.contains { ($0.token ?? stored($0)?.code.token(stations)) == token }
    }
    private func saveCode(_ code:SimCode,_ confirm:String,_ id:String) -> Bool {
        let key = "sim code " + id, data = MeshCode.pack([code.text,confirm])
        vault.write(key,data)
        return vault.read(key) == data
    }
    private func stored(_ line:SimLine) -> (code:SimCode,confirm:String)? { guard let both = vault.read("sim code " + line.id).flatMap({ MeshCode.open([String].self,$0) }), both.count == 2, let code = SimCode(both[0]) else { return nil }; return (code,both[1]) }
    private func text(_ error:any Error) -> String { (error as? SimServer.Refusal)?.text ?? meshText("The server cannot be reached. Ordering an eSIM needs a connection to it; giving out one that is ready does not.") }
    /// Orders one eSIM at the server of the network. Nothing is written down as ready before the server has said so.
    func order(_ network:SimNetwork,name:String,person:MeshPersonID?,eid:String,confirm:String,until:Date?,id:String = UUID().uuidString) async -> String? {
        guard eid.isEmpty || SimChip.fine(eid) else { return meshText("This is not a valid EID. It has 32 digits.") }
        guard until.map({ $0 > Date() }) ?? true else { return meshText("The last day has passed already.") }
        guard self.network(network.id) == network, SimCode.validConfirmation(confirm), !book.lines.contains(where:{ $0.id == id }), busy.insert(id).inserted else { return meshText("That did not work. Try again.") }
        defer { busy.remove(id) }
        var line = SimLine(network:network.id,person:person,name:name,eid:eid,until:until)
        line.id = id
        let server = server(network)
        do {
            line.iccid = try await server.order(eid:eid,kind:network.kind)
            guard self.network(network.id) == network, !book.lines.contains(where:{ $0.iccid == line.iccid && $0.state != .revoked }) else { return meshText("The server gave no answer that can be used.") }
            line.log = [.init(at:Date(),what:"ordered")]; book.lines.append(line)
            let code = try await server.confirm(iccid:line.iccid,eid:eid,confirm:confirm)
            guard self.network(network.id) == network, book.lines.contains(line), !duplicate(code), saveCode(code,confirm,line.id) else { return meshText("The server gave no answer that can be used.") }
            edit(line.id,"ready") { $0.state = .ready; $0.token = code.token(stations) }
            return nil
        } catch { return text(error) }
    }
    /// A code that the operator handed over in some other way.
    func add(_ network:SimNetwork,name:String,person:MeshPersonID?,code raw:String,confirm:String,until:Date?,id:String = UUID().uuidString) -> String? {
        guard self.network(network.id) == network, !book.lines.contains(where:{ $0.id == id }) else { return meshText("Add your private network first.") }
        guard until.map({ $0 > Date() }) ?? true else { return meshText("The last day has passed already.") }
        guard let code = SimCode(raw), SimCode.validConfirmation(confirm) else { return meshText("This is not an activation code. It begins with LPA:1$ and names a server.") }
        guard !duplicate(code) else { return meshText("This code is in use already. Every device needs one of its own.") }
        var line = SimLine(network:network.id,person:person,name:name,state:.ready,until:until,log:[.init(at:Date(),what:"imported")])
        line.id = id; line.token = code.token(stations)
        guard saveCode(code,confirm,line.id) else { return meshText("That did not work. Try again.") }
        book.lines.append(line)
        return nil
    }
    func send(_ id:String) async -> String? {
        guard let line = book.lines.first(where:{ $0.id == id }), !line.over, line.state == .ready, let network = network(line.network),
              let person = line.person, let (code,confirm) = code(line) else { return meshText("Choose a person and a station first.") }
        let owned = stations.stations.filter { $0.role == .owner }
        let station = network.station.map { id in owned.first { $0.id == id } } ?? (owned.count == 1 ? owned.first : nil)
        guard let card = station?.card, busy.insert(id).inserted else { return meshText("Choose a person and a station first.") }
        defer { busy.remove(id) }
        let service = network.service.isEmpty ? "" : network.service + ":\(network.port)"
        guard service.isEmpty || SimEye.endpoint(service) != nil else { return meshText("Check the service address and port.") }
        let invite = UUID().uuidString
        if let trouble = await stations.invite(card,.sim(network:network.name,code:code.text,confirm:confirm,service:service),to:person,days:line.until == nil ? 14 : 30,until:line.until,id:invite) { return trouble }
        guard let pass = stations.passes.first(where:{ $0.id == invite }) else { return meshText("Taken back") }
        guard book.lines.contains(line), pass.live else { await stations.revoke(pass); return meshText("Taken back") }
        edit(id,"sent") { $0.state = .sent; $0.invite = invite }
        if pass.marks[StationStep.installed.rawValue] != nil { stepped(invite,.installed) }
        return nil
    }
    private func stepped(_ invite:String,_ step:StationStep) {
        guard step == .installed, let line = book.lines.first(where:{ $0.invite == invite }), !line.over, line.state == .sent else { return }
        edit(line.id,"installed") { $0.state = .installed }
        vault.write("sim code " + line.id,nil)
    }
    /// Before it was fetched, the server takes the eSIM back. Afterwards only the network itself can shut it out.
    func revoke(_ id:String,again:Bool = false) async -> String? {
        guard busy.insert(id).inserted else { return meshText("That did not work. Try again.") }
        defer { busy.remove(id) }
        return await end(id,again:again)
    }
    private func end(_ id:String,again:Bool = false) async -> String? {
        guard let line = book.lines.first(where:{ $0.id == id }), line.state != .revoked, let network = network(line.network) else { return nil }
        if !line.iccid.isEmpty, line.state != .installed, line.state != .suspended {
            do { try await server(network).cancel(iccid:line.iccid,eid:line.eid,match:stored(line)?.code.match ?? "",again:again) }
            catch { return text(error) }
        }
        vault.write("sim code " + id,nil); edit(id,"revoked") { $0.state = .revoked }
        if let invite = line.invite, let pass = stations.passes.first(where:{ $0.id == invite }) { await stations.revoke(pass) }
        return nil
    }
    /// Notes it here. Only the core of the network can shut out an eSIM that is installed, and the page says so.
    func suspend(_ id:String,_ on:Bool) {
        guard !busy.contains(id), let line = book.lines.first(where:{ $0.id == id }), !line.over, line.state == (on ? .installed : .suspended) else { return }
        edit(id,on ? "suspended" : "resumed") { $0.state = on ? .suspended : .installed }
    }
    func installed(_ id:String) {
        guard !busy.contains(id), let line = book.lines.first(where:{ $0.id == id }), code(line) != nil else { return }
        edit(id,"installed") { $0.state = .installed }; vault.write("sim code " + id,nil)
    }
    func renew(_ id:String,_ until:Date?) {
        guard !busy.contains(id), let line = book.lines.first(where:{ $0.id == id }), line.state != .revoked, until.map({ $0 > Date() }) ?? true else { return }
        edit(id,"renewed") { $0.until = until }
    }
    /// To another device: the old line ends first, then a new one begins. Nothing secret is ever moved from phone to phone.
    func move(_ id:String,to eid:String,confirm:String) async -> String? {
        guard let line = book.lines.first(where:{ $0.id == id }), !line.over, line.next == nil, let network = network(line.network), busy.insert(id).inserted else { return meshText("That did not work. Try again.") }
        defer { busy.remove(id) }
        guard line.person.map({ stations.mesh.people[$0]?.trust == .verified }) ?? false else { return meshText("Compare the safety numbers with this person first. Whoever gets the new eSIM must be the one who had the old one.") }
        guard SimChip.fine(eid) else { return meshText("This is not a valid EID. It has 32 digits.") }
        guard let url = URL(string:network.server), url.scheme == "https", url.host() != nil, SimCode.validConfirmation(confirm) else { return meshText("The address of the server must begin with https.") }
        if let trouble = await end(id) { return trouble }
        let new = UUID().uuidString
        let trouble = await order(network,name:line.name,person:line.person,eid:eid,confirm:confirm,until:line.until,id:new)
        if book.lines.contains(where:{ $0.id == new }) { edit(id) { $0.next = new } }
        return trouble
    }
    func erase(_ id:String) { vault.write("sim code " + id,nil); book.lines.removeAll { $0.id == id } }
}

/// iOS does not identify the particular eSIM used by a cellular connection to an ordinary app.
enum SimEye {
    #if os(iOS)
    static var able:Bool { CTCellularPlanProvisioning().supportsEmbeddedSIM }
    #else
    static let able = false
    #endif
    static func endpoint(_ address:String) -> (host:String,port:UInt16)? {
        guard address.utf8.count <= 260, let colon = address.lastIndex(of:":"), let port = UInt16(address[address.index(after:colon)...]), port > 0 else { return nil }
        let raw = String(address[..<colon])
        let host = raw.hasPrefix("[") && raw.hasSuffix("]") ? String(raw.dropFirst().dropLast()) : raw
        guard IPv6Address(host) != nil || host.range(of:#"^(?=.{1,253}\z)[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z"#,options:.regularExpression) != nil else { return nil }
        return (host,port)
    }
    /// Goes over the cellular network and nowhere else. With the key of a station it must prove itself; otherwise it only
    /// shows that something answers there.
    static func reaches(_ host:String,_ port:UInt16,key:Data?) async -> Bool {
        let wire = StationWire(host,port,over:.cellular); defer { wire.close() }
        guard (try? await wire.start()) != nil else { return false }
        guard let key else { return true }
        let line = StationLine(wire); defer { Task { await line.close() } }
        return (try? await line.open(key)) != nil
    }
}
