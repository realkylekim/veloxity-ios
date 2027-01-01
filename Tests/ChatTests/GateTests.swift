import CryptoKit
import Network
import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

/// The gateway from the packets of an app to a real server on this machine, and back, through nodes that only pass it on.
final class GateTests:XCTestCase {
    /// The app and its system: a small TCP of its own, that speaks to the tunnel in raw packets and may lose some.
    final class App:@unchecked Sendable {
        final class Line { var una:UInt32, nxt:UInt32, got:UInt32 = 0, window = 0, out = Data(), took = Data(), open = false, over = false, reset = false, end = false, endSent = false, before:UInt32 = 0; init(_ n:UInt32) { una = n; nxt = n &+ 1 } }
        let lock = NSLock(), me = NetStack.me; var lines:[Int:Line] = [:], port = 50_000, others:[NetPacket] = [], loss = 0.0, to:(host:NetHost,port:Int) = (NetHost("127.0.0.1")!,1)
        var send:(@Sendable ([Data])->Void)?
        private var clock:Task<Void,Never>?
        init() { clock = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for:.milliseconds(150)); self?.again() } } }
        deinit { clock?.cancel() }
        private func lost() -> Bool { loss > 0 && Double.random(in:0...1) < loss }
        private func out(_ p:Int,_ l:Line,_ seq:UInt32,_ flags:UInt8,_ options:[UInt8] = [],_ data:Data = Data()) { guard !lost() else { return }; send?([NetPacket.tcp(me,p,to.host,to.port,seq:seq,ack:l.got,flags:flags,window:flags & 2 != 0 ? 65535 : 4096,options:options,data:data)]) }
        func open() -> Int { lock.withLock { port += 1; let l = Line(.random(in:0 ... .max)); lines[port] = l; out(port,l,l.una,2,[2,4,0x05,0x50,1,3,3,6]); return port } }
        func say(_ p:Int,_ data:Data,end:Bool = false) { lock.withLock { guard let l = lines[p] else { return }; l.out += data; l.end = end; push(p,l) } }
        private func push(_ p:Int,_ l:Line) {
            guard l.open else { return }
            while true { let fly = Int(l.nxt &- l.una) - (l.endSent ? 1 : 0), many = min(1360,l.out.count - fly,l.window - fly); guard many > 0, !l.endSent else { break }; let at = l.out.startIndex + fly; out(p,l,l.nxt,24,[],Data(l.out[at..<at + many])); l.nxt &+= UInt32(many) }
            if l.end, !l.endSent, Int(l.nxt &- l.una) == l.out.count { out(p,l,l.nxt,17); l.nxt &+= 1; l.endSent = true }
        }
        private func again() { lock.withLock { for (p,l) in lines where !l.reset { if !l.open { out(p,l,l.una,2,[2,4,0x05,0x50,1,3,3,6]) } else if l.una != l.nxt, l.before != l.una { l.before = l.una } else if l.una != l.nxt { l.nxt = l.una; l.endSent = false; push(p,l) } } } }
        func take(_ all:[Data]) { lock.withLock { for one in all { guard let packet = NetPacket(one), packet.sound, !lost() else { continue }; guard let s = packet.segment, let ports = packet.ports, let l = lines[ports.to] else { others.append(packet); continue }
            if s.flags & 4 != 0 { l.reset = true; continue }
            if s.flags & 2 != 0 { l.got = s.seq &+ 1; l.una &+= l.open ? 0 : 1; l.open = true; l.window = s.window; out(ports.to,l,l.nxt,16); push(ports.to,l); continue }
            let ahead = s.ack &- l.una
            if ahead > 0, ahead <= l.nxt &- l.una { l.out = Data(l.out.dropFirst(Int(ahead))); l.una = s.ack }
            l.window = s.window << 7
            var data = Data(s.data), end = s.flags & 1 != 0; let had = !data.isEmpty || end
            if s.seq != l.got { let old = l.got &- s.seq; if old < 1 << 30 { data = Data(data.dropFirst(Int(old))); if Int(old) > s.data.count { end = false } } else { data = Data(); end = false } }
            l.took += data; l.got &+= UInt32(data.count); if end, !l.over { l.over = true; l.got &+= 1 }
            if had { out(ports.to,l,l.nxt,16) }
            push(ports.to,l) } } }
        func read(_ p:Int) -> (Data,over:Bool,reset:Bool,open:Bool) { lock.withLock { let l = lines[p]!; return (l.took,l.over,l.reset,l.open) } }
        var rest:[NetPacket] { lock.withLock { others } }
    }
    struct Share { let node:MeshNode, exit:NetExit, name:String }
    private func node(_ name:String,_ sign:MeshExitSign? = nil) -> MeshNode { var p = MeshPolicy(); p.name = name; p.exit = sign; return MeshNode(keys:MeshKeys(MeshTests.Pocket()),policy:p,folder:nil,beat:.milliseconds(500)) }
    private func share(_ name:String,_ edit:(inout NetTerms)->Void = { _ in },why:NetFrame.Refusal? = nil,delay:Int = 2) async -> Share {
        let n = node(name,.init(way:.wifi,free:4,delay:delay,speed:80,six:true,battery:10)), exit = NetExit(inner:true) { data,who in _ = await n.pass(data,to:who,bulk:data.count > 20_000) }
        var terms = NetTerms(); terms.on = true; terms.people = .everyone; edit(&terms); await exit.set(terms)
        Task { for await event in n.events { if case .letter(let inner,_,let from) = event { await exit.take(NetFrame.read(inner.body),from:from,why:why) } } }
        await n.start(); return Share(node:n,exit:exit,name:name)
    }
    private func client(_ app:App,_ edit:(inout NetWish)->Void = { _ in }) async -> (MeshNode,NetClient) {
        let n = node("client"); var wish = NetWish(); wish.people = .everyone; edit(&wish)
        let c = NetClient(n,wish:wish,trust:[:],home:true) { app.take($0) }
        let (stream,into) = AsyncStream<[Data]>.makeStream(); app.send = { into.yield($0) }; Task { for await packets in stream { await c.take(packets) } }
        await n.start(); await c.start(); return (n,c)
    }
    private func join(_ a:MeshNode,_ b:MeshNode) async -> MeshLoop { let (x,y) = MeshLoop.pair(); await a.attach(x); await b.attach(y); return x }
    private func wait(_ what:String,_ limit:Double = 15,_ done:() async -> Bool) async throws { let end = Date() + limit; while !(await done()) { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(20)) } }
    private final class Kept:@unchecked Sendable { private let lock = NSLock(); private var all:[NWConnection] = []; func keep(_ c:NWConnection) { lock.withLock { all.append(c) } } }
    /// A connection that nobody holds is cut off in the middle.
    private let kept = Kept()
    /// Says back what it hears, over TCP and UDP.
    private func echo(_ kind:NWParameters) async throws -> (NWListener,Int) {
        let l = try NWListener(using:kind), udp = kind.defaultProtocolStack.transportProtocol is NWProtocolUDP.Options
        l.newConnectionHandler = { [kept] c in
            kept.keep(c)
            c.start(queue:.global())
            @Sendable func next() { if udp { c.receiveMessage { d,_,_,e in if let d { c.send(content:d,completion:.contentProcessed { _ in }) }; if e == nil { next() } } } else { c.receive(minimumIncompleteLength:1,maximumLength:65536) { d,_,over,e in if let d { c.send(content:d,completion:.contentProcessed { _ in if !over { next() } }) }; if over { c.send(content:nil,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { _ in }) } else if d == nil, e == nil { next() } } } }
            next()
        }
        l.start(queue:.global()); try await wait("server") { l.port.map { $0.rawValue != 0 } ?? false }
        return (l,Int(l.port!.rawValue))
    }
    private func noise(_ n:Int) -> Data { var g = SystemRandomNumberGenerator(); return Data((0..<n / 8).flatMap { _ in withUnsafeBytes(of:g.next()) { Array($0) } }) }

    func testPacketsAndPlaces() throws {
        for (a,b) in [("1.2.3.4","5.6.7.8"),("2001:db8::1","2606:4700::1111")] {
            let from = NetHost(a)!, to = NetHost(b)!, raw = NetPacket.tcp(from,1234,to,443,seq:7,ack:9,flags:24,window:500,data:Data("odd".utf8)), p = try XCTUnwrap(NetPacket(raw)), s = try XCTUnwrap(p.segment)
            XCTAssertTrue(p.sound); XCTAssertEqual(p.to,to); XCTAssertEqual(Data(s.data),Data("odd".utf8)); XCTAssertEqual(s.seq,7); XCTAssertEqual(p.ports?.to,443)
            var bad = raw; bad[bad.count - 1] ^= 1; XCTAssertFalse(NetPacket(bad)!.sound); XCTAssertNil(NetPacket(raw.dropLast()))
            XCTAssertTrue(NetPacket(NetPacket.udp(from,1,to,2,Data([1,2,3])))!.sound)
        }
        var piece = NetPacket.udp(NetHost("1.2.3.4")!,1,NetHost("5.6.7.8")!,2,Data()); piece[6] = 0x20; XCTAssertNil(NetPacket(piece))
        for inner in ["10.1.1.1","192.168.1.1","172.20.0.1","127.0.0.1","169.254.1.1","224.0.0.251","fe80::1","fd00::1","::1","::ffff:192.168.0.1","64:ff9b::a00:1"] { XCTAssertTrue(NetHost(inner)!.inner,inner) }
        for outer in ["1.1.1.1","172.32.0.1","2606:4700::1111","::ffff:8.8.8.8"] { XCTAssertFalse(NetHost(outer)!.inner,outer) }
        let all:[NetFrame] = [.ask,.no(.spent),.probe(7),.open(1,NetHost("1.1.1.1")!,443),.data(1,9,Data("x".utf8)),.ack(1,2,3),.end(1,4),.datagram(2,NetHost("::2")!,53,Data([1])),.name(3,Data([2])),.ping(4,NetHost("1.1.1.1")!,Data([0,1,0,2]))]
        XCTAssertEqual(NetFrame.read(NetFrame.pack(all)),all)
        for _ in 0..<300 { var junk = NetFrame.pack(all); for _ in 0..<4 { junk[.random(in:1..<junk.count)] = .random(in:0...255) }; _ = NetFrame.read(junk); _ = NetPacket(junk); _ = NetName.read(junk) }
    }
    func testRules() {
        let rules = [NetRule(what:"ads.example.com",way:.block),NetRule(what:"*.example.com",way:.direct),NetRule(what:"9.9.0.0/16",way:.direct)], h = NetHost("8.8.8.8")!
        XCTAssertEqual(NetRule.way(rules,h,"x.ads.example.com",.all),.block); XCTAssertEqual(NetRule.way(rules,h,"example.com",.all),.direct); XCTAssertEqual(NetRule.way(rules,h,"notexample.com",.all),.mesh)
        XCTAssertEqual(NetRule.way(rules,NetHost("9.9.9.9")!,nil,.all),.direct); XCTAssertEqual(NetRule.way(rules,h,nil,.listed),.direct)
    }
    /// Three steps to the exit, four streams at once, and an app side that loses one packet in fifty.
    func testStreamsThroughRelaysKeepEveryByte() async throws { try await streams(0) }
    func testStreamsKeepEveryByteWhenPacketsAreLost() async throws { try await streams(0.02) }
    private func streams(_ loss:Double) async throws {
        let (server,port) = try await echo(.tcp), app = App(); app.to.port = port; app.loss = loss
        let exit = await share("exit"), b = node("b"), c = node("c"); await b.start(); await c.start()
        let (n,client) = await client(app); _ = await join(n,b); _ = await join(b,c); _ = await join(c,exit.node)
        try await wait("an exit") { await client.report().exits.first?.ready == true }
        let report = await client.report(); XCTAssertEqual(report.exits[0].steps,3)
        let data = noise(600_000), began = Date(), ids = (0..<4).map { _ in app.open() }
        for id in ids { app.say(id,data,end:true) }
        try await wait("everything back",18) { ids.allSatisfy { app.read($0).over } }
        for id in ids { XCTAssertEqual(app.read(id).0,data); XCTAssertFalse(app.read(id).reset) }
        print("GATE \(ids.count * data.count * 2) bytes in \(Date().timeIntervalSince(began)) s")
        try await wait("streams closed") { await client.report().streams == 0 }
        let suite = await client.report().suite; XCTAssertNotNil(suite); let count = await exit.exit.up; XCTAssertEqual(count,Int64(ids.count * data.count))
        server.cancel()
    }
    func testDatagramsNamesAndPings() async throws {
        let (server,port) = try await echo(.udp), app = App(), exit = await share("exit"), (n,client) = await client(app); _ = await join(n,exit.node)
        try await wait("an exit") { await client.report().exits.first?.ready == true }
        let here = NetHost("127.0.0.1")!
        await client.take([NetPacket.udp(NetStack.me,4000,here,port,Data("quic".utf8))])
        try await wait("the datagram") { app.rest.contains { $0.kind == 17 && $0.ports?.from == port && $0.body.dropFirst(8).elementsEqual(Data("quic".utf8)) } }
        await client.take([NetPacket(from:NetStack.me,to:here,kind:1,body:[8,0,0,0,0x12,0x34,0,1] + Array("hello".utf8)).bytes])
        try await wait("the echo") { app.rest.contains { $0.kind == 1 && $0.body[0] == 0 && Array($0.body[4..<8]) == [0x12,0x34,0,1] && $0.body.dropFirst(8).elementsEqual(Data("hello".utf8)) } }
        // The system knows this name by itself, so no network is asked.
        let ask = Data([9,9,1,0,0,1,0,0,0,0,0,0,9]) + Data("localhost".utf8) + Data([0,0,1,0,1])
        await client.take([NetPacket.udp(NetStack.me,4001,NetStack.server,53,ask)])
        try await wait("the name") { app.rest.contains { $0.ports?.from == 53 && NetName.read(Data($0.body.dropFirst(8))).contains { $0.0 == here && $0.1 == "localhost" } } }
        server.cancel()
    }
    func testNothingLeaksWithoutAnExitAndAnotherTakesOver() async throws {
        let (server,port) = try await echo(.tcp), app = App(); app.to.port = port
        let (n,client) = await client(app)
        let early = app.open(); try await Task.sleep(for:.milliseconds(600)); XCTAssertFalse(app.read(early).open); XCTAssertTrue(app.rest.isEmpty)
        let one = await share("one"), two = await share("two",delay:30), x = await join(n,one.node); _ = await join(n,two.node)
        // The app has asked again by itself in the meantime.
        try await wait("the early stream") { app.read(early).open }
        try await wait("both") { await client.report().exits.filter(\.ready).count == 2 }
        await client.set({ var w = NetWish(); w.people = .everyone; w.spread = false; return w }(),trust:[:])
        let main = await client.report().exits.first { $0.main }?.name
        let id = app.open(); app.say(id,Data("a".utf8)); try await wait("the answer") { app.read(id).0 == Data("a".utf8) }
        if main == "one" { x.close(); await one.node.stop() } else { await two.node.stop() }
        try await wait("the app is told") { app.read(id).reset }
        try await wait("the other") { let r = await client.report(); return r.exits.contains { $0.main && $0.ready && $0.name != main } }
        let new = app.open(); app.say(new,Data("b".utf8)); try await wait("the answer there") { app.read(new).0 == Data("b".utf8) }
        await one.node.stop(); await two.node.stop(); try await wait("none") { await client.report().exits.isEmpty }
        let dead = app.open(); try await Task.sleep(for:.milliseconds(500)); XCTAssertFalse(app.read(dead).open)
        server.cancel()
    }
    func testOwnerDecides() async throws {
        let app = App(), no = await share("no",why:.people), off = await share("off",{ $0.on = false }), (n,client) = await client(app)
        _ = await join(n,no.node); _ = await join(n,off.node)
        try await wait("two refusals") { Set(await client.report().exits.compactMap(\.refused)) == [NetFrame.Refusal.people.rawValue,NetFrame.Refusal.off.rawValue] }
        let one = await no.exit.count, two = await off.exit.count; XCTAssertEqual(one + two,0)
        // Someone who has not asked is not served, and the home of the owner stays closed.
        let ear = Ear(), exit = NetExit { data,_ in ear.add(NetFrame.read(data)) }; var terms = NetTerms(); terms.on = true; terms.most = 1; await exit.set(terms)
        await exit.take([.open(1,NetHost("1.1.1.1")!,443)],from:"x",why:nil); try await wait("no") { ear.all == [.no(.broken)] }
        await exit.take([.ask,.open(1,NetHost("192.168.1.1")!,80),.open(2,NetHost("1.1.1.1")!,25)],from:"x",why:nil); try await wait("closed") { ear.all.contains(.closed(1)) && ear.all.contains(.closed(2)) }
        await exit.take([.ask],from:"y",why:nil); try await wait("full") { ear.all.contains(.no(.full)) }
        await exit.close()
    }
    final class Ear:@unchecked Sendable { private let lock = NSLock(); private var got:[NetFrame] = []; func add(_ f:[NetFrame]) { lock.withLock { got += f } }; var all:[NetFrame] { lock.withLock { got } } }
}
