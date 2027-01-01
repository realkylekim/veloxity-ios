import CryptoKit
import Foundation
import Security
import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

/// What a station says and gives, without a line to one.
@MainActor final class StationTests:XCTestCase {
    #if os(iOS)
    func testOfflineKitCanBeShared() async throws {
        let shared = await StationKit.pack()
        let file = try XCTUnwrap(shared)
        let bytes = try Data(contentsOf:file)
        XCTAssertEqual(Array(bytes.prefix(4)),[0x50,0x4b,0x03,0x04])
        // Check the ZIP directory too, not only the source bundle.
        for name in ["tool/station.py","README.md","build/starmesh-station-esp32s31-"] {
            XCTAssertNotNil(bytes.range(of:Data(name.utf8)),name)
        }
    }
    @MainActor
    func testOfflineKitIncludesEverySupportedBoard() throws {
        let folder = try XCTUnwrap(StationKit.folder)
        for file in ["tool/station.py", "firmware/CMakeLists.txt", "README.md"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath:folder.appending(path:file).path),file)
        }
        for chip in ["esp32","esp32c3","esp32c6","esp32s3","esp32s31"] {
            let image = try XCTUnwrap(StationKit.firmware(chip),chip)
            XCTAssertEqual(image.chip,chip)
            XCTAssertFalse(image.app.isEmpty)
        }
    }
    #endif

    private var card:StationCard { StationCard(key:P256.Signing.PrivateKey().publicKey.x963Representation,name:"Harbour",owner:"Mina") }
    private var profile:StationProfile { StationProfile(card:card,version:3,wifi:.init(name:"Harbour;1",pass:"correct horse"),cellular:.init(apn:"harbour.private"),net:.init(name:"Harbour LTE",latitude:25.03,longitude:121.56),until:Date() + 86_400) }

    func testAProfileHoldsWhatItSaysAndNothingElse() throws {
        let one = profile; XCTAssertNil(one.fault)
        let data = try one.plist(), seen = try XCTUnwrap(StationProfile.read(data))
        XCTAssertEqual(seen.parts.map(\.kind),StationProfile.kinds); XCTAssertEqual(seen.version,3); XCTAssertEqual(seen.owner,"Mina"); XCTAssertEqual(seen.station,one.card.id); XCTAssertNil(seen.signer)
        XCTAssertTrue(seen.parts[0].lines.contains { $0.value == "Harbour;1" }); XCTAssertTrue(seen.parts[0].lines.contains { $0.value == "correct horse" && $0.secret })
        // Whatever else is slipped in, the whole profile is refused.
        func with(_ edit:(inout [String:Any],inout [[String:Any]])->Void) throws -> Data { var all = try XCTUnwrap(PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any]), parts = all["PayloadContent"] as! [[String:Any]]; edit(&all,&parts); all["PayloadContent"] = parts; return try PropertyListSerialization.data(fromPropertyList:all,format:.xml,options:0) }
        for kind in ["com.apple.security.root","com.apple.mdm","com.apple.vpn.managed","com.apple.webcontent-filter","com.apple.dnsSettings.managed"] { XCTAssertNil(StationProfile.read(try with { $1[2] = ["PayloadType":kind,"PayloadVersion":1] }),kind) }
        XCTAssertNil(StationProfile.read(try with { _,p in p[0]["ProxyType"] = "Manual"; p[0]["ProxyServer"] = "10.0.0.1" }))
        XCTAssertNil(StationProfile.read(try with { _,p in p[0]["PayloadCertificateUUID"] = "x" }))
        XCTAssertNil(StationProfile.read(try with { _,p in var a = p[1]["APNs"] as! [[String:Any]]; a[0]["ProxyServer"] = "10.0.0.1"; p[1]["APNs"] = a }))
        XCTAssertNil(StationProfile.read(try with { a,_ in a["PayloadRemovalDisallowed"] = true })); XCTAssertNil(StationProfile.read(try with { a,_ in a["ConsentText"] = ["default":"x"] }))
        XCTAssertNotNil(StationProfile.read(try with { _,_ in }))
    }
    func testWrongSettingsAreNamed() {
        var one = profile; one.wifi?.pass = "short"; XCTAssertNotNil(one.fault); one = profile; one.cellular?.apn = "not an apn"; XCTAssertNotNil(one.fault); one = profile; one.net?.radius = 5; XCTAssertNotNil(one.fault); one = profile; one.until = Date() - 5; XCTAssertNotNil(one.fault); one = StationProfile(card:card); XCTAssertNotNil(one.fault)
    }
    func testASignatureHoldsAndBreaks() throws {
        let data = try profile.plist(), key = P256.Signing.PrivateKey(), signed = try StationSeal.close(data,StationSeal.own(key,"Mina"))
        let open = try XCTUnwrap(StationSeal.open(signed)); XCTAssertEqual(open.inside,data); XCTAssertEqual(open.name,"Mina"); XCTAssertEqual(StationProfile.read(signed)?.signer,"Mina")
        for _ in 0..<40 { var bad = signed; let at = Int.random(in:60..<(60 + data.count)); bad[at] ^= 1; XCTAssertNil(StationProfile.read(bad)) }
        #if os(macOS)
        // The tools of the system read the same thing.
        let at = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString), p = Process(), pipe = Pipe(); try signed.write(to:at); p.executableURL = URL(filePath:"/usr/bin/openssl"); p.arguments = ["cms","-verify","-inform","DER","-noverify","-in",at.path]; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; try p.run(); let said = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus,0); XCTAssertEqual(said,data)
        #endif
    }
    func testCodesForACamera() throws {
        let one = profile, data = try one.plist(), code = try XCTUnwrap(StationProfile.code(data)); XCTAssertEqual(StationProfile.read(code:code),data); XCTAssertNil(StationProfile.read(code:"STARMESH-PROFILE:abc"))
        XCTAssertEqual(StationProfile.wifiCode(one.wifi!),#"WIFI:T:WPA;S:Harbour\;1;P:correct horse;;"#)
    }
    func testActivationCodes() {
        let one = SimCode("LPA:1$smdp.example.com$ABC-123$$1"); XCTAssertEqual(one?.server,"smdp.example.com"); XCTAssertEqual(one?.match,"ABC-123"); XCTAssertEqual(one?.confirm,true)
        XCTAssertEqual(SimCode("1$smdp.example.com$ABC-123")?.text,"LPA:1$smdp.example.com$ABC-123")
        XCTAssertEqual(one?.link?.host(),"esimsetup.apple.com"); XCTAssertEqual(URLComponents(url:one!.link!,resolvingAgainstBaseURL:false)?.queryItems?.first?.value,one?.text)
        for bad in ["","LPA:1$","LPA:1$smdp.example.com$","LPA:2$smdp.example.com$A","LPA:1$localhost$A","LPA:1$smdp.example.com$a b","https://example.com"] { XCTAssertNil(SimCode(bad),bad) }
        XCTAssertTrue(SimChip.fine("89049032123451234512345678901235")); XCTAssertFalse(SimChip.fine("89049032123451234512345678901234")); XCTAssertFalse(SimChip.fine("123"))
    }
    func testFirmwareFilesAreCheckedBeforeTheyAreSent() throws {
        let app = MeshCode.random(5000), manifest = StationValue.list([.init(1),.text("esp32s3"),.text("1.1"),.init(2),.init(app.count),.bytes(Data(SHA256.hash(data:app)))]).data
        let good = StationValue.list([.text("SMFW1"),.bytes(manifest),.none,.bytes(app),.list([]),.none]).data
        XCTAssertEqual(StationFirmware(good)?.chip,"esp32s3"); XCTAssertEqual(StationFirmware(good)?.app,app)
        for signature in [StationValue.bytes(Data()),.bytes(MeshCode.random(64)),.yes(true)] {
            XCTAssertNil(StationFirmware(StationValue.list([.text("SMFW1"),.bytes(manifest),signature,.bytes(app),.list([]),.none]).data))
        }
        var bad = app; bad[7] ^= 1; XCTAssertNil(StationFirmware(StationValue.list([.text("SMFW1"),.bytes(manifest),.none,.bytes(bad),.list([]),.none]).data)); XCTAssertNil(StationFirmware(app))
    }
}

