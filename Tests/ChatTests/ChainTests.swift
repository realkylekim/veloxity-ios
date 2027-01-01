import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

final class ChainTests:XCTestCase {
    private func signers(_ n:Int) -> [MeshSigner] { (0..<n).map { _ in MeshSigner() } }
    private func genesis(_ keepers:[MeshSigner],_ kind:ChainGenesis.Kind = .open,supply:UInt64 = 0) -> ChainGenesis { .init(kind:kind,name:"Test",about:"",made:Int64(Date().timeIntervalSince1970 * 1000) - 60_000,keepers:keepers.map(\.name),members:[],unit:supply > 0 ? "u" : "",supply:supply) }
    private func note(_ text:String) -> ChainAct { .record(.init(kind:.statement,title:text)) }
    /// Makes one block at the first book and gives it, and all votes, to every book in the group.
    private func round(_ books:inout [ChainBook],_ keys:[MeshSigner],_ group:[Int],push:Bool = false) throws {
        guard let block = try books[group[0]].make(keys[group[0]],push:push) else { return }
        for i in group { XCTAssertEqual(books[i].add(block),.new) }
        let votes = try group.compactMap { try books[$0].vote(keys[$0]) }
        for i in group { for vote in votes { books[i].add(vote) } }
    }
    func testAnEntryWaitsThenHoldsThenIsFinal() throws {
        let keys = signers(4), author = MeshSigner(), shared = genesis(keys); var books = try keys.map { _ in try ChainBook(shared) }
        // All of them must agree on the first block.
        XCTAssertEqual(Set(books.map(\.id)).count,1)
        let entry = try ChainTx(books[0].id,author,0,note("hello"))
        for i in 0..<4 { XCTAssertTrue(try books[i].add(entry)); XCTAssertEqual(books[i].standing(entry.id),.waiting) }
        let block = try XCTUnwrap(books[1].make(keys[1])); for i in 0..<4 { books[i].add(block) }
        XCTAssertEqual(books[0].standing(entry.id),.held(1,sure:false))
        let two = try [0,1].compactMap { try books[$0].vote(keys[$0]) }; two.forEach { books[2].add($0) }; XCTAssertEqual(books[2].standing(entry.id),.held(1,sure:false))
        let more = try [2,3].compactMap { try books[$0].vote(keys[$0]) }; for i in 0..<4 { (two + more).forEach { books[i].add($0) } }
        XCTAssertEqual(books[0].standing(entry.id),.held(1,sure:true))
        // An empty block brings it to an end, and then there is nothing more to do.
        try round(&books,keys,[0,1,2,3]); XCTAssertEqual(books[3].standing(entry.id),.final(1)); XCTAssertNil(try books[0].make(keys[0]))
        XCTAssertNil(try books[0].vote(keys[0]))
        // Someone who has only the first block can check the receipt.
        let receipt = try XCTUnwrap(books[0].receipt(entry.id)), light = try ChainBook(genesis(keys),light:true)
        _ = light; let other = try ChainBook(books[0].genesis,light:true); XCTAssertTrue(other.holds(receipt))
        let forged = ChainReceipt(entry:try ChainTx(books[0].id,author,0,note("other")),header:receipt.header,place:receipt.place,line:receipt.line,votes:receipt.votes); XCTAssertFalse(other.holds(forged))
        XCTAssertFalse(other.holds(.init(entry:receipt.entry,header:receipt.header,place:receipt.place,line:receipt.line,votes:Array(receipt.votes.prefix(2)))))
    }
    /// The network falls apart and the same units are spent in both halves.
    func testSpendingTwiceAcrossASplitHoldsOnce() throws {
        let keys = signers(5), shared = genesis(keys,supply:100); var books = try keys.map { _ in try ChainBook(shared) }
        let rich = keys[0], x = MeshSigner().name, y = MeshSigner().name
        let one = try ChainTx(shared.id,rich,0,.pay(to:x,amount:100)), two = try ChainTx(shared.id,rich,0,.pay(to:y,amount:100)), honest = try ChainTx(shared.id,MeshSigner(),0,note("from the small side"))
        for i in 0..<3 { try books[i].add(one) }; for i in 3..<5 { try books[i].add(two); try books[i].add(honest) }
        for _ in 0..<2 { try round(&books,keys,[3,4]) }
        XCTAssertEqual(books[3].standing(two.id),.held(1,sure:false)); XCTAssertEqual(books[3].settled.height,0)
        // Three of five are not more than two thirds either: neither side can be sure alone.
        try round(&books,keys,[0,1,2]); XCTAssertEqual(books[0].standing(one.id),.held(1,sure:false))
        // They meet again and tell each other everything.
        let all = books.flatMap { b in b.line.compactMap { b.block($0) } }, votes = books.flatMap { b in b.ballots(b.line) }
        for i in 0..<5 { for block in all.sorted(by:{ $0.header.height < $1.header.height }) { books[i].add(block) }; votes.forEach { books[i].add($0) }; _ = try? books[i].add(one); _ = try? books[i].add(two); _ = try? books[i].add(honest) }
        XCTAssertEqual(Set(books.map(\.best)).count,1)
        for n in 0..<4 { let g = [n,(n+1)%5,(n+2)%5,(n+3)%5,(n+4)%5]; try round(&books,keys,g,push:true) }
        for book in books {
            let states = [book.standing(one.id),book.standing(two.id)]
            XCTAssertEqual(states.filter { if case .final = $0 { true } else { false } }.count,1); XCTAssertTrue(states.contains(.refused(.used)))
            XCTAssertEqual((book.last!.units[x] ?? 0) + (book.last!.units[y] ?? 0),100)
            guard case .final = book.standing(honest.id) else { return XCTFail("the honest entry was lost") }
            XCTAssertTrue(book.rivals(one))
        }
    }
    /// A split with a clear majority: that side goes on, the other one gives way.
    func testTheSmallSideGivesWay() throws {
        let keys = signers(7), shared = genesis(keys); var books = try keys.map { _ in try ChainBook(shared) }
        let a = try ChainTx(shared.id,MeshSigner(),0,note("a")), b = try ChainTx(shared.id,MeshSigner(),0,note("b"))
        for i in 0..<5 { try books[i].add(a) }; for i in 5..<7 { try books[i].add(b) }
        try round(&books,keys,[0,1,2,3,4]); try round(&books,keys,[1,0,2,3,4]); XCTAssertEqual(books[0].standing(a.id),.final(1))
        try round(&books,keys,[5,6]); XCTAssertEqual(books[5].standing(b.id),.held(1,sure:false))
        let big = books[0].line.compactMap { books[0].block($0) }, votes = books[0].ballots(books[0].line)
        for i in 5..<7 { big.forEach { books[i].add($0) }; votes.forEach { books[i].add($0) }; XCTAssertEqual(books[i].final,books[0].final); XCTAssertEqual(books[i].standing(b.id),.waiting) }
        // A block that would lie beside what is final is not taken any more.
        try books[0].add(b); XCTAssertEqual(books[5].best,books[0].best)
        try round(&books,keys,[0,1,2,3,4,5,6]); try round(&books,keys,[0,1,2,3,4,5,6]); guard case .final = books[6].standing(b.id) else { return XCTFail() }
    }
    func testWrongThingsAreRefused() throws {
        let keys = signers(1), stranger = MeshSigner(), shared = genesis(keys,.permitted,supply:5); var book = try ChainBook(shared)
        XCTAssertThrowsError(try book.add(try ChainTx(shared.id,stranger,0,note("x"))))
        try book.add(try ChainTx(shared.id,keys[0],0,.admit(stranger.name))); let first = try XCTUnwrap(book.make(keys[0])); XCTAssertEqual(book.add(first),.new)
        XCTAssertTrue(try book.add(try ChainTx(shared.id,stranger,0,note("x"))))
        var bad = try ChainTx(shared.id,stranger,1,.pay(to:keys[0].name,amount:1)); try book.add(bad)
        let block = try XCTUnwrap(book.make(keys[0])); XCTAssertEqual(block.entries.count,1)
        bad = try ChainTx(shared.id,stranger,2,note("y")); bad.proof = MeshProof(keys:bad.proof.keys,sign:Data(count:MeshSigner.proof)); XCTAssertThrowsError(try book.add(bad))
        var head = block.header; head.proof = try stranger.prove(head.id); XCTAssertEqual(book.add(ChainBlock(header:head,entries:block.entries)),.wrong)
        XCTAssertEqual(book.add(ChainBlock(header:block.header,entries:[])),.wrong)
        let leaves = (0..<7).map { Data([UInt8($0)]) }, root = MerkleTree.root(leaves)
        for i in 0..<7 { XCTAssertTrue(MerkleTree.holds(leaves[i],MerkleTree.prove(leaves,i),root)); XCTAssertFalse(MerkleTree.holds(leaves[(i + 1) % 7],MerkleTree.prove(leaves,i),root)) }
        // A keeper that is asked twice for one height answers once.
        XCTAssertNotNil(try book.vote(keys[0])); XCTAssertNil(try book.vote(keys[0]))
    }
    func testItIsAllThereAfterClosingAndCanBeginAtASnapshot() throws {
        let keys = signers(3), shared = genesis(keys), home = FileManager.default.temporaryDirectory.appending(path:"chain-" + UUID().uuidString)
        var books = try keys.indices.map { try ChainBook(shared,folder:home.appending(path:"\($0)")) }; let author = MeshSigner(); var ids:[Data] = []
        for n in 0..<6 { let entry = try ChainTx(shared.id,author,UInt64(n),note("\(n)")); ids.append(entry.id); for i in 0..<3 { try books[i].add(entry) }; try round(&books,keys,[n % 3,(n + 1) % 3,(n + 2) % 3]) }
        try round(&books,keys,[0,1,2])
        let left = try ChainTx(shared.id,author,6,note("waits")); try books[0].add(left)
        let again = try ChainBook(shared,folder:home.appending(path:"0"))
        XCTAssertEqual(again.best,books[0].best); XCTAssertEqual(again.final,books[0].final); XCTAssertEqual(again.standing(left.id),.waiting); XCTAssertEqual(again.next(author.name),7)
        // The vote it gave is remembered too.
        var twin = again; XCTAssertNil(try twin.vote(keys[0]))
        let snap = try XCTUnwrap(books[1].snapshot); var new = try ChainBook(shared); try new.begin(snap); XCTAssertEqual(new.settled.height,books[1].settled.height)
        for name in books[1].after(new.trail,100) { if let block = books[1].block(name) { new.add(block) } }; XCTAssertEqual(new.best,books[1].best)
        let few = ChainSnapshot(header:snap.header,child:snap.child,votes:Array(snap.votes.prefix(2)),state:snap.state); var strict = try ChainBook(shared); XCTAssertThrowsError(try strict.begin(few))
    }

