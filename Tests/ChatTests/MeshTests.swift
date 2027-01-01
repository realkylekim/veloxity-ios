import CryptoKit
import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

/// Several nodes in one process. Everything between them goes through the same closed lines as over the air.
final class MeshTests:XCTestCase {
    final class Pocket:MeshVault,@unchecked Sendable { private var all:[String:Data] = [:]; private let lock = NSLock(); func read(_ n:String) -> Data? { lock.withLock { all[n] } }; func write(_ n:String,_ d:Data?) { lock.withLock { all[n] = d } } }
    final class Box:@unchecked Sendable {
        private let lock = NSLock(); private var letters:[(String,String,String)] = [], rooms:[String] = [], flows:[MeshFlow] = [], last = MeshMap(), bodies:[Data] = []
        func add(_ e:MeshNode.Event) { lock.withLock { switch e { case .letter(let i,let id,let from): bodies.append(i.body); letters.append((String(decoding:i.body,as:UTF8.self),id,from)); case .room(let i,_,_): rooms.append(String(decoding:i.body,as:UTF8.self)); case .flow(let f): flows.append(f); case .map(let m): last = m } } }
        var raw:[Data] { lock.withLock { bodies } }
        var got:[String] { lock.withLock { letters.map(\.0) } }; var room:[String] { lock.withLock { rooms } }; var flow:[MeshFlow] { lock.withLock { flows } }; var map:MeshMap { lock.withLock { last } }
    }
    struct Peer { let node:MeshNode, box = Box(), keys:MeshKeys }
    private func peer(_ name:String,_ edit:(inout MeshPolicy)->Void = { _ in },folder:URL? = nil) async -> Peer {
        var policy = MeshPolicy(); policy.name = name; edit(&policy)
        let keys = MeshKeys(Pocket()), one = Peer(node:MeshNode(keys:keys,policy:policy,folder:folder,beat:.milliseconds(600)),keys:keys)
        let box = one.box; Task { for await event in one.node.events { box.add(event) } }
        await one.node.start()
        return one
    }
    @discardableResult private func join(_ a:Peer,_ b:Peer) async -> (MeshLoop,MeshLoop) { let (x,y) = MeshLoop.pair(); await a.node.attach(x); await b.node.attach(y); return (x,y) }
    private func wait(_ what:String,_ limit:Double = 8,_ done:() async -> Bool) async throws {
        let end = Date() + limit
        while !(await done()) { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(20)) }
    }
    private func say(_ text:String,_ a:Peer,_ b:Peer,id:String = UUID().uuidString,box:Data? = nil) async throws -> MeshNode.Fate {
        try await a.node.send(Data(text.utf8),id:id,to:b.keys.now.address,box:b.keys.now.open,waits:true)
    }

    func testLetterCrossesTwoRelaysThatCannotReadIt() async throws {
        let a = await peer("A"), b = await peer("B"), c = await peer("C"), d = await peer("D")
        final class Ear:@unchecked Sendable { var all = Data(); let lock = NSLock() }
        let ear = Ear(), (x,y) = await join(a,b)
        for one in [x,y] { one.heard = { data in ear.lock.withLock { ear.all.append(data) }; return data } }
        await join(b,c); await join(c,d)
        try await wait("a way of three steps") { a.box.map.nodes[d.keys.now.address]?.steps == 3 }
        XCTAssertEqual(a.box.map.nodes[d.keys.now.address]?.card?.name,"D")
        let fate = try await say("the owls are not what they seem",a,d)
        XCTAssertEqual(fate,.sent)
        try await wait("the letter") { d.box.got == ["the owls are not what they seem"] }
        XCTAssertTrue(b.box.got.isEmpty && c.box.got.isEmpty)
        XCTAssertNil(ear.lock.withLock { ear.all.range(of:Data("owls".utf8)) })
        XCTAssertTrue(a.box.flow.contains { $0.sort == .mine && $0.path.count == 4 })
        XCTAssertTrue(b.box.flow.contains { $0.sort == .relayed })
        // A relay that opens what passes through gets nothing.
        let sealed = try MeshSeal.close(Data("x".utf8),id:"1",to:d.keys.now.address,box:d.keys.now.open,card:a.keys.card("A"),keys:a.keys)
        XCTAssertThrowsError(try MeshSeal.open(sealed,id:"1",from:a.keys.now.address,to:d.keys.now.address,keys:b.keys))
        XCTAssertThrowsError(try MeshSeal.open(sealed,id:"2",from:a.keys.now.address,to:d.keys.now.address,keys:d.keys))
    }
    func testNodeThatDoesNotRelayIsNotWalkedThrough() async throws {
        let a = await peer("A"), b = await peer("B") { $0.relay = false }, c = await peer("C")
        await join(a,b); await join(b,c)
        try await wait("neighbours") { a.box.map.links.count == 1 && b.box.map.links.count == 2 }
        try await Task.sleep(for:.milliseconds(500))
        XCTAssertNil(a.box.map.nodes[c.keys.now.address]?.steps ?? nil)
        let fate = try await say("hi",a,c)
        XCTAssertEqual(fate,.waiting)
    }
    func testWaysChangeWhenALineBreaks() async throws {
        let a = await peer("A"), b = await peer("B"), c = await peer("C"), d = await peer("D")
        let (x,_) = await join(a,b); await join(b,d); await join(a,c); await join(c,d)
        try await wait("two ways") { a.box.map.nodes[d.keys.now.address]?.steps == 2 && a.box.map.links.count == 2 }
        x.close()
        try await wait("the other way") { a.box.map.ways[d.keys.now.address]?[1] == c.keys.now.address && a.box.map.links.count == 1 }
        _ = try await say("still here",a,d)
        try await wait("the letter") { d.box.got == ["still here"] }
    }
    func testRelayCarriesALetterToSomeoneWhoComesLater() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        let a = await peer("A"), b = await peer("B",folder:folder), c = await peer("C")
        let (x,_) = await join(a,b)
        try await wait("neighbours") { a.box.map.links.count == 1 && b.box.map.links.count == 1 && a.box.map.nodes.count == 1 }
        let fate = try await say("for later",a,c,id:"later")
        XCTAssertEqual(fate,.waiting)
        try await wait("a copy with the neighbour") { b.box.map.held == 1 }
        try await Task.sleep(for:.seconds(1.2)); XCTAssertEqual(BundleStore(folder).all.count,1)
        // A goes away for good. B meets C.
        x.close(); await a.node.stop()
        await join(b,c)
        try await wait("the letter") { c.box.got == ["for later"] }
        try await wait("nothing left") { b.box.map.held == 0 }
    }
    func testLetterToYesterdaysAddressStillArrives() async throws {
        let a = await peer("A"), b = await peer("B"), pocket = Pocket()
        let old = MeshKeys(pocket,now:Date() - 90_000), now = MeshKeys(pocket)
        XCTAssertNotEqual(old.now.address,now.now.address); XCTAssertEqual(now.turns.count,2)
        await join(a,b)
        try await wait("neighbours") { a.box.map.links.count == 1 && a.box.map.nodes.count == 1 }
        _ = try await a.node.send(Data("old door".utf8),id:"o",to:old.now.address,box:old.now.open,waits:true)
        var policy = MeshPolicy(); policy.name = "C"
        let c = Peer(node:MeshNode(keys:now,policy:policy,folder:nil,beat:.milliseconds(600)),keys:now), box = c.box
        Task { for await event in c.node.events { box.add(event) } }
        await c.node.start(); await join(b,c)
        try await wait("the letter") { c.box.got == ["old door"] }
        // Turned by hand, nothing ties the new address to the old one.
        var fresh = now; fresh.turn(force:true); XCTAssertEqual(fresh.turns.count,1)
    }
    func testOnlyKnownPeopleSeeWhoItIs() async throws {
        let secret = MeshCode.random(32)
        let a = await peer("A"), b = await peer("B") { $0.sight = .known }, c = await peer("C")
        await b.node.set(known:[a.keys.card("A").id:secret],blocked:[]); await a.node.set(known:[b.keys.card("B").id:secret],blocked:[])
        await join(a,b); await join(b,c)
        try await wait("a knows b") { a.box.map.nodes[b.keys.now.address]?.known == b.keys.card("B").id }
        try await wait("c sees a node") { c.box.map.nodes[b.keys.now.address] != nil }
        XCTAssertNil(c.box.map.nodes[b.keys.now.address]?.card); XCTAssertNil(c.box.map.nodes[b.keys.now.address]?.known)
    }
    func testBlockedPersonGetsNoLine() async throws {
        let a = await peer("A"), b = await peer("B")
        await b.node.set(known:[:],blocked:[a.keys.card("A").id])
        await join(a,b); try await Task.sleep(for:.milliseconds(500))
        XCTAssertTrue(b.box.map.links.isEmpty); XCTAssertTrue(a.box.map.links.isEmpty)
    }
    func testRoomReachesEveryoneOnce() async throws {
        let all = [await peer("A") { $0.room = true },await peer("B") { $0.room = true },await peer("C") { $0.room = true },await peer("D")]
        await join(all[0],all[1]); await join(all[1],all[2]); await join(all[0],all[2]); await join(all[2],all[3])
        try await wait("lines") { all[2].box.map.links.count == 3 && all[0].box.map.links.count == 2 }
        try await all[0].node.shout(Data("hello near".utf8),id:"r")
        try await wait("the room") { all[1].box.room.count == 1 && all[2].box.room.count == 1 }
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertEqual(all[1].box.room.count,1); XCTAssertEqual(all[0].box.room.count,0); XCTAssertEqual(all[3].box.room.count,0)
    }
    func testForgeriesAreRefused() async throws {
        let keys = MeshKeys(Pocket()), other = MeshKeys(Pocket())
        var pass = MeshPassport(keys:keys.now.sign.keys,box:keys.now.open,face:MeshPassport.face(keys,"A"))
        XCTAssertTrue(pass.genuine); XCTAssertEqual(pass.address,keys.now.address)
        var beacon = MeshBeacon(address:pass.address,turn:1,near:[:]); beacon.face = pass.face?.mark; beacon.sign(keys.now)
        XCTAssertTrue(beacon.genuine(pass.keys))
        var changed = beacon; changed.near["x"] = 0; XCTAssertFalse(changed.genuine(pass.keys))
        // Only one of the two signatures is right: that is not enough.
        var half = beacon; half.proof[half.proof.startIndex + 100] ^= 1; XCTAssertFalse(half.genuine(pass.keys))
        half = beacon; half.proof[half.proof.startIndex] ^= 1; XCTAssertFalse(half.genuine(pass.keys))
        let borrowed = MeshPassport(keys:other.now.sign.keys,box:other.now.open,face:pass.face); XCTAssertFalse(borrowed.genuine)
        pass = MeshPassport(keys:keys.now.sign.keys,box:other.now.open); XCTAssertNotEqual(pass.address,keys.now.address)
        // A relay that puts its own address on a letter breaks it.
        let sealed = try MeshSeal.close(Data("x".utf8),id:"1",to:other.now.address,box:other.now.open,card:keys.card("A"),keys:keys)
        XCTAssertNoThrow(try MeshSeal.open(sealed,id:"1",from:keys.now.address,to:other.now.address,keys:other)); XCTAssertThrowsError(try MeshSeal.open(sealed,id:"1",from:"someone",to:other.now.address,keys:other))
        let x = MeshHandshake(), y = MeshHandshake(), ax = try x.answer(y.opening), ay = try y.answer(x.opening)
        var a = try x.lines(ax,ay.wrap), b = try y.lines(ay,ax.wrap)
        let first = try a.close(Data("one".utf8)); XCTAssertEqual(try b.open(first),Data("one".utf8)); XCTAssertThrowsError(try b.open(first)); XCTAssertEqual(a.bond,b.bond); XCTAssertEqual(a.suite,.aes)
        XCTAssertEqual(MeshCard.digits(Data([1]),Data([2])),MeshCard.digits(Data([2]),Data([1]))); XCTAssertEqual(MeshCard.digits(Data([1]),Data([2])).count,71)
        var framer = MeshFramer(); let line = MeshFramer.wrap(Data("abc".utf8)) + MeshFramer.wrap(Data()) + MeshFramer.wrap(Data("de".utf8))
        var out:[Data] = []; for byte in line { out += try framer.take(Data([byte])) }; XCTAssertEqual(out,[Data("abc".utf8),Data(),Data("de".utf8)])
        XCTAssertThrowsError(try framer.take(Data([255,255,255,255])))
    }

    func testNobodyCanTalkALineDown() throws {
        // Only one side speaks the newer suite: they meet on the one both speak.
        let x = MeshHandshake([.chacha]), y = MeshHandshake(), ax = try x.answer(y.opening), ay = try y.answer(x.opening)
        XCTAssertEqual(try x.lines(ax,ay.wrap).suite,.chacha); XCTAssertEqual(try y.lines(ay,ax.wrap).suite,.chacha)
        // Someone in between strikes a suite from the list. Both think of other keys, and the line is worth nothing.
        let p = MeshHandshake(), q = MeshHandshake()
        var cut = p.opening; cut[5] = MeshSuite.chacha.rawValue
        let aq = try q.answer(cut), ap = try p.answer(q.opening)
        var one = try p.lines(ap,aq.wrap), two = try q.lines(aq,ap.wrap)
        XCTAssertNotEqual(one.bond,two.bond); let word = try one.close(Data("x".utf8)); XCTAssertThrowsError(try two.open(word))
        // The line of the first version, without the second half, is not answered at all.
        XCTAssertThrowsError(try x.answer(Data("SM1".utf8) + MeshCode.random(32)))
    }
    func testTunnelTakesEveryPieceOnceInAnyOrder() throws {
        let secret = SymmetricKey(size:.bits256), card = MeshCard(name:"A",key:Data(count:32)), beside = Data("ab".utf8)
        for suite in MeshSuite.allCases {
            var a = MeshTunnel(id:Data(count:8),peer:"b",card:card,secret:secret,said:Data(),suite:suite,first:true), b = MeshTunnel(id:Data(count:8),peer:"a",card:card,secret:secret,said:Data(),suite:suite,first:false)
            let all = try (0..<3000).map { try a.close(Data("\($0)".utf8),beside) }
            XCTAssertEqual(try b.open(all[5],beside),Data("5".utf8)); XCTAssertEqual(try b.open(all[2],beside),Data("2".utf8)); XCTAssertThrowsError(try b.open(all[5],beside)); XCTAssertThrowsError(try b.open(all[3],Data("cd".utf8)))
            XCTAssertEqual(try b.open(all[3],beside),Data("3".utf8)); XCTAssertNoThrow(try b.open(all[2999],beside)); XCTAssertThrowsError(try b.open(all[100],beside)); XCTAssertNoThrow(try b.open(all[2500],beside)); XCTAssertThrowsError(try b.open(all[2500],beside))
        }
    }
    func testChainNeverUsesAKeyTwiceAndForgets() {
        var chain = MeshChain(.init(size:.bits256)); var keys:Set<Data> = []
        for _ in 0..<Int(MeshChain.step * 3) { let (key,_) = chain.next(); keys.insert(key.withUnsafeBytes { Data($0) }) }
        XCTAssertEqual(keys.count,3)
    }
    /// A slow line that only counts. What a word waits for behind a large file is a slice of it, not all of it.
    func testLargeThingsLetWordsPassAndKeysAreRenewed() async throws {
        let a = await peer("A"), b = await peer("B"); await join(a,b)
        try await wait("neighbours") { a.box.map.links.count == 1 && a.box.map.nodes.count == 1 }
        XCTAssertEqual(a.box.map.seals.values.first,.aes)
        let big = MeshCode.random(500_000).hex.prefix(500_000), to = b.keys.now.address
        async let one = a.node.pass(Data(big.utf8),to:to,bulk:true)
        async let two = a.node.pass(Data("quick".utf8),to:to,bulk:false)
        let sent = await (one,two); XCTAssertTrue(sent.0 && sent.1)
        try await wait("both") { b.box.got.contains("quick") && b.box.got.contains(String(big)) }
        try await wait("a tunnel") { await a.node.tunnel(to:to) != nil }
        for n in 0..<50 { _ = await a.node.pass(Data("t\(n)".utf8),to:to,bulk:false) }
        try await wait("all of them") { b.box.got.filter { $0.hasPrefix("t") }.count == 50 }
        // Both sides forget: the tunnel is dug again by itself.
        let (x,y) = MeshLoop.pair(), l = MeshLink(x), m = MeshLink(y)
        final class Got:@unchecked Sendable { var n = 0; let lock = NSLock(); func add() { lock.withLock { n += 1 } }; var all:Int { lock.withLock { n } } }
        let got = Got()
        for link in [l,m] { Task { await link.run { _ in .ping(0) } open:{ _,_ in true } each:{ _,_ in got.add() } } }
        try await Task.sleep(for:.milliseconds(150))
        for n in 0..<20 { if n == 7 { await l.refresh(force:true) }; if n == 12 { await m.refresh(force:true) }; try await l.post(.want("\(n)")); try await m.post(.want("\(n)")) }
        try await wait("words on both sides of new keys") { let many = await l.renewals + m.renewals; return got.all == 40 && many == 2 }
    }

    // MARK: Sharing

    /// Depots that talk directly, with a way to disturb what is sent.
    private actor Yard {
        var depots:[String:MeshDepot] = [:]; var spoil:Set<String> = [], cut:Set<String> = [], served:[String:Int] = [:]
        func put(_ n:String,_ d:MeshDepot) { depots[n] = d }; func set(spoil:Set<String> = [],cut:Set<String> = []) { self.spoil = spoil; self.cut = cut }
        func pass(_ word:MeshShareWord,_ from:String,_ to:String) async -> Bool {
            guard !cut.contains(from), !cut.contains(to), let depot = depots[to] else { return false }
            var word = word
            if case .part(let id,let piece,let at,let data) = word { served[from,default:0] += data.count; if spoil.contains(from) { var bad = data; bad[bad.startIndex] ^= 1; word = .part(id,piece,at:at,bad) } }
            let final = word; Task { await depot.take(final,from:from,trusted:true) }
            await Task.yield(); return true
        }
    }
    private func folder() -> URL { let url = FileManager.default.temporaryDirectory.appending(path:"mesh-" + UUID().uuidString); try? FileManager.default.createDirectory(at:url,withIntermediateDirectories:true); return url }
    private func depot(_ yard:Yard,_ name:String,_ home:URL) async -> MeshDepot {
        let done = home.appending(path:"done"); try? FileManager.default.createDirectory(at:done,withIntermediateDirectories:true)
        let made = MeshDepot(home.appending(path:"parts")) { word,to,_ in await yard.pass(word,name,to) } accept:{ parcel,urls in try urls.map { let to = done.appending(path:$0.lastPathComponent); try? FileManager.default.removeItem(at:to); try FileManager.default.moveItem(at:$0,to:to); return to } }
        await made.set(.init(share:true)); await yard.put(name,made); return made
    }
    private func file(_ bytes:Int,_ home:URL,_ name:String) throws -> URL { let url = home.appending(path:name); try MeshCode.random(bytes).write(to:url); return url }

    func testManySourcesOneSpoiledAndResume() async throws {
        let yard = Yard(), homes = (0..<4).map { _ in folder() }, size = 24 * 1_048_576 + 777
        let origin = try file(size,homes[0],"m.gguf")
        var parcel = try MeshParcel.make([("m.gguf",origin)],kind:.model,title:"Tiny"); parcel.license = "apache-2.0"; parcel.sign(MeshKeys(Pocket()),"A")
        XCTAssertTrue(parcel.sound); XCTAssertEqual(parcel.count,25)
        var lie = parcel; lie.license = "mit"; XCTAssertFalse(lie.sound); XCTAssertEqual(lie.id,parcel.id)
        let a = await depot(yard,"a",homes[0]), b = await depot(yard,"b",homes[1]), c = await depot(yard,"c",homes[2])
        for (one,home) in [(a,homes[0]),(b,homes[1]),(c,homes[2])] { let url = home.appending(path:"m.gguf"); if one !== a { try FileManager.default.copyItem(at:origin,to:url) }; await one.offer(parcel,[url]); await one.start() }
        await yard.set(spoil:["c"])
        var d = await depot(yard,"d",homes[3])
        await d.start(); await d.set(near:["a","b","c"]); try await d.fetch(parcel)
        try await wait("some of it") { await (d.progress.first?.done ?? 0) > 6 << 20 }
        // The app is closed in the middle.
        await d.stop(); await yard.set(cut:["d"]); try await Task.sleep(for:.milliseconds(100))
        let before = await d.progress.first!.done
        d = await depot(yard,"d",homes[3]); let after = await d.progress.first!
        XCTAssertGreaterThan(after.done,0); XCTAssertLessThanOrEqual(after.done,before)
        await yard.set(spoil:["c"]); await d.start(); await d.set(near:["a","b","c"])
        try await wait("all of it",20) { await d.files(parcel.id) != nil }
        let final = await d.files(parcel.id)![0]
        XCTAssertEqual(try Data(contentsOf:final),try Data(contentsOf:origin))
        let served = await yard.served; XCTAssertGreaterThan(served["a"] ?? 0,1 << 20); XCTAssertGreaterThan(served["b"] ?? 0,1 << 20)
        // What is broken on disk is found and only that is fetched.
        let handle = try FileHandle(forWritingTo:final); try handle.seek(toOffset:5 << 20); try handle.write(contentsOf:Data(repeating:0,count:99)); try handle.close()
        await yard.set(); let was = await yard.served.values.reduce(0,+)
        let broken = try await d.repair(parcel.id); XCTAssertEqual(broken,1)
        try await wait("the repair",20) { await d.files(parcel.id) != nil }
        let last = await d.files(parcel.id)![0]; XCTAssertEqual(try Data(contentsOf:last),try Data(contentsOf:origin))
        let moved = await yard.served.values.reduce(0,+) - was; XCTAssertLessThan(moved,3 << 20)
    }
    func testPiecesAlreadyHereAreNotSentAgain() async throws {
        let yard = Yard(), x = folder(), y = folder(), same = MeshCode.random(8 << 20)
        let old = y.appending(path:"old.bin"), new = x.appending(path:"new.bin"); try (same + MeshCode.random(1 << 20)).write(to:old); try (same + MeshCode.random(2 << 20)).write(to:new)
        let keys = MeshKeys(Pocket()); var one = try MeshParcel.make([("old.bin",old)],kind:.library,title:"1"), two = try MeshParcel.make([("new.bin",new)],kind:.library,title:"2"); one.sign(keys,"A"); two.sign(keys,"A")
        let a = await depot(yard,"a",x), b = await depot(yard,"b",y); await a.offer(two,[new]); await b.offer(one,[old]); await a.start(); await b.start(); await b.set(near:["a"])
        try await b.fetch(two); try await wait("all of it",15) { await b.files(two.id) != nil }
        let sent = await yard.served["a"]; XCTAssertEqual(sent,2 << 20)
        let last = await b.files(two.id)![0]; XCTAssertEqual(try Data(contentsOf:last),try Data(contentsOf:new))
    }
    func testNothingIsServedWhenSharingIsOff() async throws {
        let yard = Yard(), x = folder(), y = folder(), url = try file(1 << 20,x,"p.bin")
        var parcel = try MeshParcel.make([("p.bin",url)],kind:.model,title:"P"); parcel.sign(MeshKeys(Pocket()),"A")
        let a = await depot(yard,"a",x), b = await depot(yard,"b",y); await a.offer(parcel,[url]); await a.set(.init(share:false)); await a.start(); await b.start(); await b.set(near:["a"]); try await b.fetch(parcel)
        try await Task.sleep(for:.milliseconds(700)); let sent = await yard.served["a"]; XCTAssertNil(sent)
    }
    func testLicences() {
        for good in ["apache-2.0","MIT","CC-BY-SA-4.0","cc by sa 3.0","Creative Commons Attribution Share Alike 4.0"] { XCTAssertTrue(MeshLicense.free(good),good) }
        for bad in ["","other","llama3","gemma","cc-by-nc-4.0","cc-by-nd-4.0","proprietary"] { XCTAssertFalse(MeshLicense.free(bad),bad) }
    }
}