#if os(macOS)
/// The app's side against the station's own code, which runs beside it and answers on localhost.
@MainActor final class StationBenchTests:XCTestCase {
    private final class Pocket:MeshVault,@unchecked Sendable { private let lock = NSLock(); private var all:[String:Data] = [:]; func read(_ name:String) -> Data? { lock.withLock { all[name] } }; func write(_ name:String,_ data:Data?) { lock.withLock { all[name] = data } } }
    private final class Bench { let port:UInt16, process = Process(), folder:URL; let pipe = Pipe(); var code = ""
        init(_ near:[UInt16] = [],port:UInt16 = .random(in:20_000...50_000)) throws {
            self.port = port; folder = FileManager.default.temporaryDirectory.appending(path:"bench-" + UUID().uuidString); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            process.executableURL = URL(filePath:ProcessInfo.processInfo.environment["STATION_HOST"] ?? ""); process.arguments = [folder.path,String(port)] + near.map(String.init); process.standardOutput = pipe; try process.run()
            let said = String(decoding:pipe.fileHandleForReading.availableData,as:UTF8.self); code = said.split(whereSeparator:\.isWhitespace).last.map(String.init) ?? ""
        }
        deinit { process.terminate() } }
    private func mesh(_ name:String) async -> (MeshHub,Pocket,URL) {
        var settings = MeshSettings(); settings.name = name; let home = FileManager.default.temporaryDirectory.appending(path:"hub-" + UUID().uuidString), vault = Pocket(), hub = MeshHub(home,vault:vault,settings:settings,loans:.init(),beat:.milliseconds(600)); hub.settings.on = true; await hub.settle(); return (hub,vault,home)
    }
    private func wait(_ what:String,_ limit:Double = 12,_ done:() async -> Bool) async throws { let end = Date() + limit; while !(await done()) { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(30)) } }
    private func befriend(_ a:MeshHub,_ b:MeshHub) async throws -> (MeshLoop,MeshLoop) {
        let (x,y) = MeshLoop.pair(); await a.node.attach(x); await b.node.attach(y)
        try await wait("each other") { a.map.nodes.values.contains { $0.card?.id == b.me } && b.map.nodes.values.contains { $0.card?.id == a.me } }
        _ = a.scan(b.pass); _ = b.scan(a.pass); try await wait("a shared secret") { a.people[b.me]?.secret != nil && a.people[b.me]?.secret == b.people[a.me]?.secret }; return (x,y)
    }

    func testSettingsCopyRecoversItsFolderAndBlocksAnUnsafeUpdate() async throws {
        let bench = try Bench(), (hub,vault,home) = await mesh("Mina")
        let stations = StationHub(hub,vault:vault,home:home,door:("127.0.0.1",bench.port))
        try await wait("the station") { !stations.lives.isEmpty }
        let id = try XCTUnwrap(stations.lives.keys.first)
        let claim = await stations.claim(id,bench.code,name:"Harbour")
        XCTAssertNil(claim)
        let live = try XCTUnwrap(stations.lives[id])
        try await live.readConfig()
        var config = try XCTUnwrap(live.config)
        config.services.insert(.ownBuilds)
        try await live.configure(config)
        XCTAssertTrue(live.config?.services.contains(.ownBuilds) == true)

        // Model a store that is unavailable at launch and becomes writable later.
        // Only move this test's temporary data. Nothing touches an app container.
        let folder = home.appending(path:"Stations")
        try FileManager.default.moveItem(at:folder,to:home.appending(path:"first"))
        let saved = await stations.backup(id)
        XCTAssertNil(saved)
        let copy = try XCTUnwrap(stations.copies(id).first)
        XCTAssertFalse(try Data(contentsOf:copy.url).isEmpty)

        // A file in the directory's place must survive. No firmware may go out.
        try FileManager.default.moveItem(at:folder,to:home.appending(path:"second"))
        let marker = Data("keep".utf8)
        try marker.write(to:folder,options:.withoutOverwriting)
        let app = MeshCode.random(5_000)
        let manifest = StationValue.list([.init(1),.text("esp32s3"),.text("1.1"),.init(2),.init(app.count),.bytes(Data(SHA256.hash(data:app)))]).data
        let firmware = try XCTUnwrap(StationFirmware(StationValue.list([.text("SMFW1"),.bytes(manifest),.none,.bytes(app),.list([]),.none]).data))
        let blocked = await stations.install(id,firmware)
        XCTAssertEqual(blocked,"The station settings could not be saved on this device.")
        XCTAssertEqual(try Data(contentsOf:folder),marker)
        XCTAssertFalse(FileManager.default.fileExists(atPath:bench.folder.appending(path:"firmware").path))
    }

    func testOwnSettingsLibraryCopiesAndFirmware() async throws {
        let bench = try Bench(), (hub,vault,home) = await mesh("Mina"), stations = StationHub(hub,vault:vault,home:home,door:("127.0.0.1",bench.port))
        try await wait("the station") { !stations.lives.isEmpty }
        let id = stations.lives.keys.first!, live = stations.lives[id]!
        XCTAssertFalse(live.info.claimed); XCTAssertEqual(live.role,.guest)
        let wrong = await stations.claim(id,"WRONGCODE2",name:"Harbour"); XCTAssertNotNil(wrong)
        let right = await stations.claim(id,bench.code,name:"Harbour"); XCTAssertNil(right); XCTAssertEqual(stations.station(id)?.role,.owner); XCTAssertEqual(live.info.name,"Harbour")
        stations.open = id; try await wait("the numbers") { live.status != nil && live.config != nil && live.samples.count > 1 }
        XCTAssertNil(live.status?.power); XCTAssertEqual(live.status?.total,8_000_000)
        let saved = await stations.backup(id); XCTAssertNil(saved); XCTAssertEqual(stations.copies(id).count,1)
        let original = try XCTUnwrap(stations.copies(id).first)
        let contents = try Data(contentsOf:original.url)
        XCTAssertFalse(contents.isEmpty)
        var new = try XCTUnwrap(live.config); new.name = "Lighthouse"; new.ssid = "Lighthouse"; new.services.insert(.ownBuilds)
        let set = await stations.act(id) { try await $0.configure(new) }; XCTAssertNil(set); XCTAssertEqual(live.info.name,"Lighthouse")
        // The library: in, listed, out again, the same byte for byte.
        let book = MeshCode.random(400_000), at = FileManager.default.temporaryDirectory.appending(path:"潮汐 時刻表.txt"); try book.write(to:at)
        let put = await stations.act(id) { try await $0.put(at,open:true,shared:true) }; XCTAssertNil(put); XCTAssertEqual(live.files.first?.title,"潮汐 時刻表")
        let got = try await live.get(XCTUnwrap(live.files.first)); XCTAssertEqual(try Data(contentsOf:got),book)
        // Firmware is taken whole, and the station comes back afterwards.
        let app = MeshCode.random(300_000), manifest = StationValue.list([.init(1),.text("esp32s3"),.text("1.1"),.init(2),.init(app.count),.bytes(Data(SHA256.hash(data:app)))]).data
        let firmware = try XCTUnwrap(StationFirmware(StationValue.list([.text("SMFW1"),.bytes(manifest),.none,.bytes(app),.list([]),.none]).data))
        let written = await stations.install(id,firmware); XCTAssertNil(written); XCTAssertEqual(try Data(contentsOf:bench.folder.appending(path:"firmware")),app)
        XCTAssertEqual(stations.copies(id).count,2)
        XCTAssertEqual(stations.copies(id).last,original)
        XCTAssertEqual(try Data(contentsOf:original.url),contents)
        try await wait("the station after its restart",25) { stations.lives[id].map { $0 !== live } ?? false }
        XCTAssertEqual(stations.lives[id]?.role,.owner)
        let back = await stations.restore(id,original); XCTAssertNil(back); XCTAssertEqual(stations.lives[id]?.info.name,"Harbour")
    }
    /// Two phones that never meet: what one leaves at the station, the other finds there.
    func testLettersPassThroughAStationWhilePhonesAreApart() async throws {
        let bench = try Bench(), (a,va,ha) = await mesh("A"), (b,vb,hb) = await mesh("B"), (x,y) = try await befriend(a,b)
        x.close(); y.close(); try await wait("being apart") { !a.map.nodes.values.contains { $0.steps == 1 } && !b.map.nodes.values.contains { $0.steps == 1 } }
        let one = StationHub(a,vault:va,home:ha,door:("127.0.0.1",bench.port)); try await wait("the station") { !one.lives.isEmpty }
        let id = one.lives.keys.first!; let owned = await one.claim(id,bench.code,name:"Harbour"); XCTAssertNil(owned)
        // B asks at the station itself; A sees it there and lets B in.
        let two = StationHub(b,vault:vb,home:hb,door:("127.0.0.1",bench.port)); try await wait("the station") { !two.lives.isEmpty }
        let asked = await two.ask(two.lives[id]!.card,note:"From the next house"); XCTAssertNil(asked); XCTAssertEqual(two.asked(id),.waiting)
        one.open = id; try await wait("the question") { one.lives[id]?.askers.isEmpty == false }
        let asker = one.lives[id]!.askers[0]; XCTAssertEqual(asker.note,"From the next house"); let let_in = await one.act(id) { try await $0.change(asker.id,.admit) }; XCTAssertNil(let_in)
        two.open = id; try await wait("being let in") { two.station(id)?.role == .member }
        try a.say("Boats leave at six",in:b.me)
        try await wait("the letter",40) { b.chats[a.me]?.entries.last?.note.text == "Boats leave at six" }
        try await wait("the receipt",40) { a.chats[b.me]?.entries.last?.delivered == [b.me] }
        try await wait("the station letting go",40) { one.lives[id]?.status?.letters == 0 }
    }
    /// All of the way in: told of a station, asking its owner, let in while the station is away, then the invitation and its steps.
    func testJoiningThroughStarMesh() async throws {
        let bench = try Bench(), (a,va,ha) = await mesh("A"), (b,vb,hb) = await mesh("B"); _ = try await befriend(a,b)
        let one = StationHub(a,vault:va,home:ha,door:("127.0.0.1",bench.port)); try await wait("the station") { !one.lives.isEmpty }
        let id = one.lives.keys.first!; let owned = await one.claim(id,bench.code,name:"Harbour"); XCTAssertNil(owned)
        let two = StationHub(b,vault:vb,home:hb,door:("127.0.0.1",1)); one.show(id,true)
        try await wait("word of it") { await two.seek(); return two.told[id] != nil }; XCTAssertEqual(two.trust(two.told[id]!),.verified)
        let asked = await two.ask(two.told[id]!,note:"Hello"); XCTAssertNil(asked); try await wait("the question") { !one.asks.isEmpty }
        let yes = await one.answer(one.asks[0],true); XCTAssertNil(yes); try await wait("the answer") { two.station(id)?.role == .member }; XCTAssertTrue(one.lives[id]!.people.contains { $0.name == "B" })
        // A profile, with every state on its own.
        let made = StationProfile(card:one.station(id)!.card,wifi:.init(name:"Harbour",pass:"correct horse")), sealed = try StationSeal.close(made.plist(),StationSeal.own(one.me,"A"))
        let sent = await one.invite(one.station(id)!.card,.profile(sealed,name:"Harbour"),to:b.me,days:3); XCTAssertNil(sent); try await wait("the invitation") { !two.passes.isEmpty }
        XCTAssertEqual(Set(two.passes[0].marks.keys),[StationStep.received.rawValue]); try await wait("the receipt") { one.passes[0].marks[StationStep.received.rawValue] != nil }; XCTAssertNil(one.passes[0].marks[StationStep.installed.rawValue])
        // An eSIM whose code came from an operator. It lies in the keychain and goes when it is taken back.
        let desk = SimDesk(one,vault:va,home:ha), net = SimNetwork(name:"Harbour LTE",station:id); desk.keep(net)
        XCTAssertNotNil(desk.add(net,name:"B",person:b.me,code:"no code",confirm:"",until:nil)); XCTAssertNil(desk.add(net,name:"B",person:b.me,code:"LPA:1$smdp.example.com$ONE",confirm:"1234",until:nil)); XCTAssertNotNil(desk.add(net,name:"C",person:nil,code:"LPA:1$smdp.example.com$ONE",confirm:"",until:nil))
        let gone = await desk.send(desk.lines[0].id); XCTAssertNil(gone); try await wait("the eSIM") { two.passes.count == 2 }; let pass = two.passes[1]; XCTAssertEqual(two.code(pass)?.confirm,"1234")
        if case .sim(_,let code,_,_) = pass.invite.what { XCTAssertEqual(code,"") } else { XCTFail() }
        XCTAssertEqual(desk.lines[0].state,.sent); let off = await desk.revoke(desk.lines[0].id); XCTAssertNil(off); try await wait("the end of it") { two.passes[1].revoked != nil }; XCTAssertNil(two.code(two.passes[1])); XCTAssertEqual(desk.lines[0].state,.revoked)
    }
    /// Two stations of one owner hand each other what is shared.
    func testStationsOfOneOwnerShareOverTheAir() async throws {
        let p = UInt16.random(in:20_000...50_000), left = try Bench([p + 1],port:p), right = try Bench([p],port:p + 1), (hub,vault,home) = await mesh("Mina")
        let one = StationHub(hub,vault:vault,home:home,door:("127.0.0.1",p)), (hub2,_,home2) = await mesh("Mina"); try await wait("one") { !one.lives.isEmpty }; let two = StationHub(hub2,vault:vault,home:home2,door:("127.0.0.1",p + 1)); try await wait("two") { !two.lives.isEmpty }
        for (at,bench) in [(one,left),(two,right)] { let id = at.lives.keys.first!; let owned = await at.claim(id,bench.code,name:"S\(bench.port)"); XCTAssertNil(owned); let joined = await at.join(); XCTAssertNil(joined); XCTAssertTrue(at.joined(at.lives[id]!)) }
        let book = MeshCode.random(60_000), url = FileManager.default.temporaryDirectory.appending(path:"map.pdf"); try book.write(to:url); let a = one.lives.keys.first!, b = two.lives.keys.first!; let put = await one.act(a) { try await $0.put(url,open:true,shared:true) }; XCTAssertNil(put)
        one.open = a; try await wait("the file over there",60) { _ = await two.act(b) { try await $0.readFiles() }; return two.lives[b]?.files.first?.title == "map" }
        try await wait("each other on the map",30) { one.lives[a]?.status?.near.first?.id == b }
    }
    /// The provisioning side against a server that speaks ES2+ and wants a certificate. Run with ES2_DIR (see Station/tests/es2plus.py).
    func testOrdersMoveAndRevokeAtAProvisioningServer() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ES2_DIR"] else { throw XCTSkip("needs the certificates of a bench") }
        let server = Process(), pipe = Pipe(); server.executableURL = URL(filePath:"/usr/bin/python3"); server.arguments = [dir + "/server.py",dir]; server.standardOutput = pipe; try server.run(); defer { server.terminate() }
        let port = String(decoding:pipe.fileHandleForReading.availableData,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        let bench = try Bench(), (a,va,ha) = await mesh("A"), (b,_,_) = await mesh("B"); _ = try await befriend(a,b)
        let stations = StationHub(a,vault:va,home:ha,door:("127.0.0.1",bench.port)), desk = SimDesk(stations,vault:va,home:ha); var net = SimNetwork(name:"Harbour LTE",server:"https://127.0.0.1:" + port,me:"1.2.3"); desk.keep(net)
        let eid = "89049032123451234512345678901235"
        let shut = await desk.order(net,name:"B",person:b.me,eid:eid,confirm:"",until:nil); XCTAssertNotNil(shut,"a server with an unknown certificate is not trusted"); XCTAssertTrue(desk.lines.isEmpty)
        XCTAssertThrowsError(try desk.setIdentity(Data(contentsOf:URL(filePath:dir + "/c.p12")),"wrong",net.id)); try desk.setIdentity(Data(contentsOf:URL(filePath:dir + "/c.p12")),"bench",net.id); XCTAssertTrue(desk.setPin(try Data(contentsOf:URL(filePath:dir + "/s.pem")),net.id))
        let ok = await desk.order(net,name:"B",person:b.me,eid:eid,confirm:"77",until:nil); XCTAssertNil(ok); let line = try XCTUnwrap(desk.lines.first); XCTAssertEqual(line.state,.ready); XCTAssertEqual(desk.code(line)?.code.text,"LPA:1$smdp.example.com$M-1$$1")
        let bad = await desk.order(net,name:"B",person:b.me,eid:"123",confirm:"",until:nil); XCTAssertNotNil(bad)
        // To another phone: the old one ends at the server, the new one is an order of its own.
        let moved = await desk.move(line.id,to:"89049032123451234512345678901234",confirm:""); XCTAssertNotNil(moved,"the check digits are wrong")
        let fine = await desk.move(line.id,to:eid,confirm:""); XCTAssertNil(fine); XCTAssertEqual(desk.lines.count,2); XCTAssertEqual(desk.lines[0].state,.revoked); XCTAssertEqual(desk.lines[0].next,desk.lines[1].id); XCTAssertNotEqual(desk.lines[0].iccid,desk.lines[1].iccid)
        // What the server says when it refuses is passed on.
        net.server += "/x"; desk.keep(net); let no = await desk.revoke(desk.lines[1].id); XCTAssertEqual(no,"The server refused: malformed"); XCTAssertEqual(desk.lines[1].state,.ready)
    }
}
#endif

