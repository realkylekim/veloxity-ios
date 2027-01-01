import CryptoKit
import Foundation

enum MeshLinkKind:Int,Codable,Sendable,CaseIterable {
    case wifi, multipeer, bluetooth, loop
    /// What a step over it costs when a way is chosen.
    var cost:Double { switch self { case .wifi,.loop: 1; case .multipeer: 1.3; case .bluetooth: 4 } }
}

/// What every node says about itself, passed on from one to the next. The keys that prove it are in the passport, which is
/// large and travels once; this is signed with both of them whenever something in it is new.
struct MeshBeacon:Codable,Sendable,Equatable {
    struct Gives:Codable,Sendable,Equatable { var relay = false, store = false, share = false, mind = "", room = false; var exit:MeshExitSign?; var chains:[Data] = [] }
    let address:MeshAddress
    /// Milliseconds. A later one replaces an earlier one.
    var turn:UInt64
    var near:[MeshAddress:Int]
    var gives = Gives()
    /// Which face belongs to it, if it shows one.
    var face:Data?
    /// For the people this node trusts, when it does not show itself to everyone.
    var veil:[Data] = []
    /// Only who already knows an old address can see that it is meant.
    var past:[Data] = []
    var leaving = false
    var proof = Data()

    /// Everything but the moment.
    var content:Data {
        let near = near.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value)" }.joined()
        return MeshCode.hash(Data("starmesh beacon 2".utf8),Data(address.utf8),Data("\(leaving) \(gives.relay) \(gives.store) \(gives.share) \(gives.room)".utf8),Data(gives.mind.utf8),gives.exit?.words ?? Data(),gives.chains.reduce(Data(),+),Data(near.utf8),
                             face ?? Data(),veil.reduce(Data(),+),past.reduce(Data(),+))
    }
    private var signed:Data { MeshCode.hash(content,Data("\(turn)".utf8)) }
    mutating func sign(_ keys:MeshKeys.Turn) { proof = (try? keys.sign.sign(signed)) ?? Data() }
    func genuine(_ keys:Data) -> Bool {
        near.count <= 32 && veil.count <= 256 && past.count <= 8 && gives.mind.utf8.count <= 120 && gives.chains.count <= 16 && gives.chains.allSatisfy { $0.count == 8 } && MeshSigner.check(keys,proof,signed)
    }
    static func token(_ secret:Data,_ address:MeshAddress) -> Data { Data(HMAC<SHA256>.authenticationCode(for:Data(address.utf8),using:SymmetricKey(data:secret))).prefix(8) }
    static func trace(_ old:MeshAddress,_ new:MeshAddress) -> Data { MeshCode.hash(Data(new.utf8),Data(old.utf8)).prefix(8) }
}
/// "Still here, and nothing has changed." A fiftieth of a beacon, which matters over Bluetooth.
struct MeshBeat:Codable,Sendable {
    let address:MeshAddress, turn:UInt64, of:Data
    var proof = Data()
    private var signed:Data { MeshCode.hash(Data("starmesh beat 2".utf8),Data(address.utf8),Data("\(turn)".utf8),of) }
    init(_ beacon:MeshBeacon,_ turn:UInt64,_ keys:MeshKeys.Turn) { address = beacon.address; self.turn = turn; of = beacon.content; proof = (try? keys.sign.beat(signed)) ?? Data() }
    func genuine(_ keys:Data) -> Bool { MeshSigner.beats(keys,proof,signed) }
}

/// What travels. Nodes on the way see the two addresses and nothing of the body.
struct MeshPacket:Codable,Sendable {
    let id:String
    let from:MeshAddress
    /// Empty for the room that everyone near is in.
    let to:MeshAddress
    var hops:Int
    /// Seconds. What waits for days travels as a bundle, which counts its age itself.
    let born:Int
    /// May wait on the way until the other side is there.
    let waits:Bool
    /// Part of a tunnel between two nodes that are both there, and not a letter of its own.
    var tunnel = false
    /// The body is a bundle that was carried here.
    var bundle = false
    var body:Data
    static let life = MeshPost.longest, reach = 8, most = 600_000
    var fresh:Bool { let age = Int(Date().timeIntervalSince1970) - born; return age > -900 && age < Self.life }
}

enum MeshFrame:Codable,Sendable {
    /// The first closed words on a line: the keys of the day, and proof that they are on this line.
    case hello(MeshPassport,beacon:MeshBeacon,bond:Data)
    case passport(MeshPassport)
    /// Asks a neighbour for the passport and the last beacon of someone it has spoken of.
    case want(MeshAddress)
    case beacon(MeshBeacon,hops:Int)
    case beat(MeshBeat,hops:Int)
    case packet(MeshPacket)
    /// What each side carries, said when two devices meet, and the bundles the other one lacks.
    case list(BundleList), bundle(Data)
    /// Letters that have arrived.
    case gone([BundleKey])
    case ping(UInt64), pong(UInt64)
    /// A key made just now, and the secret wrapped for it. After it the line has nothing left of its old keys.
    case fresh(Data), mixed(Data)
}

/// Any way to move whole pieces of data to one device nearby.
protocol MeshPipe:AnyObject,Sendable {
    var kind:MeshLinkKind { get }
    var arriving:AsyncStream<Data> { get }
    func send(_ data:Data) async throws
    func close()
}

/// Tells a line of bytes where each piece ends.
struct MeshFramer:Sendable {
    static let most = 1_200_000
    private var held = Data()
    static func wrap(_ data:Data) -> Data { withUnsafeBytes(of:UInt32(data.count).bigEndian) { Data($0) } + data }
    mutating func take(_ data:Data) throws -> [Data] {
        held.append(data)
        var out:[Data] = [], at = held.startIndex
        while held.endIndex - at >= 4 {
            let size = held[at..<at+4].reduce(0) { $0 << 8 | Int($1) }
            guard size <= Self.most else { throw MeshFault.tooLarge }
            guard held.endIndex - at - 4 >= size else { break }
            out.append(Data(held[at+4..<at+4+size])); at += 4 + size
        }
        if at > held.startIndex { held = Data(held[at...]) }
        return out
    }
}

/// Two nodes in one process, for tests.
final class MeshLoop:MeshPipe,@unchecked Sendable {
    let kind = MeshLinkKind.loop, arriving:AsyncStream<Data>
    private let into:AsyncStream<Data>.Continuation
    private var other:AsyncStream<Data>.Continuation?
    /// Everything that passed, as someone listening would see it.
    nonisolated(unsafe) var heard:((Data)->Data)?
    private init() { (arriving,into) = AsyncStream.makeStream() }
    static func pair() -> (MeshLoop,MeshLoop) { let a = MeshLoop(), b = MeshLoop(); a.other = b.into; b.other = a.into; return (a,b) }
    func send(_ data:Data) async throws { guard let other else { throw MeshFault.closed }; if case .terminated = other.yield(heard?(data) ?? data) { throw MeshFault.closed } }
    func close() { other?.finish(); into.finish() }
}
