import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

/// Whole devices in one process: people, talks, groups, Dot, shared things and a borrowed model.
@MainActor final class MeshHubTests:XCTestCase {
    private func home() -> URL { FileManager.default.temporaryDirectory.appending(path:"hub-" + UUID().uuidString) }
    private func hub(_ name:String,_ loans:MeshHub.Loans = .init(),vault:MeshTests.Pocket = .init(),_ edit:(inout MeshSettings)->Void = { _ in }) async -> MeshHub {
        var settings = MeshSettings(), loans = loans; settings.name = name; edit(&settings)
        let kept = home(); try? FileManager.default.createDirectory(at:kept,withIntermediateDirectories:true)
        loans.accept = { _,urls in try urls.map { let to = kept.appending(path:$0.lastPathComponent); try FileManager.default.moveItem(at:$0,to:to); return to } }
        let hub = MeshHub(home(),vault:vault,settings:settings,loans:loans,beat:.milliseconds(600))
        hub.settings.on = true; await hub.settle(); return hub
    }
    @discardableResult private func join(_ a:MeshHub,_ b:MeshHub) async -> MeshLoop { let (x,y) = MeshLoop.pair(); await a.node.attach(x); await b.node.attach(y); return x }
    private func wait(_ what:String,_ limit:Double = 8,_ done:() async -> Bool) async throws {
        let end = Date() + limit
        while !(await done()) { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(20)) }
    }
    private func befriend(_ a:MeshHub,_ b:MeshHub) async throws {
        try await wait("each other") { a.map.nodes.values.contains { $0.card?.id == b.me } && b.map.nodes.values.contains { $0.card?.id == a.me } }
        XCTAssertNotNil(a.scan(b.pass)); XCTAssertNotNil(b.scan(a.pass))
        try await wait("a shared secret") { a.people[b.me]?.secret != nil && a.people[b.me]?.secret == b.people[a.me]?.secret }
    }

    func testTalkWithReceiptsReplyAndPhotoAcrossARelay() async throws {
        let a = await hub("A"), b = await hub("B"), r = await hub("R")
        await join(a,r); await join(r,b); try await befriend(a,b)
        XCTAssertEqual(a.people[b.me]?.trust,.verified); XCTAssertEqual(a.digits(a.people[b.me]!),b.digits(b.people[a.me]!))
        try a.say("hello",in:b.me)
        try await wait("the word") { b.chats[a.me]?.entries.first?.note.text == "hello" }
        try await wait("delivered") { a.chats[b.me]?.entries.first?.delivered == [b.me] }
        XCTAssertEqual(a.chats[b.me]?.entries.first?.read,[]); XCTAssertEqual(b.unread,1)
        b.open = a.me
        try await wait("read") { a.chats[b.me]?.entries.first?.read == [b.me] }
        XCTAssertEqual(b.unread,0)
        let photo = MeshCode.random(200_000)
        try b.say("",piece:.init(kind:.photo,name:"../../x.jpg",bytes:200_000,data:photo),reply:a.chats[b.me]!.entries[0].id,in:a.me)
        try await wait("the photo") { a.chats[b.me]?.entries.count == 2 }
        let got = a.chats[b.me]!.entries[1]; XCTAssertEqual(got.note.reply,a.chats[b.me]!.entries[0].id); XCTAssertNil(got.note.piece?.data); XCTAssertFalse(got.file!.contains("/"))
        XCTAssertEqual(try Data(contentsOf:a.archive.files.appending(path:got.file!)),photo)
        XCTAssertTrue(r.chats.isEmpty)
        // A large file goes in pieces.
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString + ".pdf"), big = MeshCode.random(3 << 20); try big.write(to:url)
        var parcel = try MeshParcel.make([("notes.pdf",url)],kind:.file,title:"notes.pdf"); parcel.sign(a.keys,"A")
        try a.say("",piece:.init(kind:.file,name:"notes.pdf",bytes:Int64(big.count),parcel:parcel),file:url,in:b.me)
        try await wait("the offer") { b.chats[a.me]?.entries.count == 3 }
        try await b.get(b.chats[a.me]!.entries[2])
        try await wait("the file",15) { b.chats[a.me]?.entries[2].file != nil }
        XCTAssertEqual(try Data(contentsOf:b.archive.files.appending(path:b.chats[a.me]!.entries[2].file!)),big)
        // All of it is there after the app is opened again.
        a.archive.flush(); XCTAssertEqual(a.archive.chats().first?.entries.count,3); XCTAssertEqual(a.archive.people().first?.id,b.me)
    }
    func testSmallFilesComeByThemselvesAndTheSenderSeesWhoHasThem() async throws {
        let a = await hub("A"), b = await hub("B") { $0.grab = 1 << 20 }
        await join(a,b); try await befriend(a,b)
        var told:[String] = []; b.onFile = { _,entry in told.append(entry.note.piece?.name ?? "") }
        func send(_ name:String,_ size:Int) throws -> String {
            let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString + name); try MeshCode.random(size).write(to:url)
            var parcel = try MeshParcel.make([(name,url)],kind:.file,title:name); parcel.sign(a.keys,"A")
            try a.say("",piece:.init(kind:.file,name:name,bytes:Int64(size),parcel:parcel),file:url,in:b.me); return a.chats[b.me]!.entries.last!.id
        }
        let small = try send("small.pdf",900_000)
        try await wait("the small file",15) { b.chats[a.me]?.entries.first { $0.id == small }?.file != nil }
        try await wait("the sender knows",10) { a.chats[b.me]?.entries.first { $0.id == small }?.fetched == [b.me] }
        XCTAssertEqual(told,["small.pdf"])
        // A larger one waits until it is asked for.
        let large = try send("large.pdf",3 << 20)
        try await wait("the offer") { b.chats[a.me]?.entries.contains { $0.id == large } == true }
        try await Task.sleep(for:.seconds(1)); XCTAssertNil(b.chats[a.me]?.entries.first { $0.id == large }?.file)
        XCTAssertNil(a.chats[b.me]?.entries.first { $0.id == large }?.fetched)
    }
    func testItGoesOnBehindTheLockScreenOnlyWhileItIsKept() async throws {
        var loans = MeshHub.Loans(); loans.model = { "Tiny" }
        let a = await hub("A"), b = await hub("B",loans) { $0.mind = .everyone }
        var heard:[String] = []; b.onWord = { chat,entry in heard.append(entry.note.text) }
        await join(a,b); try await befriend(a,b)
        try await wait("a mind") { a.minds.count == 1 }
        b.kept = true; b.front = false; await b.settle()
        XCTAssertTrue(b.running)
        // The line was never cut, and no model is offered that could not answer now.
        try await wait("no mind") { a.minds.isEmpty }
        try a.say("are you there",in:b.me)
        try await wait("delivered") { a.chats[b.me]?.entries.first?.delivered == [b.me] }
        XCTAssertEqual(heard,["are you there"]); XCTAssertEqual(b.unread,1)
        // Back on screen, only a chat that is open says nothing.
        b.front = true; b.open = a.me; try a.say("good",in:b.me)
        try await wait("the second") { b.chats[a.me]?.entries.count == 2 }
        XCTAssertEqual(heard.count,1)
        b.open = nil; try a.say("still there",in:b.me)
        try await wait("the third") { heard.count == 2 }
        b.front = false; b.kept = false; await b.settle()
        XCTAssertFalse(b.running)
    }
    func testOldSettingsStayAndTheBackgroundIsOffUntilChosen() throws {
        let old = try JSONDecoder().decode(MeshSettings.self,from:Data(#"{"on":true,"name":"Mia","battery":0.3}"#.utf8))
        XCTAssertTrue(old.on); XCTAssertEqual(old.name,"Mia"); XCTAssertFalse(old.keep); XCTAssertFalse(old.rouse); XCTAssertFalse(old.asked)
    }
    func testStrangerWaitsAsARequestAndBlockedPersonIsNotHeard() async throws {
        let a = await hub("A"), b = await hub("B"); await join(a,b)
        try await wait("each other") { a.map.nodes.values.first?.card != nil && b.map.nodes.values.first?.card != nil }
        let node = a.map.nodes.values.first!; a.add(node.card!,node.id,node.box); try a.say("hi, it is me",in:b.me)
        try await wait("a request") { b.requests.count == 1 }
        XCTAssertTrue(b.talks.isEmpty); try await Task.sleep(for:.milliseconds(200)); XCTAssertEqual(a.chats[b.me]?.entries[0].delivered,[])
        b.accept(a.me)
        try await wait("a talk") { b.talks.count == 1 && b.people[a.me]?.trusted == true }
        b.trust(a.me,.blocked); try await Task.sleep(for:.milliseconds(200)); try a.say("still?",in:b.me); try await Task.sleep(for:.milliseconds(400))
        XCTAssertEqual(b.chats[a.me]?.entries.count,1)
        let c = await hub("C") { $0.receive = .known }; await join(a,c)
        try await wait("c") { a.map.nodes.values.contains { $0.card?.name == "C" } }
        let other = a.map.nodes.values.first { $0.card?.name == "C" }!; a.add(other.card!,other.id,other.box); try a.say("hello?",in:c.me); try await Task.sleep(for:.milliseconds(300)); XCTAssertTrue(c.chats.isEmpty)
    }
    func testGroupWithDotAndSomeoneWhoWasAway() async throws {
        var loans = MeshHub.Loans(); loans.dot = { dot,lines in dot.name + " heard " + String(lines.last!.text.count) }
        let a = await hub("A",loans), b = await hub("B"), c = await hub("C")
        let ab = await join(a,b), ac = await join(a,c); await join(b,c)
        try await befriend(a,b); try await befriend(a,c); _ = ab
        let id = a.circle("Night shift",[b.me,c.me],dots:[.init(id:"main",name:"Dot",owner:a.me)])
        try await wait("the group") { b.chats[id]?.circle?.members.count == 3 && c.chats[id] != nil }
        try b.say("@dot what now",in:id)
        try await wait("the words of Dot everywhere") { [a,b,c].allSatisfy { $0.chats[id]?.entries.count == 2 } }
        XCTAssertEqual(c.chats[id]?.entries.last?.note.text,"Dot heard 13"); XCTAssertEqual(c.chats[id]?.entries.last?.note.dot?.name,"Dot"); XCTAssertEqual(b.chats[id]?.entries.last?.author,a.me)
        // C goes away, comes back, and gets what was said.
        c.front = false; await c.settle(); ac.close()
        try await wait("c is gone") { a.map.nodes.count == 1 && b.map.nodes.count == 1 }
        try a.say("later",in:id); try await wait("b has it") { b.chats[id]?.entries.count == 3 }
        XCTAssertEqual(c.chats[id]?.entries.count,2)
        c.front = true; await c.settle(); await join(b,c)
        try await wait("c has it") { c.chats[id]?.entries.last?.note.text == "later" }
        a.change(id) { $0.members.removeAll { $0.card.id == c.me } }
        try await wait("c is out") { c.chats[id]?.gone == true && b.chats[id]?.circle?.members.count == 2 }
        XCTAssertThrowsError(try c.say("hey",in:id))
    }
    func testBorrowedModel() async throws {
        var loans = MeshHub.Loans(); loans.model = { "Tiny" }
        loans.run = { rules,turns,limit,update in var text = ""; for word in ["one ","two ","three"] { text += word; await update(text); try await Task.sleep(for:.milliseconds(220)) }; return (text,3,0.6,"Tiny") }
        let a = await hub("A"), b = await hub("B",loans) { $0.mind = .known }, c = await hub("C"); await join(a,b); await join(b,c); try await befriend(a,b)
        try await wait("a mind") { a.minds.first?.gives.mind == "Tiny" && c.minds.count == 1 }
        var steps:[String] = []
        let out = try await a.ask(a.minds[0].id,rules:"Be kind.",turns:[.init(mine:true,text:"count")]) { text,_ in steps.append(text) }
        XCTAssertEqual(out.text,"one two three"); XCTAssertGreaterThan(steps.count,1); XCTAssertTrue(zip(steps,steps.dropFirst()).allSatisfy { $1.hasPrefix($0) })
        do { _ = try await c.ask(c.minds[0].id,rules:"",turns:[.init(mine:true,text:"x")]) { _,_ in }; XCTFail() } catch { XCTAssertEqual(error as? MeshMindWord.Refusal,.people) }
        let task = Task { try await a.ask(a.minds[0].id,rules:"",turns:[.init(mine:true,text:"count")]) { _,_ in } }
        try await wait("work") { b.hosting }; task.cancel(); try await wait("rest") { !b.hosting }
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        b.energy = .init(level:0.1,charging:false); try await wait("no mind") { a.minds.isEmpty }
        XCTAssertEqual(b.resting,.battery)
    }
    func testModelMovesFromShelfToShelf() async throws {
        let a = await hub("A") { $0.share = true }, b = await hub("B") { $0.share = true }, c = await hub("C")
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString), bytes = MeshCode.random(5 << 20); try bytes.write(to:url)
        var parcel = try MeshParcel.make([("tiny.gguf",url)],kind:.model,title:"Tiny"); parcel.license = "mit"; parcel.sign(a.keys,"A")
        await a.depot.offer(parcel,[url])
        let line = await join(a,b); try await wait("the shelf") { b.around.count == 1 }
        try await b.take(b.around[0].offer,from:b.around[0].from)
        try await wait("a copy",15) { await b.depot.files(parcel.id) != nil }
        line.close(); await join(b,c)
        try await wait("the copy is offered on") { await c.refresh(); return c.around.first?.offer.id == parcel.id }
        XCTAssertEqual(c.around[0].offer.signer?.id,a.me)
        try await c.take(c.around[0].offer,from:c.around[0].from); try await wait("a second copy",15) { await c.depot.files(parcel.id) != nil }
        let final = await c.depot.files(parcel.id)!; XCTAssertEqual(try Data(contentsOf:final[0]),bytes)
        XCTAssertGreaterThan(c.moved.in,5 << 20)
        var other = parcel; other.license = "llama3"; do { try await c.take(MeshOffer(other,part:1),from:[]); XCTFail() } catch {}
    }

    /// The internet of one device for the tunnel of another, by the terms of its owner.
    func testInternetIsSharedOnlyByTheTermsOfTheOwner() async throws {
        final class Count { var n = Int64(0) }
        let count = Count(); var loans = MeshHub.Loans(); loans.home = true; loans.given = { count.n }; loans.give = { count.n += $0 }
        let mine = MeshTests.Pocket(), a = await hub("A",vault:mine), b = await hub("B",loans) { $0.terms.on = true; $0.terms.quota = 3000 }
        await join(a,b); try await befriend(a,b)
        try await wait("the offer") { a.map.nodes.values.contains { $0.exit != nil } }
        // The tunnel is a node of its own, with the same person behind it.
        var policy = MeshPolicy(); policy.name = "A"
        let node = MeshNode(keys:MeshKeys(mine,part:NetBrief.part),policy:policy,folder:nil,beat:.milliseconds(500)), stranger = MeshNode(keys:MeshKeys(MeshTests.Pocket()),policy:policy,folder:nil,beat:.milliseconds(500))
        let got = MeshTests.Box(), one = NetClient(node,wish:NetWish(),trust:[b.me:true],home:true) { for p in $0 { got.add(.letter(.init(card:MeshCard(name:"",key:Data()),body:Data(NetPacket(p)!.body.dropFirst(8))),id:"",from:"")) } }
        var wish = NetWish(); wish.people = .everyone; let two = NetClient(stranger,wish:wish,trust:[:],home:true) { _ in }
        for (n,c) in [(node,one),(stranger,two)] { let (x,y) = MeshLoop.pair(); await n.start(); await c.start(); await n.attach(x); await b.node.attach(y) }
        try await wait("let in") { await one.report().exits.first?.ready == true }; try await wait("not let in") { await two.report().exits.first?.refused == NetFrame.Refusal.people.rawValue }
        XCTAssertEqual(b.guests,1)
        await one.take([NetPacket(from:NetStack.me,to:NetHost("127.0.0.1")!,kind:1,body:[8,0,0,0,1,1,0,1] + Array("hello".utf8)).bytes])
        try await wait("an answer") { !got.got.isEmpty }
        // A name of this machine, asked until the day is used up.
        let ask = Data([9,9,1,0,0,1,0,0,0,0,0,0,9]) + Data("localhost".utf8) + Data([0,0,1,0,1])
        for n in 0..<80 { await one.take([NetPacket.udp(NetStack.me,5000 + n,NetStack.server,53,ask)]) }
        try await wait("the end of the day") { count.n >= 3000 }
        try await wait("no more") { let r = await one.report().exits.first; return r?.refused == NetFrame.Refusal.spent.rawValue || r?.ready != true }
        await one.stop(); await two.stop()
    }
    /// What is written to a chain in one hub becomes final in all that follow it.
    func testChainsOfHubs() async throws {
        let a = await hub("A"), b = await hub("B"); await join(a,b); try await befriend(a,b)
        let id = try a.chain.make(.open,name:"Works",about:"",keepers:[]); let entry = try a.chain.write(.record(.init(kind:.statement,title:"hello")),to:id)
        try await wait("found") { b.chain.found[id] != nil }; try b.chain.join(b.chain.found[id]!.genesis,light:false)
        try await wait("final",20) { if case .final = b.chain.chains[id]?.book.standing(entry.id) { true } else { false } }
    }
}