    // Three devices and the rooms they keep, over real nodes.
    @MainActor final class Place {
        let node:MeshNode, keys = MeshKeys(MeshTests.Pocket()), room:ChainRoom
        init(_ name:String) {
            var policy = MeshPolicy(); policy.name = name
            let node = MeshNode(keys:keys,policy:policy,folder:nil,beat:.milliseconds(300)); self.node = node; let keys = keys
            room = ChainRoom(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString),signer:{ keys.me },beat:.milliseconds(200),pause:0.6) { word,to in await node.pass(MeshCode.pack(word),to:to,bulk:false) }
            room.changed = { [weak self] in guard let self else { return }; var p = policy; p.chains = room.shown; Task { await self.node.set(p) } }
            Task { [weak self] in for await event in node.events { guard let self else { return }; switch event {
                case .map(let map): room.set(near:map)
                case .letter(let inner,_,let from): if let word = MeshCode.open(ChainWord.self,inner.body) { await room.take(word,from:from,inner.card.id,key:inner.card.key,known:true) }
                default: break } } }
        }
        func go() async { await node.start(); room.start() }
        func final(_ id:Data,_ entry:Data) -> Bool { if case .final = room.chains[id]?.book.standing(entry) { true } else { false } }
    }
    @MainActor private func wait(_ what:String,_ limit:Double = 20,_ done:() -> Bool) async throws { let end = Date() + limit; while !done() { guard Date() < end else { XCTFail("waited for: " + what); throw MeshFault.unreachable }; try await Task.sleep(for:.milliseconds(30)) } }
    @MainActor private func join(_ a:Place,_ b:Place) async -> MeshLoop { let (x,y) = MeshLoop.pair(); await a.node.attach(x); await b.node.attach(y); return x }
    @MainActor func testDevicesKeepAChainTogetherAcrossASplit() async throws {
        let a = Place("a"), b = Place("b"), c = Place("c"), reader = Place("reader"); for one in [a,b,c,reader] { await one.go() }
        let line = await join(a,b); _ = await join(b,c); _ = await join(c,reader)
        let id = try a.room.make(.open,name:"Works",about:"",keepers:[b.keys.me.name,c.keys.me.name])
        // The others find it by themselves and join.
        for one in [b,c,reader] { try await wait("found") { one.room.found[id] != nil }; try one.room.join(one.room.found[id]!.genesis,light:one === reader) }
        let first = try b.room.write(.record(.init(kind:.file,title:"plan.pdf",digest:MeshCode.hash(Data("x".utf8)))),to:id)
        try await wait("final everywhere") { [a,b,c].allSatisfy { $0.final(id,first.id) } }
        try await wait("the light one follows") { reader.room.chains[id]!.book.settled.height >= 1 }
        await reader.room.prove(first.id,in:id); try await wait("a receipt") { reader.room.chains[id]!.receipts[first.id] != nil }
        // Alone, it can write, but nothing it writes becomes final.
        line.close(); try await Task.sleep(for:.milliseconds(300))
        let alone = try a.room.write(.record(.init(kind:.statement,title:"alone")),to:id), many = try c.room.write(.record(.init(kind:.statement,title:"two")),to:id)
        try await Task.sleep(for:.seconds(2)); XCTAssertFalse(a.final(id,alone.id)); XCTAssertFalse(c.final(id,many.id))
        _ = await join(a,c)
        try await wait("both final after they meet",40) { [a,b,c].allSatisfy { $0.final(id,alone.id) && $0.final(id,many.id) } }
        XCTAssertEqual(Set([a,b,c].map { $0.room.chains[id]!.book.final }).count,1)
        for one in [a,b,c,reader] { one.room.stop(); await one.node.stop() }
    }
    @MainActor func testChainsForMembersStayAmongThem() async throws {
        let a = Place("a"), b = Place("b"), stranger = Place("s"); for one in [a,b,stranger] { await one.go() }
        _ = await join(a,b); _ = await join(a,stranger)
        let id = try a.room.make(.closed,name:"Family",about:"",keepers:[],members:[b.keys.me.name]); XCTAssertTrue(a.room.shown.isEmpty)
        let note = try a.room.write(.record(.init(kind:.statement,title:"secret")),to:id)
        var sent = false; for _ in 0..<100 where !sent { sent = await a.room.invite(id,b.node.keys.now.address); if !sent { try await Task.sleep(for:.milliseconds(50)) } }
        try await wait("the invitation") { b.room.invited[id] != nil }; try b.room.join(b.room.invited[id]!.genesis,light:false)
        try await wait("the entry") { b.final(id,note.id) }
        // Even someone who knows the first block gets nothing.
        try stranger.room.join(a.room.chains[id]!.genesis,light:false)
        _ = await stranger.node.pass(MeshCode.pack(ChainWord.ask(id,trail:[],light:false)),to:a.node.keys.now.address,bulk:false)
        try await Task.sleep(for:.seconds(1)); XCTAssertEqual(stranger.room.chains[id]!.book.head.height,0)
        for one in [a,b,stranger] { one.room.stop(); await one.node.stop() }
    }
    @MainActor func testSignedEntriesForOtherChainsWaitForTheInternet() async throws {
        final class Net:@unchecked Sendable { var on = false, seen:[String] = [] }
        let net = Net(), home = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString); try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
        let ask:ChainBridge.Ask = { r in guard net.on else { throw URLError(.notConnectedToInternet) }; net.seen.append(String(decoding:r.httpBody!,as:UTF8.self)); return Data(#"{"jsonrpc":"2.0","id":1,"result":"0xabc"}"#.utf8) }
        let bridge = ChainBridge(home,ask:ask), raw = "0x02" + String(repeating:"ab",count:100), node = URL(string:"https://node.example")!
        XCTAssertFalse(bridge.add("hello",.ethereum,node)); XCTAssertFalse(bridge.add(raw,.bitcoin,node)); XCTAssertFalse(bridge.add(raw,.ethereum,URL(string:"http://node.example")!))
        XCTAssertTrue(bridge.add(raw,.ethereum,node)); await bridge.flush(); XCTAssertEqual(bridge.items[0].state,.waiting)
        let later = ChainBridge(home,ask:ask); net.on = true; await later.flush(); XCTAssertEqual(later.items[0].state,.taken("0xabc")); XCTAssertTrue(net.seen[0].contains(raw) && net.seen[0].contains("eth_sendRawTransaction"))
        await later.flush(); XCTAssertEqual(net.seen.count,1)
    }
}

