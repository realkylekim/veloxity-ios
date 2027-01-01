import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

/// Letters between places that are never connected at the same moment.
final class DtnTests:XCTestCase {
    private struct Peer { let node:MeshNode, keys:MeshKeys, box = MeshTests.Box() }
    private func peer(_ name:String,folder:URL? = nil,_ edit:(inout MeshPolicy)->Void = { _ in }) async -> Peer {
        var policy = MeshPolicy(); policy.name = name; edit(&policy)
        let keys = MeshKeys(MeshTests.Pocket()), one = Peer(node:MeshNode(keys:keys,policy:policy,folder:folder,beat:.milliseconds(400)),keys:keys), box = one.box
        Task { for await event in one.node.events { box.add(event) } }
        await one.node.start(); return one
    }
    private func wait(_ what:String,_ limit:Double = 8,_ done:() async -> Bool) async throws { let end = Date() + limit; while !(await done()) { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(20)) } }
    /// Two devices are near each other until `done`, then they part.
    private func meeting(_ a:Peer,_ b:Peer,_ what:String,_ done:() async -> Bool) async throws {
        let (x,y) = MeshLoop.pair(); await a.node.attach(x); await b.node.attach(y)
        try await wait(what,8,done); x.close()
        try await wait("parted") { a.box.map.links[b.keys.now.address] == nil && b.box.map.links[a.keys.now.address] == nil }
    }
    private func send(_ text:Data,_ from:Peer,_ to:Peer,_ id:String,_ post:MeshPost = .init()) async throws -> MeshNode.Fate { try await from.node.send(text,id:id,to:to.keys.now.address,box:to.keys.now.open,waits:true,post:post) }

    /// The example of RFC 9173, Appendix A.1, byte for byte, and the check values of both sums.
    func testBundlesAreThoseOfTheStandard() throws {
        let known = Data(hex:"9f88070000820282010282028202018202820201820018281a000f424085010100005823526561647920746f2067656e657261746520612033322d62797465207061796c6f6164ff")!
        let one = try Bundle7(known)
        XCTAssertEqual(one.to,.ipn(1,2)); XCTAssertEqual(one.from,.ipn(2,1)); XCTAssertEqual(one.life,1_000_000); XCTAssertEqual(one.count,40)
        XCTAssertEqual(String(decoding:one.payload,as:UTF8.self),"Ready to generate a 32-byte payload"); XCTAssertEqual(one.data,known)
        XCTAssertEqual(BundleSum.short(Data("123456789".utf8)),0x906e); XCTAssertEqual(BundleSum.long(Data("123456789".utf8)),0xe306_9283)
        for check in [UInt64(0),1,2] {
            var made = Bundle7(to:.dtn("a","letter"),from:.dtn("b","7"),made:5,life:9000,payload:MeshCode.random(5000)); made.check = check; made.age = 70; made.hops = (30,2); made.last = .dtn("c","")
            let back = try Bundle7(made.data); XCTAssertEqual(back,made); XCTAssertEqual(back.hops?.done,2)
            let parts = made.cut(1200); XCTAssertEqual(parts.count,5); XCTAssertEqual(Bundle7.join(parts.shuffled())?.payload,made.payload); XCTAssertNil(Bundle7.join(Array(parts.dropLast())))
            guard check > 0 else { continue }
            var bad = made.data; bad[bad.count / 2] ^= 1; XCTAssertThrowsError(try Bundle7(bad)); bad = made.data; bad[8] ^= 1; XCTAssertThrowsError(try Bundle7(bad))
        }
        for cut in 0..<known.count { XCTAssertThrowsError(try Bundle7(known.prefix(cut))) }
        for _ in 0..<3000 { _ = try? Bundle7(MeshCode.random(Int.random(in:1..<90))) }
    }
    /// A letter goes through two people who only ever meet one other person at a time, and every copy is gone in the end.
    func testAMovingDeviceTakesItAcross() async throws {
        let a = await peer("A"), b = await peer("B"), c = await peer("C"), d = await peer("D")
        let fate = try await send(Data("are you safe".utf8),a,d,"1"); XCTAssertEqual(fate,.waiting)
        try await meeting(a,b,"with the first") { b.box.map.held == 1 }
        XCTAssertEqual(a.box.map.mail.first?.given,1)
        try await meeting(b,c,"with the second") { c.box.map.held == 1 }
        try await meeting(c,d,"arrived") { d.box.got == ["are you safe"] && c.box.map.held == 0 }
        XCTAssertEqual(c.box.map.helped,1)
        // The other carrier comes too late: nothing arrives twice, and it learns that it can let go.
        try await meeting(b,d,"let go") { b.box.map.held == 0 }; XCTAssertEqual(d.box.got.count,1)
        try await meeting(b,a,"the sender knows") { a.box.map.mail.isEmpty }
    }
    /// The first pieces go with one carrier and the rest with another.
    func testPiecesAndClassesThroughShortMeetings() async throws {
        let a = await peer("A"), b = await peer("B"), c = await peer("C"), big = MeshCode.random(300_000)
        _ = try await send(big,a,c,"big",.init(sort:.bulk)); _ = try await send(Data("later".utf8),a,c,"n"); _ = try await send(Data("help".utf8),a,c,"u",.init(sort:.urgent))
        try await meeting(a,b,"all with the carrier") { b.box.map.held == 3 && b.box.map.weight > 300_000 }
        try await meeting(b,c,"all of it") { c.box.got.count == 3 }
        XCTAssertEqual(Array(c.box.got.prefix(2)),["help","later"]); XCTAssertEqual(c.box.raw.last,big)
        try await meeting(b,c,"empty") { b.box.map.held == 0 }
    }
    func testTimeRunsOutOnTheWay() async throws {
        let a = await peer("A"), b = await peer("B"), c = await peer("C")
        _ = try await send(Data("lunch?".utf8),a,c,"1",.init(life:2)); _ = try await send(Data("home".utf8),a,c,"2")
        try await meeting(a,b,"with the carrier") { b.box.map.held == 2 }
        try await wait("one is over") { b.box.map.held == 1 && a.box.map.mail.count == 1 }
        try await meeting(b,c,"the other") { c.box.got == ["home"] }
    }
    /// Two towns, each with a room of its own, become one.
    func testRoomsCatchUpWhenNetworksMeet() async throws {
        let all:(inout MeshPolicy)->Void = { $0.room = true }
        let a = await peer("A",all), b = await peer("B",all), c = await peer("C",all), d = await peer("D",all)
        for (x,y) in [(a,b),(c,d)] { let (p,q) = MeshLoop.pair(); await x.node.attach(p); await y.node.attach(q) }
        try await wait("two towns") { a.box.map.links.count == 1 && c.box.map.links.count == 1 }
        try await a.node.shout(Data("water at the school".utf8),id:"w"); try await d.node.shout(Data("bridge is closed".utf8),id:"b")
        try await wait("each town") { b.box.room == ["water at the school"] && c.box.room == ["bridge is closed"] }
        let (p,q) = MeshLoop.pair(); await b.node.attach(p); await c.node.attach(q)
        try await wait("everyone knows both") { Set(a.box.room) == ["bridge is closed"] && Set(b.box.room).count == 2 && Set(c.box.room).count == 2 && d.box.room == ["water at the school"] }
        try await Task.sleep(for:.seconds(1)); XCTAssertEqual(b.box.room.count,2); XCTAssertEqual(d.box.room.count,1)
    }
    func testTheStoreKeepsItsRules() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString), key = MeshCode.random(16), lock = MeshCode.hash(key)
        func make(_ id:String,_ size:Int,_ sort:MeshPost.Class,to:String = "far") -> Bundle7 { Bundle7(MeshPacket(id:id,from:"me",to:to,hops:8,born:0,waits:true,body:MeshCode.random(size)),.init(sort:sort),lock:lock) }
        var store = BundleStore(folder)
        XCTAssertNotNil(store.keep(make("1",10_000,.bulk),mine:false,by:"x",within:100_000))
        XCTAssertNil(store.keep(make("2",30_000,.bulk),mine:false,by:"x",within:100_000),"too large for the room there is")
        for n in 0..<8 { _ = store.keep(make("n\(n)",9_000,.normal),mine:false,by:"x",within:100_000) }
        XCTAssertLessThanOrEqual(store.bytes,50_000,"one neighbour does not fill it"); 
        for n in 0..<8 { _ = store.keep(make("u\(n)",20_000,.urgent),mine:false,by:"y\(n)",within:100_000) }
        XCTAssertLessThanOrEqual(store.bytes,100_000); XCTAssertTrue(store.all.values.allSatisfy { $0.sort == 2 },"urgent ones take the place")
        let one = store.all.values.first!
        XCTAssertFalse(store.settle(BundleKey(id:one.id,key:MeshCode.random(16))),"nobody can make it disappear without having read it")
        store.save(); XCTAssertEqual(BundleStore(folder).all.count,store.all.count)
        XCTAssertTrue(store.settle(BundleKey(id:one.id,key:key))); XCTAssertNil(store.all[one.key]); XCTAssertEqual(store.helped,1)
        // A proof made up before the letter came does not hold it back.
        let late = make("late",100,.normal); _ = store.settle(BundleKey(id:BundleStore.id(late)!,key:MeshCode.random(16))); XCTAssertNotNil(store.keep(late,mine:true,by:"",within:100_000))
        let old = store.all.count; var gone = make("old",100,.normal); gone.age = gone.life; XCTAssertNil(store.keep(gone,mine:true,by:"",within:100_000)); XCTAssertEqual(store.all.count,old)
    }
}
