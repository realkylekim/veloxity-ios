import CryptoKit
import Foundation

/// A value as a station says it: the same few parts of CBOR that a bundle is made of, and signs and gaps besides.
indirect enum StationValue:Sendable,Equatable {
    case number(UInt64), negative(Int64), bytes(Data), text(String), list([StationValue]), yes(Bool), none
    init(_ n:Int) { self = n < 0 ? .negative(Int64(n)) : .number(UInt64(n)) }
    func write(_ out:inout Cbor) {
        switch self {
        case .number(let n): out.number(n); case .negative(let n): out.head(1,UInt64(-1 - n)); case .bytes(let d): out.bytes(d); case .text(let s): out.text(s)
        case .list(let all): out.list(all.count); for one in all { one.write(&out) }
        case .yes(let on): out.raw(Data([on ? 0xf5 : 0xf4])); case .none: out.raw(Data([0xf6]))
        }
    }
    var data:Data { var out = Cbor(); write(&out); return out.data }
    static func read(_ data:Data) -> StationValue? { var r = Cbor.Reader(data); guard let one = try? read(&r,0), r.done else { return nil }; return one }
    private static func read(_ r:inout Cbor.Reader,_ deep:Int) throws -> StationValue {
        guard deep < 8, let next = r.next else { throw MeshFault.broken }
        switch next >> 5 {
        case 0: return .number(try r.number())
        case 1: let n = try r.head(1); guard n < UInt64(Int64.max) else { throw MeshFault.broken }; return .negative(-1 - Int64(n))
        case 2: return .bytes(try r.bytes()); case 3: return .text(try r.text())
        case 4: let n = try r.head(4); guard n <= 4096 else { throw MeshFault.broken }; return .list(try (0..<n).map { _ in try read(&r,deep + 1) })
        default: switch try r.byte() { case 0xf4: return .yes(false); case 0xf5: return .yes(true); case 0xf6: return .none; default: throw MeshFault.broken }
        }
    }
    var int:Int { switch self { case .number(let n): Int(clamping:n); case .negative(let n): Int(n); default: 0 } }
    var string:String { if case .text(let s) = self { s } else { "" } }
    var blob:Data { if case .bytes(let d) = self { d } else { Data() } }
    var on:Bool { self == .yes(true) }
    var all:[StationValue] { if case .list(let l) = self { l } else { [] } }
    /// Past the end there is nothing, so a station that says less than expected does no harm.
    subscript(_ at:Int) -> StationValue { let l = all; return l.indices.contains(at) ? l[at] : .none }
    /// The rows of a list that is written without borders.
    func rows(_ wide:Int) -> [StationValue] { let l = all; return stride(from:0,to:l.count - l.count % wide,by:wide).map { .list(Array(l[$0..<$0 + wide])) } }
}

enum StationReach:String,Codable,Sendable { case wifi, bluetooth }
/// Bytes to and from a station, whatever carries them.
protocol StationPipe:Sendable {
    var reach:StationReach { get }
    var arriving:AsyncStream<Data> { get }
    func send(_ data:Data) async throws
    func signal() async -> Int?
    func close()
}

enum StationFault:Error,Equatable { case closed, slow, impostor, said(StationLine.State)
    var text:String {
        switch self {
        case .closed: meshText("The connection to the station was lost.")
        case .slow: meshText("The station does not answer.")
        case .impostor: meshText("This is not the station you know. It has another key.")
        case .said(let state):
            switch state {
            case .denied: meshText("Only the owner may do this."); case .missing: meshText("The station no longer has this."); case .full: meshText("The station has no room for this.")
            case .unable: meshText("This board cannot do that."); case .broken: meshText("It arrived damaged. Try again."); case .busy: meshText("The station is busy. Try again in a minute.")
            case .unsigned: meshText("The signature does not hold, so the station refused the firmware."); case .have: meshText("The station has this already."); default: meshText("The station did not accept this.")
            }
        }
    }
}