extension StationTests {
    private final class TestVault:MeshVault,@unchecked Sendable {
        private let lock = NSLock()
        private var entries:[String:Data] = [:]
        func read(_ name:String) -> Data? { lock.withLock { entries[name] } }
        func write(_ name:String,_ data:Data?) { lock.withLock { entries[name] = data } }
    }
    private func offline() -> (StationHub,TestVault,URL) {
        let home = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString), vault = TestVault()
        let mesh = MeshHub(home,vault:vault,settings:.init(),loans:.init())
        addTeardownBlock { try? FileManager.default.removeItem(at:home) }
        return (StationHub(mesh,vault:vault,home:home),vault,home)
    }
    private func sender() -> MeshPerson { MeshPerson(id:UUID().uuidString,key:Data(),name:"Mina",trust:.verified) }
    private func invitation(_ owner:MeshPerson,id:String = UUID().uuidString,code:String = "1$smdp.example.com$SINGLE",service:String = "",until:Date = Date() + 60) -> StationInvite {
        var station = card; station.by = owner.id
        return StationInvite(id:id,card:station,what:.sim(network:"Harbour",code:code,confirm:"",service:service),made:Date(),until:until)
    }
    func testStationRejectsMalformedAndMisattributedInvitations() throws {
        let (hub,_,_) = offline(), person = sender()
        for invite in [invitation(sender()),invitation(person,id:""),invitation(person,service:"example.com:0"),invitation(person,service:"https://example.com:123"),invitation(person,until:.distantPast)] {
            hub.mesh.onStation(.invite(invite),person,"")
        }
        let wrong = StationInvite(id:UUID().uuidString,card:card,what:.profile(try profile.plist(),name:"Other"),made:Date(),until:Date() + 60)
        hub.mesh.onStation(.invite(wrong),person,"")
        XCTAssertTrue(hub.passes.isEmpty)
        for code in ["1$smdp.example.com$SINGLE$garbage","1$smdp.example.com$SINGLE$$0","1$smdp.example.com$SINGLE$$1\nBAD"] { XCTAssertNil(SimCode(code)) }
    }
    func testRemovedOrRevokedInvitationsCannotReturn() throws {
        let (hub,vault,home) = offline(), person = sender(), other = sender(), invite = invitation(person)
        hub.mesh.onStation(.invite(invite),person,"")
        let pass = try XCTUnwrap(hub.passes.first)
        hub.mesh.onStation(.revoke(invite:pass.id),other,"")
        XCTAssertNotNil(hub.code(pass))
        hub.mesh.onStation(.revoke(invite:pass.id),person,"")
        XCTAssertNil(hub.code(pass))
        hub.step(pass.id,.opened,seen:true)
        XCTAssertNil(hub.passes.first?.marks[StationStep.opened.rawValue])
        hub.remove(pass)
        let reopened = StationHub(hub.mesh,vault:vault,home:home)
        reopened.mesh.onStation(.invite(invite),person,"")
        let later = invitation(person)
        reopened.mesh.onStation(.revoke(invite:later.id),person,"")
        reopened.mesh.onStation(.invite(later),person,"")
        XCTAssertTrue(reopened.passes.isEmpty)
    }
    func testManualInstallConsumesCodeWithoutClaimingActivation() throws {
        let (hub,vault,_) = offline(), person = sender(), invite = invitation(person)
        hub.mesh.onStation(.invite(invite),person,"")
        let pass = try XCTUnwrap(hub.passes.first)
        hub.step(pass.id,.opened,seen:true)
        hub.step(pass.id,.installed,seen:false)
        XCTAssertNil(hub.code(pass))
        XCTAssertNil(vault.read("station code " + pass.id))
        XCTAssertEqual(hub.passes.first?.step,.installed)
        XCTAssertEqual(hub.passes.first?.marks[StationStep.installed.rawValue]?.seen,false)
        hub.mesh.onStation(.invite(invitation(person)),person,"")
        XCTAssertEqual(hub.passes.count,1)
    }
    func testLineExpiryDuplicateAndTerminalStates() async throws {
        let (hub,vault,home) = offline(), desk = SimDesk(hub,vault:vault,home:home), net = SimNetwork(name:"Harbour")
        desk.keep(net)
        func save(_ token:String,until:Date? = nil) -> String? { desk.add(net,name:"Pat",person:nil,code:token,confirm:"",until:until) }
        XCTAssertNotNil(save("1$smdp.example.com$OLD",until:.distantPast))
        XCTAssertNil(save("1$smdp.example.com$ABC"))
        XCTAssertNotNil(save("1$SMDP.EXAMPLE.COM$ABC"))
        let line = try XCTUnwrap(desk.lines.first)
        desk.suspend(line.id,false)
        XCTAssertEqual(desk.lines.first?.state,.ready)
        let error = await desk.revoke(line.id)
        XCTAssertNil(error)
        desk.installed(line.id)
        desk.suspend(line.id,true)
        XCTAssertEqual(desk.lines.first?.state,.revoked)
        XCTAssertNotNil(save("1$smdp.example.com$ABC"))
        XCTAssertNil(desk.code(line))
    }
}

