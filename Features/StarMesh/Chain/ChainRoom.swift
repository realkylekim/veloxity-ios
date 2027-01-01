import Foundation
import Observation

/// What nodes say to each other about chains.
enum ChainWord:Codable,Sendable {
    /// Which chain begins like this? And the answer: its first block.
    case want(Data), first(ChainGenesis)
    /// Everything after what I have. `light` wants only the heads.
    case ask(Data,trail:[Data],light:Bool)
    case blocks(Data,[ChainBlock],[ChainVote],more:Bool), heads(Data,[ChainHeader],[ChainVote],more:Bool)
    case snapshot(ChainSnapshot)
    case entries(Data,[ChainTx]), vote(ChainVote)
    case prove(Data,Data), receipt(ChainReceipt)
}

/// The chains of this device, and how they stay the same as those of others. There is no server that keeps them: whoever
/// follows a chain has it, passes it on, and checks everything itself.
@MainActor @Observable final class ChainRoom {
    typealias Send = @Sendable (ChainWord,MeshAddress) async -> Bool
    struct Chain:Identifiable {
        var book:ChainBook
        var joined:Date
        var id:Data { book.id }
        var genesis:ChainGenesis { book.genesis }
        /// The highest block that others have told of, and since when nothing new has come.
        var height:UInt64 = 0, asked = Date.distantPast
        /// Something was mentioned that is not here yet.
        var missed = false
        var syncing:Bool { height > book.head.height }
        /// Keepers that were heard lately.
        var keepers:[Data:Date] = [:]
        var receipts:[Data:ChainReceipt] = [:]
    }
    private(set) var chains:[Data:Chain] = [:]
    /// Chains that nodes nearby keep and this device does not. Only what they have shown.
    private(set) var found:[Data:(genesis:ChainGenesis,nodes:Set<MeshAddress>)] = [:]
    /// To chains that only members may see, somebody has to invite.
    private(set) var invited:[Data:(genesis:ChainGenesis,from:MeshPersonID)] = [:]
    @ObservationIgnored var changed:()->Void = {}
    @ObservationIgnored private let folder:URL
    @ObservationIgnored private let send:Send
    @ObservationIgnored private let signer:()->MeshSigner
    @ObservationIgnored private var near:[MeshAddress:MeshMap.Node] = [:]
    @ObservationIgnored private var clock:Task<Void,Never>?
    @ObservationIgnored private var wanted:[Data:Date] = [:]
    @ObservationIgnored private var keys:[MeshAddress:Data] = [:]
    @ObservationIgnored private let beat:Duration
    @ObservationIgnored private let pause:Double
    var me:Data { signer().name }