/// A closed line to one station. Every line has keys of its own, and the station proves with the key it was born with that
/// it is the one at the other end. This is classical cryptography: what must hold against a quantum computer, the letters,
/// is closed before it comes here and stays closed on the station.
actor StationLine {
    enum Op:Int,Sendable { case info = 1, enter, claim, status, config, configure, ask, people, person, clock
        case mailList = 16, mailPut, mailGet, mailGone, mailKeys
        case shelfList = 32, shelfPut, shelfGet, shelfDrop, shelfFlag
        case fwBegin = 48, fwData, fwEnd, fwBack, fwState
        case restart = 64, reset, blink, backup, restore }
    enum State:Int,Sendable { case ok, bad, denied, missing, full, unable, broken, busy, unsigned, have }
    /// The most bytes of a file in one question.
    static let piece = 3072, most = 4096
    nonisolated let pipe:any StationPipe
    private(set) var key = Data()
    private var mark = Data(), out:SymmetricKey?, into:SymmetricKey?, sent:UInt64 = 0, got:UInt64 = 0, number = 0
    private var framer = MeshFramer(), waiting:(Int,CheckedContinuation<Data,any Error>)?, turn = 0, over = false
    private var last:Task<Void,Never>?
    /// Seconds from a question to its answer.
    private(set) var delay = 0.0
    private(set) var moved = 0
    init(_ pipe:any StationPipe) { self.pipe = pipe }

    /// Opens the line. `known` is the key that this station had before.
    func open(_ known:Data? = nil) async throws {
        Task { [weak self,pipe] in for await bytes in pipe.arriving { await self?.take(bytes) }; await self?.finish(.closed) }
        let once = P256.KeyAgreement.PrivateKey(), hello = Data([1]) + Data("SMS1".utf8) + once.publicKey.x963Representation + MeshCode.random(16)
        let back = try await round(hello)
        guard back.count == 211, back.first == 2, let station = try? P256.Signing.PublicKey(x963Representation:back[1..<66]), let theirs = try? P256.KeyAgreement.PublicKey(x963Representation:back[66..<131]),
              let sign = try? P256.Signing.ECDSASignature(rawRepresentation:back[147..<211]), station.isValidSignature(sign,for:SHA256.hash(data:Data("starmesh station 1 welcome".utf8) + hello + back[..<147])),
              let shared = try? once.sharedSecretFromKeyAgreement(with:theirs) else { finish(.impostor); throw StationFault.impostor }
        key = Data(back[1..<66])
        if let known, known != key { finish(.impostor); throw StationFault.impostor }
        mark = Data(SHA256.hash(data:Data("starmesh station 1".utf8) + hello + back))
        out = shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:mark,sharedInfo:Data("to station".utf8),outputByteCount:32); into = shared.hkdfDerivedSymmetricKey(using:SHA256.self,salt:mark,sharedInfo:Data("from station".utf8),outputByteCount:32)
    }
    /// Says who is calling. The station then knows whether it is its owner, a member or a guest.
    func enter(_ me:P256.Signing.PrivateKey) async throws -> (role:StationRole,waits:Bool) {
        let said = try me.signature(for:SHA256.hash(data:Data("starmesh station 1 enter".utf8) + mark))
        let back = try await call(.enter,.bytes(me.publicKey.x963Representation),.bytes(said.rawRepresentation))
        return (StationRole(rawValue:back[0].int) ?? .guest,back[1].on)
    }
    /// The code itself never goes over the line, only a proof that it is known here.
    func claim(_ code:String,_ me:P256.Signing.PrivateKey,owner:String,name:String) async throws {
        let proof = code.isEmpty ? Data() : Data(HMAC<SHA256>.authenticationCode(for:Data("claim".utf8) + mark + me.publicKey.x963Representation,using:SymmetricKey(data:Data(code.utf8))))
        _ = try await call(.claim,.bytes(proof),.text(Self.short(owner,32)),.text(Self.short(name,32)))
    }
    /// A station counts bytes, not letters.
    static func short(_ text:String,_ bytes:Int) -> String { var out = text; while out.utf8.count > bytes { out.removeLast() }; return out }

    /// One question and its answer. Questions wait for one another.
    @discardableResult func call(_ op:Op,_ args:StationValue...) async throws -> StationValue { try await call(op,args) }
    @discardableResult func call(_ op:Op,_ args:[StationValue]) async throws -> StationValue {
        let before = last, job = Task { await before?.value; return try await ask(op,args) }
        last = Task { _ = try? await job.value }
        return try await job.value
    }
    private func ask(_ op:Op,_ args:[StationValue]) async throws -> StationValue {
        guard let out, let into else { throw StationFault.closed }
        number += 1
        let words = StationValue.list([.init(number),.init(op.rawValue)] + args).data
        guard words.count + 17 <= Self.most else { throw StationFault.said(.full) }
        let closed = try AES.GCM.seal(words,using:out,nonce:Self.nonce(sent),authenticating:Data([3])); sent += 1
        let back = try await round(Data([3]) + closed.ciphertext + closed.tag)
        guard back.count > 17, back.first == 3, let box = try? AES.GCM.SealedBox(nonce:Self.nonce(got),ciphertext:back[(back.startIndex + 1)..<(back.endIndex - 16)],tag:back.suffix(16)), let plain = try? AES.GCM.open(box,using:into,authenticating:Data([3])), let said = StationValue.read(plain), said[0].int == number else { finish(.closed); throw StationFault.closed }
        got += 1
        let state = State(rawValue:said[1].int) ?? .bad
        guard state == .ok else { throw StationFault.said(state) }
        return said[2]
    }
    private static func nonce(_ n:UInt64) -> AES.GCM.Nonce { try! .init(data:Data(count:4) + withUnsafeBytes(of:n.bigEndian) { Data($0) }) }
    private func round(_ frame:Data) async throws -> Data {
        guard !over else { throw StationFault.closed }
        turn += 1; let mine = turn, start = ContinuousClock.now
        let back:Data = try await withCheckedThrowingContinuation { next in
            waiting = (mine,next)
            Task { do { try await pipe.send(MeshFramer.wrap(frame)) } catch { finish(.closed) } }
            Task { try? await Task.sleep(for:.seconds(25)); if waiting?.0 == mine { finish(.slow) } }
        }
        let took = (ContinuousClock.now - start) / .seconds(1); delay = delay == 0 ? took : delay * 0.7 + took * 0.3; moved += frame.count + back.count
        return back
    }
    private func take(_ bytes:Data) {
        guard let frames = try? framer.take(bytes) else { finish(.closed); return }
        for one in frames { guard one.count <= Self.most, let next = waiting else { finish(.closed); return }; waiting = nil; next.1.resume(returning:one) }
    }
    private func finish(_ why:StationFault) { guard !over else { return }; over = true; pipe.close(); let next = waiting; waiting = nil; next?.1.resume(throwing:why) }
    func close() { finish(.closed) }
    var closed:Bool { over }
}