#if os(iOS) || MESH_SKY_TESTS
import simd

extension MeshTests {
    @MainActor func testMeshSkyReconnectKeepsDirectPeerNearItsRing() throws {
        var map = MeshMap()
        map.me = "home"
        let id = "ee2200"
        map.nodes[id] = .init(id:id,near:[:],gives:.init(),steps:1,box:Data())
        map.links[id] = .multipeer
        let orbits = MeshOrbits()
        orbits.set(map)
        for _ in 0..<60 { orbits.step(1.0/60) }
        let first = try XCTUnwrap(orbits.bodies[id]?.way)
        map.nodes[id]?.steps = nil
        map.links = [:]
        orbits.set(map)
        for _ in 0..<180 { orbits.step(1.0/60) }
        XCTAssertTrue(orbits.links.isEmpty)
        XCTAssertLessThan(simd_distance(first,try XCTUnwrap(orbits.bodies[id]?.way)),0.05)
        map.nodes[id]?.steps = 1
        map.links[id] = .multipeer
        orbits.set(map)
        for _ in 0..<180 { orbits.step(1.0/60) }
        let end = try XCTUnwrap(orbits.bodies[id]?.way)
        XCTAssertEqual(acos(simd_dot(end,MeshOrbits.me)),MeshOrbits.turn(1),accuracy:0.02)
        let thread = try XCTUnwrap(MeshLook.threads(orbits,chosen:nil,ways:nil).first { $0.part.w == 0 })
        XCTAssertEqual(thread.a,orbits.place(map.me))
        XCTAssertEqual(thread.b,orbits.place(id))
        XCTAssertEqual(thread.b,SIMD4(end,MeshOrbits.ground))
    }

