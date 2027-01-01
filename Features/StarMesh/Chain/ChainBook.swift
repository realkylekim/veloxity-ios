import Foundation

/// The rules of one chain and what this device knows of it. No network and no clock of its own, so it can be tested as it is.
struct ChainBook:Sendable {
    let genesis:ChainGenesis, id:Data
    /// Keeps only the heads of blocks, and asks others to prove what it wants to know.
    let light:Bool
    private let folder:URL?
    private(set) var heads:[Data:ChainHeader] = [:]
    private var bodies:[Data:[ChainTx]] = [:], states:[Data:ChainState] = [:]
    private var votes:[Data:[Data:ChainVote]] = [:]
    private(set) var sure:Set<Data> = [], final:Data, best:Data
    /// The line from the first block to the head.
    private(set) var line:[Data] = []
    private var places:[Data:Set<Data>] = [:]
    private(set) var pending:[Data:ChainTx] = [:], refused:[Data:ChainState.Refusal] = [:]
    /// Two entries by one author with one number. Shown, because one of them will not hold.
    private(set) var twice:[Data:Set<Data>] = [:]
    private var root:ChainHeader
    private struct Lock:Codable { var low:UInt64 = 0, high:UInt64 = 0 }
    private var lock = Lock(), base:UInt64 = 0, loading = false

    init(_ genesis:ChainGenesis,folder:URL? = nil,light:Bool = false) throws {
        guard genesis.sound else { throw MeshFault.broken }
        self.genesis = genesis; id = genesis.id; self.folder = folder; self.light = light
        let state = ChainState(genesis)
        root = ChainHeader(chain:id,height:0,before:Data(count:32),root:MerkleTree.root([]),state:state.root,made:genesis.made,maker:Data(),proof:nil)
        final = root.id; best = root.id
        heads[root.id] = root; bodies[root.id] = []; states[root.id] = state; sure = [root.id]; line = [root.id]
        if folder != nil { load() }
    }
    var head:ChainHeader { heads[best]! }
    var settled:ChainHeader { heads[final]! }
    var state:ChainState? { states[best] }
    var last:ChainState? { states[final] }
    func header(at height:UInt64) -> ChainHeader? { height >= base && height - base < UInt64(line.count) ? heads[line[Int(height - base)]] : nil }
    func entries(_ block:Data) -> [ChainTx]? { bodies[block] ?? file("b" + block.hex).flatMap { MeshCode.open(ChainBlock.self,$0)?.entries } }
    func block(_ id:Data) -> ChainBlock? { guard let head = heads[id], head.height > 0, let entries = entries(id) else { return nil }; return ChainBlock(header:head,entries:entries) }

    // MARK: On disk