extension ChainTests {
    /// Headers and their votes can arrive in separate packets. A reader that already has the
    /// headers must be able to recover lost votes without waiting for a third block.
    @MainActor func testLightReaderRecoversVotesForAlreadyKnownHeaders() async throws {
        actor Mail {
            var replies = [ChainWord]()
            func add(_ word:ChainWord) { replies.append(word) }
            func last() -> ChainWord? { replies.last }
        }
        let keepers = signers(3), initial = genesis(keepers), other = MeshSigner(), mail = Mail()
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        var books = try keepers.map { _ in try ChainBook(initial) }
        let entry = try ChainTx(initial.id,other,0,note("separate delivery"))
        for i in books.indices { try books[i].add(entry) }
        try round(&books,keepers,[0,1,2])
        try round(&books,keepers,[1,2,0])
        let source = books[0], blocks = source.line.compactMap { source.block($0) }
        XCTAssertEqual(blocks.count,2)
        XCTAssertEqual(source.settled.height,1)
        let room = ChainRoom(folder,signer:{ other }) { word,_ in await mail.add(word); return true }
        try room.join(initial,light:false)
        await room.take(.blocks(initial.id,blocks,source.ballots(source.line),more:false),from:"keeper",keepers[0].name.hex,key:keepers[0].name,known:true)
        for count in 1...2 {
            var reader = try ChainBook(initial,light:true)
            for block in blocks.prefix(count) { XCTAssertEqual(reader.add(block.header),.new) }
            await room.take(.ask(initial.id,trail:reader.trail,light:true),from:"reader",other.name.hex,key:other.name,known:true)
            guard case .heads(_,let heads,let votes,let more) = await mail.last() else { return XCTFail("Expected a header reply") }
            XCTAssertEqual(heads.count,2-count)
            XCTAssertFalse(more)
            for head in heads { reader.add(head) }
            for vote in votes { reader.add(vote) }
            XCTAssertEqual(reader.settled.id,source.settled.id,"Lost votes for \(count) known header(s)")
        }
    }
}
