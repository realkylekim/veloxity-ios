import CryptoKit
import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

/// The Bitchat side, against bytes the original project publishes and against itself.
final class BitchatTests:XCTestCase {
    /// Two ends in one process. Notifications may be cut anywhere, as Bluetooth does.
    final class Wire:BitLink,@unchecked Sendable {
        let id = UUID(), limit:Int; var to:(@Sendable (Data)->Void)?
        init(_ limit:Int) { self.limit = limit }
        func send(_ data:Data) { XCTAssertLessThanOrEqual(data.count,limit); to?(data) }
    }
    final class Ear:@unchecked Sendable {
        private let lock = NSLock(); private var _said:[String] = [], _whispered:[(String,BitLine)] = [], _fates:[String:BitLine.Fate] = [:], _peers:[BitPeer] = []
        func add(_ e:BitMesh.Event) { lock.withLock { switch e { case .said(let l): if l.from != nil { _said.append(l.text) }; case .whispered(let w,let l): _whispered.append((w,l)); case .fate(let m,let f): _fates[m] = f; case .peers(let p): _peers = p } } }
        var said:[String] { lock.withLock { _said } }; var whispered:[(String,BitLine)] { lock.withLock { _whispered } }; var fates:[String:BitLine.Fate] { lock.withLock { _fates } }; var peers:[BitPeer] { lock.withLock { _peers } }
    }
    struct One { let mesh:BitMesh, me:BitSelf, ear = Ear() }
    private func one(_ name:String) async -> One {
        let me = BitSelf(MeshTests.Pocket()), out = One(mesh:BitMesh(me,name:name,relay:true),me:me), ear = out.ear
        Task { for await event in out.mesh.events { ear.add(event) } }
        await out.mesh.start(); return out
    }
    private func join(_ a:One,_ b:One,_ limit:Int = 185,cut:Bool = false) async {
        let x = Wire(limit), y = Wire(limit)
        // One line at a time, in order.
        func pump(_ mesh:BitMesh,_ link:UUID,_ whole:Bool) -> @Sendable (Data)->Void {
            let (stream,into) = AsyncStream<Data>.makeStream()
            Task { for await data in stream { if whole { await mesh.take(data,from:link,whole:true) } else { for at in stride(from:0,to:data.count,by:50) { await mesh.take(Data(data.dropFirst(at).prefix(50)),from:link,whole:false) } } } }
            return { into.yield($0) }
        }
        x.to = pump(b.mesh,y.id,true); y.to = pump(a.mesh,x.id,!cut)
        await a.mesh.attach(x); await b.mesh.attach(y)
    }
    private func wait(_ what:String,_ limit:Double = 8,_ done:() async -> Bool) async throws {
        let end = Date() + limit
        while !(await done()) { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(20)) }
    }

    func testBytesAreThoseOfTheOriginal() throws {
        let hex = "0102070000019ad20f280000000a112233445566778868656c6c6f206d657368"
        var packet = BitPacket(type:2,sender:Data(hex:"1122334455667788")!,payload:Data("hello mesh".utf8),time:1_764_460_800_000)
        XCTAssertEqual(packet.wire.hex,hex); XCTAssertEqual(BitPacket(Data(hex:hex)!),packet)
        XCTAssertEqual(BitCard.id(Data((0xa0...0xbf).map { UInt8($0) })).hex,"00e988677eecf94c")
        // What is signed is filled up, unless that would take more than one byte can say.
        XCTAssertEqual(packet.words.count,256); XCTAssertEqual(packet.words.last,224)
        packet.payload = Data(count:219); XCTAssertEqual(packet.words.count,241)
        packet.payload = Data(count:252); XCTAssertEqual(packet.words.count,512); XCTAssertEqual(packet.words.last,0xee)
        // Closed packets are filled up on the air, and read with or without that.
        let closed = BitPacket(type:0x11,sender:packet.sender,to:packet.sender,payload:Data(repeating:9,count:77))
        XCTAssertEqual(closed.wire.count,256); XCTAssertEqual(BitPacket(closed.wire)?.payload,closed.payload)
        XCTAssertNil(BitPacket(Data(hex:hex)!.dropLast())); XCTAssertNil(BitPacket(Data(count:40)))
        // The text of a private message, as the original writes it.
        let plain = Data(hex:"01000c6d73672d7665632d30303031011268656c6c6f2066726f6d2062697463686174")!, fields = BitCard.fields(Data(plain.dropFirst()))!
        XCTAssertEqual(fields[0],Data("msg-vec-0001".utf8)); XCTAssertEqual(fields[1],Data("hello from bitchat".utf8))
    }
    /// Signatures that the original project publishes for its own packets.
    func testSignaturesOfTheOriginalHold() throws {
        let text = Data(String(repeating:"the mesh is up near the north gate; relay running all evening. ",count:4).utf8), key = Data(hex:"2152f8d19b791d24453242e15f2eab6cb7cffa7b6a5ed30097960e069881db12")!
        let cases = [("0102070000019ad20f28000200fc1122334455667788","f9b6ccddb405f3b9992df38cf2a0550b46bec908d40dfebb5f55e7d92f3f33b60095dbc8b8350d2df98c1458a993966e4e40534fde442d8fb242a21859b01507"),
                     ("0102050000019ad20f2800060103112233445566778800fc01fc0003ff","ec11a4867cf7acff2923ae3c9edc2c20c83fe2ed3573df5617fab414004a8890677284569070a861411c07f46a03e9bcbc5115cf73569bb19683a6b74822bf08"),
                     ("0202060000019ad20f28000f00000105112233445566778899aabbccddeeff0002aa01020304050607bb01020304050607000000fc01fc0003ff","7a6a641c12019092d98ddee65bda93b1df3b7766a42c08e588b875501a0961b878d571bc6c7416ddfa9c5e54fcadc0010c08da23f67d789bde245c317b072706")]
        for (head,sign) in cases {
            let raw = Data(hex:head)! + text + Data(hex:sign)!, packet = try XCTUnwrap(BitPacket(raw),head)
            XCTAssertEqual(packet.payload,text); XCTAssertEqual(packet.words.count,512); XCTAssertEqual(packet.wire,raw)
            XCTAssertTrue(packet.genuine(key)); var on = packet; on.ttl -= 1; on.answer = true; XCTAssertTrue(on.genuine(key)); on.time += 1; XCTAssertFalse(on.genuine(key))
        }
        var mine = BitPacket(type:2,sender:Data(hex:"1122334455667788")!,payload:text,time:1_764_460_800_000); mine.sign(try .init(rawRepresentation:Data(repeating:0x42,count:32)))
        XCTAssertTrue(mine.genuine(key))
        let card = "0105616c6963650220a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf03202152f8d19b791d24453242e15f2eab6cb7cffa7b6a5ed30097960e069881db12"
        XCTAssertEqual(BitCard(name:"alice",noise:Data((0xa0...0xbf).map { UInt8($0) }),sign:key).bytes.hex,card)
        let full = try XCTUnwrap(BitCard(Data(hex:card + "0410aa01020304050607bb010203040506070502800306057534707275")!)); XCTAssertEqual(full.near.map(\.hex),["aa01020304050607","bb01020304050607"])
        // Three slices, taken in another order, are one packet.
        let slices = ["010203040506070800000003020102050000019ad20f280000008011223344556677886b43fc37730dbd2bc289426b306a1059fe6f3fcfbf56cc201cc698a223103fc1a7683b420627a0e47bbf",
                      "010203040506070800010003026367ab84830f3ea8769cc9f7e6b0327e775665ca3f0b7ffa9c5dbe2bd2d536dcdb9ea8190f69b6394261ed26d4bd30f4b37dcca5ae307fb5429a2f47343b0e59",
                      "01020304050607080002000302d65b3870036c0926dfff3997079771e260c59e7bdca6"].map { BitPacket(type:0x20,sender:mine.sender,payload:Data(hex:$0)!) }
        var puzzle = BitPuzzle(); XCTAssertNil(puzzle.take(slices[2])); XCTAssertNil(puzzle.take(slices[0])); XCTAssertNil(puzzle.take(slices[0]))
        let whole = try XCTUnwrap(puzzle.take(slices[1])); XCTAssertEqual(whole.payload.count,128); XCTAssertEqual(whole.ttl,0)
    }
    func testFilterNamesWhatIsThere() throws {
        let all = (0..<150).map { BitPacket(type:2,sender:Data(count:8),payload:Data("\($0)".utf8)) }, filter = try XCTUnwrap(BitFilter(BitFilter(Array(all.prefix(100))).bytes))
        XCTAssertTrue(all.prefix(100).allSatisfy(filter.has)); XCTAssertLessThan(all.suffix(50).count(where:filter.has),8)
        XCTAssertEqual(BitFilter([]).bytes.hex,"0100010702000400000001030000040001" + "03")
    }
    func testWhoComesLaterHearsWhatWasSaid() async throws {
        let a = await one("ann"), b = await one("bob"), c = await one("cy")
        await join(a,b); try await wait("neighbours") { a.ear.peers.count == 1 && b.ear.peers.count == 1 }
        await a.mesh.say("before you came"); try await wait("the word") { b.ear.said.count == 1 }
        await join(b,c); try await wait("both") { c.ear.peers.count == 2 || c.ear.peers.contains { $0.name == "bob" } }
        // The word of ann can only be believed once her announcement has come along.
        try await wait("the old word",45) { c.ear.said == ["before you came"] }
        try await Task.sleep(for:.milliseconds(300)); XCTAssertEqual(c.ear.said.count,1); XCTAssertEqual(b.ear.said.count,1)
    }
    func testCompressedPacketsAreReadAndPassedOnUnchanged() throws {
        let text = Data(String(repeating:"stars and stars ",count:40).utf8), small = try (text as NSData).compressed(using:.zlib) as Data
        let key = Curve25519.Signing.PrivateKey(), head = Data([1,2,0]) + BitPacket.be(UInt64(5)) + [4] + BitPacket.be(UInt16(small.count + 2)) + Data(count:8) + BitPacket.be(UInt16(text.count)) + small
        XCTAssertLessThan(head.count,240)
        let words = head + Data(repeating:UInt8(256 - head.count),count:256 - head.count), sign = try key.signature(for:words)
        var raw = head; raw[2] = 6; raw[11] = 6; raw += sign
        let packet = try XCTUnwrap(BitPacket(raw))
        XCTAssertEqual(packet.payload,text); XCTAssertTrue(packet.genuine(key.publicKey.rawRepresentation)); XCTAssertEqual(packet.wire,raw)
        // It says that it is small and is not.
        var lie = head; lie[23] = 9; XCTAssertNil(BitPacket(lie))
    }
    func testHandshakeProvesBothKeys() throws {
        let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
        var x = BitNoise(first:true,me:a), y = BitNoise(first:false,me:b)
        let one = try x.write(); XCTAssertEqual(one.count,32); try y.read(one)
        let two = try y.write(); XCTAssertEqual(two.count,96); try x.read(two)
        let three = try x.write(); XCTAssertEqual(three.count,64); try y.read(three)
        XCTAssertTrue(x.done && y.done); XCTAssertEqual(x.them,b.publicKey.rawRepresentation); XCTAssertEqual(y.them,a.publicKey.rawRepresentation)
        var p = x.keys(), q = y.keys()
        let first = try p.close(Data("hi".utf8)), second = try p.close(Data("there".utf8))
        XCTAssertEqual(try q.open(second),Data("there".utf8)); XCTAssertEqual(try q.open(first),Data("hi".utf8)); XCTAssertThrowsError(try q.open(first))
        XCTAssertEqual(try p.open(try q.close(Data("yes".utf8))),Data("yes".utf8))
        var z = BitNoise(first:true,me:a); _ = try z.write(); var bad = two; bad[40] ^= 1; XCTAssertThrowsError(try z.read(bad))
    }
    func testPublicAndPrivateWordsAcrossARelay() async throws {
        let a = await one("ann"), b = await one("bob"), c = await one("cy")
        await join(a,b,cut:true); await join(b,c)
        try await wait("everyone") { a.ear.peers.count == 2 && c.ear.peers.count == 2 && b.ear.peers.count == 2 }
        XCTAssertEqual(a.ear.peers.first { $0.name == "bob" }?.direct,true); XCTAssertEqual(a.ear.peers.first { $0.name == "cy" }?.direct,false)
        await a.mesh.say("hello all")
        let long = String(repeating:"漫長的句子 ",count:200); await c.mesh.say(long)
        try await wait("the public words") { b.ear.said.contains("hello all") && c.ear.said == ["hello all"] && a.ear.said == [long] }
        let to = c.me.id.hex
        await a.mesh.whisper("only for you",to:to); await a.mesh.whisper(String(repeating:"é",count:200),to:to)
        try await wait("the private words") { c.ear.whispered.count == 3 }
        XCTAssertEqual(c.ear.whispered[0].1.text,"only for you"); XCTAssertEqual(c.ear.whispered[1].1.text + c.ear.whispered[2].1.text,String(repeating:"é",count:200)); XCTAssertTrue(b.ear.whispered.isEmpty)
        let mark = c.ear.whispered[0].1.id
        try await wait("delivered") { a.ear.fates[mark] == .delivered }
        await c.mesh.read([mark],by:a.me.id.hex)
        try await wait("read") { a.ear.fates[mark] == .read }
        // Both begin at once.
        let d = await one("di"), e = await one("ed"); await join(d,e)
        try await wait("each other") { d.ear.peers.count == 1 && e.ear.peers.count == 1 }
        async let x:Void = d.mesh.whisper("from d",to:e.me.id.hex); async let y:Void = e.mesh.whisper("from e",to:d.me.id.hex); _ = await (x,y)
        try await wait("both words") { d.ear.whispered.contains { $0.1.text == "from e" } && e.ear.whispered.contains { $0.1.text == "from d" } }
    }
    func testForgedWordsAreNotShown() async throws {
        let a = await one("ann"), w = Wire(400); await a.mesh.attach(w)
        let me = BitSelf(MeshTests.Pocket()), other = BitSelf(MeshTests.Pocket())
        var hello = BitPacket(type:1,sender:me.id,payload:BitCard(name:"x",noise:me.noise.publicKey.rawRepresentation,sign:me.sign.publicKey.rawRepresentation).bytes); hello.sign(other.sign)
        await a.mesh.take(hello.wire,from:w.id,whole:true); try await Task.sleep(for:.milliseconds(50)); XCTAssertTrue(a.ear.peers.isEmpty)
        hello.time += 1; hello.sign(me.sign); await a.mesh.take(hello.wire,from:w.id,whole:true)
        try await wait("the peer") { a.ear.peers.count == 1 }
        var word = BitPacket(type:2,sender:me.id,payload:Data("lie".utf8)); await a.mesh.take(word.wire,from:w.id,whole:true)
        word.payload = Data("true".utf8); word.sign(me.sign); await a.mesh.take(word.wire,from:w.id,whole:true); await a.mesh.take(word.wire,from:w.id,whole:true)
        try await wait("the true word") { !a.ear.said.isEmpty }; XCTAssertEqual(a.ear.said,["true"])
    }
}