    private func file(_ name:String) -> Data? { folder.flatMap { try? Data(contentsOf:$0.appending(path:name)) } }
    private func write(_ name:String,_ data:Data?) {
        guard let folder else { return }
        let url = folder.appending(path:name)
        if let data { try? data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) } else { try? FileManager.default.removeItem(at:url) }
    }
    private mutating func load() {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        loading = true; defer { loading = false; keepPending() }
        let waiting = file("pending").flatMap { MeshCode.open([ChainTx].self,$0) } ?? []
        lock = file("lock").flatMap { MeshCode.open(Lock.self,$0) } ?? Lock()
        if let snap = file("snapshot").flatMap({ MeshCode.open(ChainSnapshot.self,$0) }) { try? begin(snap,keep:false) }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? [])
        let blocks = names.filter { $0.hasPrefix("b") }.compactMap { file($0).flatMap { MeshCode.open(ChainBlock.self,$0) } }.sorted { $0.header.height < $1.header.height }
        for one in blocks { _ = add(one,keep:false) }
        for one in (file("votes").flatMap { MeshCode.open([ChainVote].self,$0) } ?? []) { _ = add(one,keep:false) }
        for one in waiting.sorted(by:{ $0.number < $1.number }) { _ = try? add(one,keep:false) }
    }
    private func keepPending() { guard !loading else { return }; write("pending",MeshCode.pack(Array(pending.values))) }
    private func keepVotes() { write("votes",MeshCode.pack(votes.values.flatMap(\.values).filter { $0.high + 64 > settled.height })) }

    // MARK: Entries

    /// Where an entry stands. The difference matters: only what is final cannot be taken back.
    enum Standing:Equatable,Sendable { case waiting, held(UInt64,sure:Bool), final(UInt64), refused(ChainState.Refusal), unknown }
    func standing(_ entry:Data) -> Standing {
        for block in places[entry] ?? [] { if let head = heads[block], on(block) { return head.height <= settled.height ? .final(head.height) : .held(head.height,sure:sure.contains(block)) } }
        if let no = refused[entry] { return .refused(no) }
        return pending[entry] != nil ? .waiting : .unknown
    }
    private func on(_ block:Data) -> Bool { heads[block].map { header(at:$0.height)?.id == block } ?? false }
    /// The number for the next entry of someone, after everything of theirs that waits here.
    func next(_ who:Data) -> UInt64 {
        var out = states[best]?.numbers[who] ?? 0
        let mine = Set(pending.values.filter { $0.from == who }.map(\.number))
        while mine.contains(out) { out += 1 }
        return out
    }
    @discardableResult mutating func add(_ entry:ChainTx,keep:Bool = true) throws(ChainState.Refusal) -> Bool {
        let name = entry.id
        guard entry.chain == id, pending[name] == nil, places[name] == nil else { return false }
        guard entry.genuine, pending.count < 2000 else { throw .wrong }
        guard genesis.kind == .open || light || states[best]?.members.contains(entry.from) == true else { throw .member }
        if let done = states[final]?.numbers[entry.from], entry.number < done { throw .used }
        note(entry)
        // Of two with the same number the first one seen waits. The other is known, and passed over.
        if let rival = pending.values.first(where:{ $0.from == entry.from && $0.number == entry.number }) { guard entry.id.lexicographicallyPrecedes(rival.id) else { refused[name] = .used; return true }; pending[rival.id] = nil; refused[rival.id] = .used }
        pending[name] = entry; refused[name] = nil
        if keep { keepPending() }
        return true
    }
    private mutating func note(_ entry:ChainTx) { let key = entry.from + BitPacket.be(entry.number); twice[key,default:[]].insert(entry.id); if twice.count > 5000 { twice = twice.filter { $0.value.count > 1 } } }
    func rivals(_ entry:ChainTx) -> Bool { (twice[entry.from + BitPacket.be(entry.number)]?.count ?? 0) > 1 }

    // MARK: Blocks

    enum Taken:Equatable,Sendable { case new, known, orphan, wrong }
    @discardableResult mutating func add(_ block:ChainBlock,keep:Bool = true) -> Taken {
        let head = block.header, name = head.id
        guard heads[name] == nil else { return .known }
        guard head.chain == id, head.height > 0, block.entries.count <= ChainBlock.most, head.genuine, genesis.keepers.contains(head.maker) else { return .wrong }
        guard let before = heads[head.before] else { return head.height + 1 > settled.height ? .orphan : .wrong }
        guard head.height == before.height + 1, head.made >= before.made, head.made < Int64(Date().timeIntervalSince1970 * 1000) + 900_000 else { return .wrong }
        // Nothing may grow beside what is final.
        guard head.height > settled.height, reaches(before.id,final) else { return .wrong }
        guard var state = states[before.id], MerkleTree.root(block.entries.map(\.id)) == head.root else { return .wrong }
        for entry in block.entries { guard entry.chain == id, entry.genuine, (try? state.apply(entry,genesis)) != nil else { return .wrong } }
        guard state.root == head.state else { return .wrong }
        heads[name] = head; bodies[name] = block.entries; states[name] = state
        for entry in block.entries { places[entry.id,default:[]].insert(name); note(entry) }
        if keep { write("b" + name.hex,MeshCode.pack(block)) }
        judge(name); choose()
        return .new
    }
    /// For a light book: only the heads, whose makers and votes can be checked without the entries.
    @discardableResult mutating func add(_ head:ChainHeader) -> Taken {
        let name = head.id
        guard light, heads[name] == nil else { return .known }
        guard head.chain == id, head.height > 0, head.genuine, genesis.keepers.contains(head.maker) else { return .wrong }
        guard let before = heads[head.before] else { return .orphan }
        guard head.height == before.height + 1, head.height > settled.height, reaches(before.id,final) else { return .wrong }
        heads[name] = head; judge(name); choose(); return .new
    }
    func reaches(_ from:Data,_ to:Data) -> Bool {
        guard let end = heads[to] else { return false }
        var at = from
        while let one = heads[at], one.height > end.height { at = one.before }
        return at == to
    }

    // MARK: Votes

    @discardableResult mutating func add(_ vote:ChainVote,keep:Bool = true) -> Bool {
        guard vote.chain == id, genesis.keepers.contains(vote.keeper), votes[vote.target]?[vote.keeper] == nil, vote.high + 64 > settled.height, vote.high < head.height + 10_000, vote.genuine else { return false }
        votes[vote.target,default:[:]][vote.keeper] = vote
        judge(vote.target); choose()
        if keep { keepVotes() }
        return true
    }
    /// More than two thirds from one block that is sure make another sure. If the two follow on each other, the first is final.
    private mutating func judge(_ target:Data) {
        var look = [target]
        while let name = look.popLast() {
            guard let head = heads[name], !sure.contains(name), let all = votes[name] else { continue }
            for (source,group) in Dictionary(grouping:all.values,by:\.source) where group.count >= genesis.quorum && sure.contains(source) && reaches(name,source) {
                guard let low = heads[source], group.allSatisfy({ $0.low == low.height && $0.high == head.height }) else { continue }
                sure.insert(name)
                if head.height == low.height + 1, low.height > settled.height { settle(low,head,group) }
                // Votes that came earlier may have waited for this one.
                look += votes.filter { $0.value.values.contains { $0.source == name } }.map(\.key)
                break
            }
        }
    }
    private mutating func settle(_ head:ChainHeader,_ child:ChainHeader,_ votes:[ChainVote]) {
        final = head.id
        if let state = states[final] { write("snapshot",MeshCode.pack(ChainSnapshot(header:head,child:child,votes:votes,state:state))) }
        proof = (head.id,child,votes)
        // Whatever grew beside it is over. Entries that only stood there wait again, or are refused for good.
        for (name,one) in heads where one.height > 0 && !reaches(name,final) && !reaches(final,name) { drop(name) }
        for (name,one) in states where heads[name].map({ $0.height < head.height }) ?? true { _ = one; states[name] = nil; if folder != nil, heads[name]?.height != 0 { bodies[name] = nil } }
        for (name,entry) in pending { if let done = states[final]?.numbers[entry.from], entry.number < done { pending[name] = nil; if places[name] == nil { refused[name] = .used } } }
    }
    private(set) var proof:(of:Data,child:ChainHeader,votes:[ChainVote])?
    private mutating func drop(_ name:Data) {
        for entry in entries(name) ?? [] {
            places[entry.id]?.remove(name)
            if places[entry.id]?.isEmpty == true { places[entry.id] = nil; if let done = states[final]?.numbers[entry.from], entry.number < done { refused[entry.id] = .used } else if pending[entry.id] == nil { pending[entry.id] = entry } }
        }
        heads[name] = nil; bodies[name] = nil; states[name] = nil; votes[name] = nil; sure.remove(name); write("b" + name.hex,nil)
    }
    /// The head: above the highest block that is sure, the longest line. Where two are equal, the smaller name, so that everyone
    /// who knows the same blocks comes to the same answer.
    private mutating func choose() {
        guard let firm = sure.compactMap({ heads[$0] }).filter({ reaches($0.id,final) }).max(by:{ ($0.height,$1.id.hex) < ($1.height,$0.id.hex) }) else { return }
        let top = heads.values.filter { $0.height >= firm.height && reaches($0.id,firm.id) }.max { ($0.height,$1.id.hex) < ($1.height,$0.id.hex) } ?? firm
        guard top.id != best || line.count != Int(top.height - base) + 1 else { return }
        let old = Set(line); best = top.id
        var made:[Data] = [], at:Data? = best
        while let name = at, let one = heads[name] { made.append(name); at = one.height == base ? nil : one.before }
        line = made.reversed()
        // Entries of a line that was left wait again. Those of the new one are done waiting.
        let now = Set(line)
        for name in old.subtracting(now) { for entry in entries(name) ?? [] where places[entry.id].map({ $0.isDisjoint(with:now) }) ?? true { if (states[best]?.numbers[entry.from] ?? 0) <= entry.number { pending[entry.id] = entry; refused[entry.id] = nil } else { refused[entry.id] = .used } } }
        for name in now.subtracting(old) { for entry in entries(name) ?? [] { pending[entry.id] = nil; refused[entry.id] = nil } }
        if let state = states[best] { for (name,entry) in pending where entry.number < state.numbers[entry.from] ?? 0 { pending[name] = nil; refused[name] = .used } }
        keepPending()
    }

    // MARK: A keeper's work

    /// True while something written is not final yet.
    var open:Bool { line.suffix(Int(head.height - settled.height)).contains { entries($0)?.isEmpty == false } }
    /// A block of what waits. An empty one is only made to bring what stands below it to an end. After a split the votes for
    /// one height may be divided for good; with `push` the line grows past it, once enough keepers are there to agree.
    func make(_ signer:MeshSigner,_ now:Date = Date(),push:Bool = false) throws -> ChainBlock? {
        guard !light, genesis.keepers.contains(signer.name), var state = states[best] else { return nil }
        var entries:[ChainTx] = []
        for entry in pending.values.sorted(by:{ ($0.from.hex,$0.number) < ($1.from.hex,$1.number) }) where entries.count < ChainBlock.most { if (try? state.apply(entry,genesis)) != nil { entries.append(entry) } }
        guard !entries.isEmpty || ((push || sure.contains(best)) && open) else { return nil }
        var made = ChainHeader(chain:id,height:head.height + 1,before:best,root:MerkleTree.root(entries.map(\.id)),state:state.root,made:max(head.made,Int64(now.timeIntervalSince1970 * 1000)),maker:signer.name)
        made.proof = try signer.prove(made.id)
        return ChainBlock(header:made,entries:entries)
    }
    /// Whose turn it is. If that one is not there, the next takes over after a while.
    func turn(_ who:Data,_ now:Date = Date(),pause:Double = 8) -> Bool {
        guard let mine = genesis.keepers.firstIndex(of:who) else { return false }
        let waited = max(0,now.timeIntervalSince1970 - Double(max(head.made,pending.values.map(\.made).min() ?? head.made)) / 1000)
        let first = Int((head.height + 1) % UInt64(genesis.keepers.count)), place = (mine - first + genesis.keepers.count) % genesis.keepers.count
        return waited >= Double(place) * pause
    }
    /// The vote of this keeper for the head, if it may give one. What it has voted is on disk before anyone hears of it.
    mutating func vote(_ signer:MeshSigner) throws -> ChainVote? {
        guard !light, genesis.keepers.contains(signer.name), head.height > lock.high, let source = sure.compactMap({ heads[$0] }).filter({ $0.height < head.height && $0.height >= lock.low && reaches(best,$0.id) }).max(by:{ $0.height < $1.height }) else { return nil }
        let vote = try ChainVote(id,source,head,signer)
        lock = Lock(low:source.height,high:head.height); write("lock",MeshCode.pack(lock))
        _ = add(vote); return vote
    }

    // MARK: For others

    /// Steps back through the line, near ones closely and far ones widely. The other side finds the last block both have.
    var trail:[Data] { var out:[Data] = [], at = line.count - 1, step = 1; while at > 0 { out.append(line[at]); if out.count > 8 { step *= 2 }; at -= step }; return out + [line[0]] }
    func after(_ trail:[Data],_ most:Int) -> [Data] {
        let known = Set(line); guard let from = trail.first(where:known.contains), let at = line.firstIndex(of:from) else { return Array(line.dropFirst().prefix(most)) }
        return Array(line.dropFirst(at + 1).prefix(most))
    }
    func ballots(_ blocks:[Data]) -> [ChainVote] { blocks.flatMap { votes[$0].map { Array($0.values) } ?? [] } }
    var snapshot:ChainSnapshot? { file("snapshot").flatMap { MeshCode.open(ChainSnapshot.self,$0) } ?? { guard let proof, proof.of == final, let state = states[final] else { return nil }; return ChainSnapshot(header:settled,child:proof.child,votes:proof.votes,state:state) }() }
    /// Checks a final block by its votes alone.
    private func proves(_ head:ChainHeader,_ child:ChainHeader,_ votes:[ChainVote]) -> Bool {
        head.chain == id && child.before == head.id && child.height == head.height + 1 && head.genuine && child.genuine && genesis.keepers.contains(head.maker) && genesis.keepers.contains(child.maker) &&
            Set(votes.filter { $0.chain == id && $0.source == head.id && $0.target == child.id && $0.low == head.height && $0.high == child.height && genesis.keepers.contains($0.keeper) && $0.genuine }.map(\.keeper)).count >= genesis.quorum
    }
    /// Begins at a final block that someone else has shown, instead of reading everything from the first.
    mutating func begin(_ snap:ChainSnapshot,keep:Bool = true) throws {
        guard snap.header.height > settled.height, proves(snap.header,snap.child,snap.votes), snap.state.root == snap.header.state else { throw MeshFault.broken }
        let name = snap.header.id
        guard heads[name] == nil || keep == false || !reaches(best,name) else { return }
        heads = [name:snap.header]; states = [name:snap.state]; bodies = [:]; sure = [name]; final = name; best = name; line = [name]; base = snap.header.height; votes = [:]
        proof = (name,snap.child,snap.votes)
        places = places.filter { $0.value.contains(name) }
        for (one,entry) in pending where entry.number < snap.state.numbers[entry.from] ?? 0 { pending[one] = nil; refused[one] = .used }
        if keep { write("snapshot",MeshCode.pack(snap)) }
        for vote in snap.votes { votes[vote.target,default:[:]][vote.keeper] = vote }
    }
    var begins:UInt64 { base }
    func receipt(_ entry:Data) -> ChainReceipt? {
        guard let block = places[entry]?.first(where:{ on($0) }), let head = heads[block], head.height <= settled.height, let all = entries(block), let at = all.firstIndex(where:{ $0.id == entry }), let proof, proof.of == final else { return nil }
        let between = (head.height + 1 ..< max(head.height + 1,settled.height + 1)).compactMap { header(at:$0) }
        guard between.count <= 2000 else { return nil }
        return ChainReceipt(entry:all[at],header:head,place:MerkleTree.prove(all.map(\.id),at),line:between + [proof.child],votes:proof.votes)
    }
    /// Needs nothing but the first block.
    func holds(_ receipt:ChainReceipt) -> Bool {
        guard receipt.entry.chain == id, receipt.entry.genuine, MerkleTree.holds(receipt.entry.id,receipt.place,receipt.header.root), receipt.header.chain == id, let child = receipt.line.last else { return false }
        var at = receipt.header
        for one in receipt.line { guard one.before == at.id, one.height == at.height + 1 else { return false }; if one.id == child.id { return proves(at,child,receipt.votes) }; at = one }
        return false
    }
    /// Everything written that is on the line, newest first.
    func written(_ most:Int = 200) -> [(entry:ChainTx,height:UInt64)] {
        var out:[(ChainTx,UInt64)] = []
        for name in line.reversed() { for entry in (entries(name) ?? []).reversed() { out.append((entry,heads[name]!.height)); if out.count >= most { return out } } }
        return out
    }
    func find(_ digest:Data) -> [(entry:ChainTx,height:UInt64)] { written(10_000).filter { if case .record(let r) = $0.entry.act { r.digest == digest } else { false } } }
}
