import Foundation

// A chain here is a book that several devices keep together. There is no coin that has to be bought, no company behind it
// and no server. What is written is signed by its author with both signatures of StarMesh, and becomes final when more than
// two thirds of the keepers named in the first block have voted for it.

/// The first block. Its hash is the name of the chain, so nobody can change the rules later.
struct ChainGenesis:Codable,Equatable,Sendable {
    enum Kind:String,Codable,CaseIterable,Sendable {
        /// Anyone may read and write. Anyone may read, chosen people write. Only members see it at all.
        case open, permitted, closed
    }
    let kind:Kind, name:String, about:String, made:Int64
    /// Keys whose votes make a block final. They cannot change afterwards.
    let keepers:[Data]
    /// Who may write, or read where the chain is closed. Keepers can add more.
    let members:[Data]
    /// Units that may be passed on, if the maker wanted any. They have no price.
    var unit = "", supply:UInt64 = 0
    static let most = 64
    var words:Data {
        MeshCode.hash(Data("starmesh chain 1".utf8),Data(kind.rawValue.utf8),Data(name.utf8),Data(about.utf8),Data("\(made)".utf8),keepers.reduce(Data(),+),members.reduce(Data(),+),Data(unit.utf8),Data("\(supply)".utf8))
    }
    var id:Data { words }
    var quorum:Int { keepers.count * 2 / 3 + 1 }
    var sound:Bool { !name.isEmpty && name.count <= 60 && about.count <= 500 && unit.count <= 12 && (1...Self.most).contains(keepers.count) && members.count <= 256 && Set(keepers).count == keepers.count && (keepers + members).allSatisfy { $0.count == 32 } }
}

/// Something that shall be provable later. The thing itself stays off the chain; its checksum goes on.
struct ChainRecord:Codable,Equatable,Sendable {
    enum Kind:String,Codable,CaseIterable,Sendable { case model, file, work, statement, identity, software, time }
    let kind:Kind, title:String
    var text = "", version = "", license = ""
    /// SHA-256 of the thing.
    var digest = Data()
    /// Under this name StarMesh can fetch it from whoever has it.
    var parcel = ""
    var words:Data { MeshCode.hash(Data(kind.rawValue.utf8),Data(title.utf8),Data(text.utf8),Data(version.utf8),Data(license.utf8),digest,Data(parcel.utf8)) }
    var sound:Bool { !title.isEmpty && title.count <= 200 && text.utf8.count <= 4000 && version.count <= 80 && license.count <= 80 && parcel.count <= 64 && (digest.isEmpty || digest.count == 32) && (!digest.isEmpty || kind == .statement || kind == .identity) }
}
enum ChainAct:Codable,Equatable,Sendable {
    case record(ChainRecord)
    case pay(to:Data,amount:UInt64)
    /// A keeper lets someone write.
    case admit(Data)
    var words:Data {
        switch self {
        case .record(let r): MeshCode.hash(Data("record".utf8),r.words)
        case .pay(let to,let amount): MeshCode.hash(Data("pay".utf8),to,Data("\(amount)".utf8))
        case .admit(let who): MeshCode.hash(Data("admit".utf8),who)
        }
    }
}
/// One entry. It can be made and signed with no network at all.
struct ChainTx:Codable,Equatable,Sendable,Identifiable {
    let chain:Data, from:Data
    /// Counts what an author has written. Two entries with the same number cannot both be true, which is what stops
    /// something from being spent twice.
    let number:UInt64
    let act:ChainAct, made:Int64
    var proof:MeshProof
    private static func words(_ chain:Data,_ from:Data,_ number:UInt64,_ act:ChainAct,_ made:Int64) -> Data { MeshCode.hash(Data("starmesh entry 1".utf8),chain,from,Data("\(number)".utf8),act.words,Data("\(made)".utf8)) }
    var id:Data { Self.words(chain,from,number,act,made) }
    init(_ chain:Data,_ signer:MeshSigner,_ number:UInt64,_ act:ChainAct,_ made:Date = Date()) throws {
        self.chain = chain; from = signer.name; self.number = number; self.act = act; self.made = Int64(made.timeIntervalSince1970 * 1000)
        proof = try signer.prove(Self.words(chain,signer.name,number,act,self.made))
    }
    var genuine:Bool {
        let fits = switch act { case .record(let r): r.sound; case .pay(let to,let amount): to.count == 32 && amount > 0 && to != from; case .admit(let who): who.count == 32 }
        return fits && proof.holds(from,id)
    }
}
struct ChainHeader:Codable,Equatable,Sendable {
    let chain:Data, height:UInt64, before:Data
    /// The Merkle root of the entries, and of everything that holds after them.
    let root:Data, state:Data
    let made:Int64, maker:Data
    var proof:MeshProof?
    var id:Data { MeshCode.hash(Data("starmesh block 1".utf8),chain,Data("\(height)".utf8),before,root,state,Data("\(made)".utf8),maker) }
    var genuine:Bool { proof?.holds(maker,id) == true }
}
struct ChainBlock:Codable,Equatable,Sendable { let header:ChainHeader, entries:[ChainTx]; static let most = 40 }