#if os(macOS)
extension StationBenchTests {
    func testOfflineJoinBindsRepliesAndSharesOnlyConsentedProgress() async throws {
        let bench = try Bench(), (a,va,ha) = await mesh("Owner"), (b,vb,hb) = await mesh("Subscriber")
        _ = try await befriend(a,b)
        let owner = StationHub(a,vault:va,home:ha,door:("127.0.0.1",bench.port))
        let recipient = StationHub(b,vault:vb,home:hb,door:("127.0.0.1",1))
        try await wait("station") { !owner.lives.isEmpty }
        let id = try XCTUnwrap(owner.lives.keys.first)
        let claim = await owner.claim(id,bench.code,name:"Harbour")
        XCTAssertNil(claim)
        owner.show(id,true)
        try await wait("announcement") { await recipient.seek(); return recipient.told[id] != nil }
        let station = try XCTUnwrap(recipient.told[id])
        let bad = await recipient.ask(station,note:"",cellular:true,eid:"123")
        XCTAssertNotNil(bad)
        let eid = "89049032123451234512345678901235"
        let sent = await recipient.ask(station,note:"Hello",cellular:true,eid:eid)
        XCTAssertNil(sent)
        try await wait("membership request") { !owner.asks.isEmpty }
        let ask = try XCTUnwrap(owner.asks.first), sender = try XCTUnwrap(b.people[a.me])
        XCTAssertEqual(ask.ask.eid,eid)
        let third = MeshPerson(id:"another",key:Data(),name:"Other",trust:.known)
        b.onStation(.answer(id:ask.id,yes:true,card:station),third,"")
        b.onStation(.answer(id:UUID().uuidString,yes:true,card:station),sender,"")
        XCTAssertEqual(recipient.asked(id),.waiting)
        XCTAssertNil(recipient.station(id))
        let answer = await owner.answer(ask,true)
        XCTAssertNil(answer)
        try await wait("approval") { recipient.station(id)?.role == .member }
        let again = await owner.answer(ask,true)
        XCTAssertNotNil(again)
        a.onStation(.ask(ask.ask),try XCTUnwrap(a.people[b.me]),"")
        XCTAssertTrue(owner.asks.isEmpty)
        let desk = SimDesk(owner,vault:va,home:ha), network = SimNetwork(name:"Harbour",station:id)
        desk.keep(network)
        let expiry = Date() + 180
        XCTAssertNil(desk.add(network,name:"Subscriber",person:b.me,code:"1$smdp.example.com$SINGLE",confirm:"",until:expiry))
        let line = try XCTUnwrap(desk.lines.first)
        let send = await desk.send(line.id)
        XCTAssertNil(send)
        try await wait("invitation") { recipient.passes.first != nil && owner.passes.first?.step == .received }
        let pass = try XCTUnwrap(recipient.passes.first)
        XCTAssertEqual(pass.invite.until.timeIntervalSince1970,expiry.timeIntervalSince1970,accuracy:0.01)
        XCTAssertNil(va.read("station code " + pass.id))
        XCTAssertNotNil(vb.read("station code " + pass.id))
        let repeatSend = await desk.send(line.id)
        XCTAssertNotNil(repeatSend)
        recipient.step(pass.id,.opened,seen:true)
        recipient.step(pass.id,.installed,seen:false)
        XCTAssertNil(recipient.code(pass))
        XCTAssertNil(recipient.passes.first?.shareUpdates)
        a.onStation(.step(invite:pass.id,.installed,seen:false),third,"")
        a.onStation(.step(invite:pass.id,.connected,seen:true),try XCTUnwrap(a.people[b.me]),"")
        XCTAssertEqual(desk.lines.first?.state,.sent)
        XCTAssertNil(owner.passes.first?.marks[StationStep.installed.rawValue])
        recipient.shareUpdates(pass.id,true)
        try await wait("explicit installation confirmation") { desk.lines.first?.state == .installed }
        XCTAssertNil(desk.code(line))
        XCTAssertNil(va.read("sim code " + line.id))
        XCTAssertEqual(owner.passes.first?.marks[StationStep.installed.rawValue]?.seen,false)
        XCTAssertNil(owner.passes.first?.marks[StationStep.registered.rawValue])
    }
}
#endif