    init(_ home:URL,signer:@escaping ()->MeshSigner,beat:Duration = .seconds(3),pause:Double = 8,send:@escaping Send) {
        folder = home.appending(path:"Chains"); self.signer = signer; self.send = send; self.beat = beat; self.pause = pause
        for one in (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? [] {
            guard let head = (try? Data(contentsOf:one.appending(path:"first"))).flatMap({ MeshCode.open(Head.self,$0) }), let book = try? ChainBook(head.genesis,folder:one,light:head.light) else { continue }
            chains[book.id] = Chain(book:book,joined:head.joined)
        }
    }
    private struct Head:Codable { let genesis:ChainGenesis, light:Bool, joined:Date }
    /// Chains that this node names to everyone. Those for members are named to nobody.
    var shown:[Data] { chains.values.filter { $0.genesis.kind != .closed }.sorted { $0.joined > $1.joined }.prefix(16).map { Data($0.id.prefix(8)) } }

    // MARK: What the owner does

    @discardableResult func make(_ kind:ChainGenesis.Kind,name:String,about:String,keepers:[Data],members:[Data] = [],unit:String = "",supply:UInt64 = 0) throws -> Data {
        let genesis = ChainGenesis(kind:kind,name:name,about:about,made:Int64(Date().timeIntervalSince1970 * 1000),keepers:[me] + keepers.filter { $0 != me },members:members,unit:unit,supply:supply)
        try join(genesis,light:false); return genesis.id
    }
    func join(_ genesis:ChainGenesis,light:Bool) throws {
        guard genesis.sound, chains[genesis.id] == nil else { return }
        let home = folder.appending(path:genesis.id.hex)
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        let head = Head(genesis:genesis,light:light,joined:Date())
        try MeshCode.pack(head).write(to:home.appending(path:"first"),options:.atomic)
        // A keeper needs everything, or it could not judge what it votes for.
        chains[genesis.id] = Chain(book:try ChainBook(genesis,folder:home,light:light && !genesis.keepers.contains(me)),joined:head.joined)
        found[genesis.id] = nil; invited[genesis.id] = nil
        changed(); Task { await sync(genesis.id) }
    }
    /// Takes the chain from this device. What others have stays with them.
    func leave(_ id:Data) { chains[id] = nil; try? FileManager.default.removeItem(at:folder.appending(path:id.hex)); changed() }
    func refuse(_ id:Data) { invited[id] = nil }
    /// Called only after the owner has seen what will be written and has agreed.
    @discardableResult func write(_ act:ChainAct,to id:Data) throws -> ChainTx {
        guard chains[id] != nil else { throw MeshFault.unreachable }
        let entry = try ChainTx(id,signer(),chains[id]!.book.next(me),act)
        try chains[id]!.book.add(entry)
        Task { await tell(.entries(id,[entry]),id); await work(id) }
        return entry
    }
    func invite(_ id:Data,_ address:MeshAddress) async -> Bool { guard let one = chains[id] else { return false }; return await send(.first(one.genesis),address) }
    /// Someone with only the heads of blocks asks for the proof of one entry.
    func prove(_ entry:Data,in id:Data) async { for who in followers(id).prefix(3) { _ = await send(.prove(id,entry),who) } }

    // MARK: Others

    func start() { clock?.cancel(); clock = Task { [weak self,beat] in while !Task.isCancelled { await self?.tick(); try? await Task.sleep(for:beat) } } }
    func stop() { clock?.cancel(); clock = nil; near = [:]; found = [:] }
    func set(near map:MeshMap) {
        let before = Set(near.keys); near = map.nodes.filter { $0.value.steps != nil }
        for (address,node) in near { if let key = node.card?.key { keys[address] = key } }
        let mine = Set(chains.keys.map { Data($0.prefix(8)) })
        for (id,one) in found { let still = one.nodes.filter { near[$0]?.gives.chains.contains(Data(id.prefix(8))) == true }; found[id] = still.isEmpty ? nil : (one.genesis,still) }
        for node in near.values { for start in node.gives.chains where !mine.contains(start) {
            if let known = found.keys.first(where:{ $0.starts(with:start) }) { found[known]!.nodes.insert(node.id) }
            else if wanted[start + Data(node.id.utf8)].map({ Date().timeIntervalSince($0) > 60 }) ?? true { wanted[start + Data(node.id.utf8)] = Date(); Task { _ = await send(.want(start),node.id) } }
        } }
        if !Set(near.keys).subtracting(before).isEmpty { for id in chains.keys { Task { await sync(id) } } }
    }
    /// Nodes that have this chain and can be reached now, the nearest first.
    func followers(_ id:Data) -> [MeshAddress] {
        guard let one = chains[id] else { return [] }
        let people = one.book.state?.members ?? Set(one.genesis.members + one.genesis.keepers)
        return near.values.filter { one.genesis.kind == .closed ? keys[$0.id].map(people.contains) == true : $0.gives.chains.contains(Data(id.prefix(8))) }.sorted { ($0.steps ?? 99,$0.id) < ($1.steps ?? 99,$1.id) }.map(\.id)
    }
    private func tell(_ word:ChainWord,_ id:Data,except:MeshAddress? = nil) async { for who in followers(id).filter({ $0 != except }).prefix(8) { _ = await send(word,who) } }
    private func sync(_ id:Data) async {
        guard let one = chains[id] else { return }
        let all = followers(id); guard let who = all.first else { return }
        chains[id]!.asked = Date(); chains[id]!.missed = false
        // The nearest one and one more, so that nobody alone decides what this device gets to see.
        for who in Set([who,all.randomElement()!]) { _ = await send(.ask(id,trail:one.book.trail,light:one.book.light),who) }
        let waiting = Array(one.book.pending.values.sorted { $0.number < $1.number }.prefix(40))
        if !waiting.isEmpty { _ = await send(.entries(id,waiting),who) }
    }
    /// A chain for members answers only members.
    private func may(_ id:Data,_ key:Data) -> Bool { guard let one = chains[id] else { return false }; return one.genesis.kind != .closed || (one.book.state?.members ?? Set(one.genesis.members + one.genesis.keepers)).contains(key) }

    func take(_ word:ChainWord,from who:MeshAddress,_ person:MeshPersonID,key:Data,known:Bool) async {
        keys[who] = key
        switch word {
        case .want(let start): for one in chains.values where start.count == 8 && one.id.starts(with:start) && one.genesis.kind != .closed { _ = await send(.first(one.genesis),who) }
        case .first(let genesis):
            guard genesis.sound, chains[genesis.id] == nil else { return }
            if genesis.kind != .closed, near[who]?.gives.chains.contains(Data(genesis.id.prefix(8))) == true { guard found.count < 200 else { return }; found[genesis.id] = (genesis,(found[genesis.id]?.nodes ?? []).union([who])) }
            else if known, invited.count < 20 { invited[genesis.id] = (genesis,person) }
        case .ask(let id,let trail,let light):
            guard may(id,key), trail.count < 80, let book = chains[id]?.book else { return }
            hear(id,key)
            // Someone far behind begins at the last final state instead of reading everything.
            let first = trail.first(where:{ book.reaches(book.best,$0) }), behind = first.flatMap { book.heads[$0]?.height } ?? 0
            if !light, book.settled.height > behind + 500 || behind < book.begins, let snap = book.snapshot { _ = await send(.snapshot(snap),who); return }
            let ids = book.after(trail,light && !book.light ? 200 : 60)
            // Seeing a header does not mean its votes arrived. Include the recent shared
            // votes even at the tip, so a lost packet can be repaired without a new block.
            let shared = first.flatMap { book.line.lastIndex(of:$0) }.map { Array(book.line[...$0].suffix(4)) } ?? []
            if light { let heads = ids.compactMap { book.heads[$0] }; _ = await send(.heads(id,heads,book.ballots(shared + ids),more:ids.last.map { $0 != book.best } ?? false),who) }
            else if !book.light {
                var some:[ChainBlock] = [], size = 0
                for one in ids { guard let block = book.block(one) else { break }; size += 700 + block.entries.count * 6000; if !some.isEmpty, size > 400_000 { break }; some.append(block) }
                _ = await send(.blocks(id,some,book.ballots(shared + some.map(\.header.id)),more:some.last.map { $0.header.id != book.best } ?? false),who)
            }
            let waiting = Array(book.pending.values.prefix(40)); if !waiting.isEmpty { _ = await send(.entries(id,waiting),who) }
        case .blocks(let id,let blocks,let votes,let more):
            guard chains[id] != nil, blocks.count <= 100, votes.count <= 5000 else { return }
            hear(id,key)
            var new:[ChainBlock] = [], lost = false
            if chains[id]!.book.light { chains[id]!.missed = true }
            for one in blocks { switch chains[id]!.book.add(one) { case .new: new.append(one); case .orphan: lost = true; default: break } }
            let fresh = votes.filter { chains[id]!.book.add($0) }
            chains[id]!.height = max(more ? chains[id]!.book.head.height + 1 : chains[id]!.book.head.height,blocks.last?.header.height ?? 0)
            if !new.isEmpty || !fresh.isEmpty { changed(); await work(id); if blocks.count <= 2, !more { await tell(.blocks(id,new,fresh,more:false),id,except:who) } }
            if more || lost { _ = await send(.ask(id,trail:chains[id]?.book.trail ?? [],light:chains[id]?.book.light == true),who) }
        case .heads(let id,let heads,let votes,let more):
            guard chains[id]?.book.light == true, heads.count <= 400, votes.count <= 20_000 else { return }
            hear(id,key)
            var new = false, lost = false
            for one in heads { switch chains[id]!.book.add(one) { case .new: new = true; case .orphan: lost = true; default: break } }
            for one in votes where chains[id]!.book.add(one) { new = true }
            if lost || (new && !chains[id]!.book.sure.contains(chains[id]!.book.best)) { chains[id]!.missed = true }
            chains[id]!.height = more ? chains[id]!.book.head.height + 1 : chains[id]!.book.head.height
            if new { changed(); if more { _ = await send(.ask(id,trail:chains[id]!.book.trail,light:true),who) } }
        case .snapshot(let snap):
            let id = snap.header.chain
            guard chains[id] != nil, chains[id]!.book.settled.height < snap.header.height, (try? chains[id]!.book.begin(snap)) != nil else { return }
            changed(); _ = await send(.ask(id,trail:chains[id]!.book.trail,light:false),who)
        case .entries(let id,let entries):
            guard may(id,key), entries.count <= 100 else { return }
            let new = entries.filter { ((try? chains[id]!.book.add($0)) ?? false) && chains[id]!.book.pending[$0.id] != nil }
            if !new.isEmpty { changed(); await tell(.entries(id,new),id,except:who); await work(id) }
        case .vote(let vote):
            guard chains[vote.chain] != nil else { return }
            hear(vote.chain,vote.keeper)
            if chains[vote.chain]!.book.heads[vote.target] == nil { chains[vote.chain]!.missed = true }
            if chains[vote.chain]!.book.add(vote) { changed(); await tell(.vote(vote),vote.chain,except:who); await work(vote.chain) }
            if chains[vote.chain]?.book.heads[vote.target] == nil, Date().timeIntervalSince(chains[vote.chain]?.asked ?? Date()) > 2 { await sync(vote.chain) }
        case .prove(let id,let entry): guard may(id,key), let made = chains[id]?.book.receipt(entry) else { return }; _ = await send(.receipt(made),who)
        case .receipt(let made): let id = made.entry.chain; if chains[id]?.book.holds(made) == true { chains[id]!.receipts[made.entry.id] = made; changed() }
        }
    }
    private func hear(_ id:Data,_ key:Data) { if chains[id]?.genesis.keepers.contains(key) == true { chains[id]!.keepers[key] = Date() } }
    /// Keepers of whom something was heard within the last minute, this device among them.
    func awake(_ id:Data) -> Int { guard let one = chains[id] else { return 0 }; return one.genesis.keepers.filter { $0 == me || one.keepers[$0].map { Date().timeIntervalSince($0) < 60 } == true }.count }

    // MARK: Keeping

    private func tick() async {
        for id in chains.keys {
            guard let one = chains[id] else { continue }
            // A block or a vote may have been lost on the way. While something is still open and enough keepers are there, it is asked for soon.
            let head = one.book.head, open = !one.book.pending.isEmpty || head.height > one.book.settled.height + 1 || one.book.entries(head.id)?.isEmpty == false
            let rest = one.missed ? 1.5 : one.syncing ? 5 : open && awake(id) >= one.genesis.quorum ? min(20,max(1.5,pause * 3)) : 20
            if Date().timeIntervalSince(one.asked) > rest { await sync(id) }
            await work(id)
        }
    }
    private func work(_ id:Data) async {
        guard let one = chains[id], !one.book.light, one.genesis.keepers.contains(me) else { return }
        let key = signer(), idle = Date().timeIntervalSince1970 - Double(one.book.head.made) / 1000
        // Only grown past a height that got stuck when enough keepers are there to agree on something new.
        let push = idle > pause * 2 && awake(id) >= one.genesis.quorum
        if one.book.turn(me,pause:pause), let block = try? one.book.make(key,push:push), chains[id]!.book.add(block) == .new { changed(); await tell(.blocks(id,[block],[],more:false),id) }
        if let vote = try? chains[id]?.book.vote(key) {
            changed(); await tell(.vote(vote),id)
            // The next one may already be due: a chain with a single keeper comes to its end at once.
            if chains[id]?.book.sure.contains(chains[id]!.book.best) == true { await work(id) }
        }
    }
}