/// "From this block that I hold to be right, to that one." A keeper never votes twice for one height, and never around an
/// earlier vote. Two contradicting final blocks are only possible if a third of all keepers break that.
struct ChainVote:Codable,Equatable,Sendable {
    let chain:Data, source:Data, low:UInt64, target:Data, high:UInt64, keeper:Data
    var proof:MeshProof
    private static func words(_ chain:Data,_ source:Data,_ low:UInt64,_ target:Data,_ high:UInt64) -> Data { MeshCode.hash(Data("starmesh vote 1".utf8),chain,source,Data("\(low)".utf8),target,Data("\(high)".utf8)) }
    init(_ chain:Data,_ source:ChainHeader,_ target:ChainHeader,_ signer:MeshSigner) throws {
        self.chain = chain; self.source = source.id; low = source.height; self.target = target.id; high = target.height; keeper = signer.name
        proof = try signer.prove(Self.words(chain,self.source,low,self.target,high))
    }
    var genuine:Bool { low < high && proof.holds(keeper,Self.words(chain,source,low,target,high)) }
}

enum MerkleTree {
    /// Leaves and knots are hashed differently, so that one can never pass for the other.
    private static func leaf(_ data:Data) -> Data { MeshCode.hash(Data([0]),data) }
    private static func knot(_ a:Data,_ b:Data) -> Data { MeshCode.hash(Data([1]),a,b) }
    static func root(_ all:[Data]) -> Data {
        var row = all.map(leaf)
        guard !row.isEmpty else { return MeshCode.hash(Data([2])) }
        while row.count > 1 { row = stride(from:0,to:row.count,by:2).map { $0 + 1 < row.count ? knot(row[$0],row[$0 + 1]) : row[$0] } }
        return MeshCode.hash(Data([3]),Data("\(all.count)".utf8),row[0])
    }
    struct Proof:Codable,Equatable,Sendable { let index:Int, count:Int, path:[Data] }
    static func prove(_ all:[Data],_ index:Int) -> Proof {
        var row = all.map(leaf), at = index, path:[Data] = []
        while row.count > 1 { let other = at ^ 1; if other < row.count { path.append(row[other]) }; row = stride(from:0,to:row.count,by:2).map { $0 + 1 < row.count ? knot(row[$0],row[$0 + 1]) : row[$0] }; at /= 2 }
        return Proof(index:index,count:all.count,path:path)
    }
    static func holds(_ data:Data,_ proof:Proof,_ root:Data) -> Bool {
        guard proof.index >= 0, proof.index < proof.count, proof.path.count <= 64 else { return false }
        var now = leaf(data), at = proof.index, size = proof.count, rest = proof.path[...]
        while size > 1 { if at ^ 1 < size { guard let other = rest.popFirst() else { return false }; now = at % 2 == 0 ? knot(now,other) : knot(other,now) }; at /= 2; size = (size + 1) / 2 }
        return rest.isEmpty && MeshCode.hash(Data([3]),Data("\(proof.count)".utf8),now) == root
    }
}

/// What holds after a block.
struct ChainState:Codable,Equatable,Sendable {
    var numbers:[Data:UInt64] = [:], units:[Data:UInt64] = [:], members:Set<Data> = [], count:UInt64 = 0
    init(_ genesis:ChainGenesis) { members = Set(genesis.members + genesis.keepers); if genesis.supply > 0, let first = genesis.keepers.first { units[first] = genesis.supply } }
    var root:Data {
        let list = numbers.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map { MeshCode.hash(Data("n".utf8),$0.key,Data("\($0.value)".utf8)) } + units.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map { MeshCode.hash(Data("u".utf8),$0.key,Data("\($0.value)".utf8)) } + members.sorted { $0.lexicographicallyPrecedes($1) }.map { MeshCode.hash(Data("m".utf8),$0) } + [Data("\(count)".utf8)]
        return MerkleTree.root(list)
    }
    enum Refusal:String,Error,Codable,Sendable { case number, used, funds, member, wrong }
    mutating func apply(_ entry:ChainTx,_ genesis:ChainGenesis) throws(Refusal) {
        let next = numbers[entry.from] ?? 0
        guard entry.number >= next else { throw .used }
        guard entry.number == next else { throw .number }
        guard genesis.kind == .open || members.contains(entry.from) else { throw .member }
        switch entry.act {
        case .record: break
        case .pay(let to,let amount):
            guard let have = units[entry.from], have >= amount else { throw .funds }
            units[entry.from] = have == amount ? nil : have - amount; units[to,default:0] += amount
        case .admit(let who): guard genesis.keepers.contains(entry.from) else { throw .member }; members.insert(who)
        }
        numbers[entry.from] = next + 1; count += 1
    }
}
/// A final block, the votes that made it final, and what holds after it. Someone new can begin here.
struct ChainSnapshot:Codable,Sendable { let header:ChainHeader, child:ChainHeader, votes:[ChainVote], state:ChainState }
/// Shows to someone who has only the first block that an entry is final.
struct ChainReceipt:Codable,Sendable { let entry:ChainTx, header:ChainHeader, place:MerkleTree.Proof, line:[ChainHeader], votes:[ChainVote] }