    @MainActor func testMeshSkyOrbitKeepsHomeAndFirstRingVisible() {
        for view:SIMD2<Float> in [[393,852],[924,942],[1024,768]] {
            for angle in 0..<12 {
                let yaw = Float(angle) * .pi / 6
                let sky = MeshLook(yaw:yaw,level:0.48,middle:0.44).sky(view.x,view.y,1,0)
                let eye = SIMD3(sky.eye.x,sky.eye.y,sky.eye.z)
                for z in 0..<12 {
                    let turn = Float(z) * .pi / 6
                    let side = SIMD3<Float>(cos(turn),0.6*sin(turn),-0.8*sin(turn))
                    let point = (MeshOrbits.me * cos(MeshOrbits.turn(1)) + side * sin(MeshOrbits.turn(1))) * MeshOrbits.ground
                    let pixel = MeshLook.point(sky,point)
                    guard pixel.z > 0, pixel.x > 40, pixel.x < view.x - 40, pixel.y > 48, pixel.y < view.y * 0.72,
                          simd_dot(point,eye-point) > 0 else {
                        XCTFail("A one-hop peer left the visible hemisphere at yaw \(yaw) on \(view)")
                        return
                    }
                }
            }
        }
    }
}
#endif

#if os(iOS)
extension MeshTests {
    @MainActor func testMeshAskSwitchKeepsDraftAndHistoryWithSelectedDevice() {
        let talk = MeshAskController.Talk("first")
        talk.turns.append(LocalTurn(role:"user",content:"Only for the first device"))
        talk.note = "answer details"
        let draft = talk.select("second",draft:"private draft")
        XCTAssertEqual(draft,"")
        XCTAssertTrue(talk.turns.isEmpty)
        XCTAssertTrue(talk.note.isEmpty)
        talk.turns.append(LocalTurn(role:"user",content:"Only for the second device"))
        XCTAssertEqual(talk.select("first",draft:"second draft"),"private draft")
        XCTAssertEqual(talk.turns.map(\.content),["Only for the first device"])
        XCTAssertEqual(talk.note,"answer details")
        XCTAssertEqual(talk.select("second",draft:""),"second draft")
        XCTAssertEqual(talk.turns.map(\.content),["Only for the second device"])
    }
}
#endif
