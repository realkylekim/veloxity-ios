import CryptoKit
import Foundation

/// One closed line to a neighbour. Small things go before large ones.
actor MeshLink {
    nonisolated let id = UUID(), kind:MeshLinkKind
    private let pipe:any MeshPipe
    private var lines:MeshHandshake.Lines?
    /// Large frames leave in slices, so that a word never waits for a picture.
    private struct Item { let data:Data; var at = 0, number:UInt16 = 0; var mix:SymmetricKey?; let done:CheckedContinuation<Void,any Error>? }
    private var urgent:[Item] = [], bulk:[Item] = [], number:UInt16 = 0
    private var parts:[UInt16:Data] = [:]
    private var pumping = false, ended = false
    private var fresh:XWingMLKEM768X25519.PrivateKey?, renewed = ContinuousClock.now
    private(set) var heard = ContinuousClock.now
    private(set) var renewals = 0
    var suite:MeshSuite? { lines?.suite }
    static let renew:Duration = .seconds(3600)
    private var slice:Int { switch kind { case .bluetooth: 3000; case .multipeer: 56_000; case .wifi,.loop: 64_000 } }
    init(_ pipe:any MeshPipe) { self.pipe = pipe; kind = pipe.kind }

    /// Agrees on keys, then runs until the line ends.
    func run(hello:(Data) async -> MeshFrame?,open:(MeshFrame,Data) async -> Bool,each:(MeshFrame,Int) async -> Void) async {
        defer { close() }
        let watch = Task { try? await Task.sleep(for:.seconds(12)); if !Task.isCancelled { self.giveUp() } }
        defer { watch.cancel() }
        do {
            let mine = MeshHandshake()
            try await pipe.send(mine.opening)
            var met = false, answer:MeshHandshake.Answer?
            for await data in pipe.arriving {
                heard = .now
                if lines == nil {
                    guard let mineAnswer = answer else { answer = try mine.answer(data); try await pipe.send(answer!.wrap); continue }
                    lines = try mine.lines(mineAnswer,data)
                    guard let first = await hello(lines!.bond) else { throw MeshFault.refused }
                    try await post(first)
                    continue
                }
                guard let whole = try gather(try lines!.open(data)) else { continue }
                guard let frame = MeshCode.open(MeshFrame.self,whole) else { throw MeshFault.broken }
                if !met {
                    guard await open(frame,lines!.bond) else { throw MeshFault.refused }
                    met = true; watch.cancel()
                    continue
                }
                switch frame {
                case .ping(let n): try await post(.pong(n))
                case .pong: break
                case .fresh(let key):
                    let made = try XWingMLKEM768X25519.PublicKey(rawRepresentation:key).encapsulate()
                    urgent.append(Item(data:MeshCode.pack(MeshFrame.mixed(made.encapsulated)),mix:made.sharedSecret,done:nil)); pump()
                case .mixed(let wrap):
                    guard let key = fresh else { throw MeshFault.broken }
                    lines!.mix(back:try key.decapsulate(wrap)); fresh = nil; renewals += 1
                default: await each(frame,whole.count)
                }
            }
        } catch {}
    }
    private func gather(_ piece:Data) throws -> Data? {
        guard piece.count >= 3 else { throw MeshFault.broken }
        let at = piece.startIndex, key = UInt16(piece[at + 1]) << 8 | UInt16(piece[at + 2]), rest = Data(piece.dropFirst(3))
        if piece[at] == 0 { return rest }
        guard parts[key] != nil || parts.count < 4, (parts[key]?.count ?? 0) + rest.count <= MeshFramer.most else { throw MeshFault.tooLarge }
        parts[key,default:Data()].append(rest)
        return piece[at] == 2 ? parts.removeValue(forKey:key) : nil
    }
    /// Asks the other side to close with new keys. Each side sees to what it receives.
    func refresh(force:Bool = false) async {
        guard lines != nil, fresh == nil, force || ContinuousClock.now - renewed > Self.renew, let key = try? XWingMLKEM768X25519.PrivateKey() else { return }
        fresh = key; renewed = .now
        try? await post(.fresh(key.publicKey.rawRepresentation))
    }
    private func giveUp() { close() }
    /// Returns once a large thing has left, so that whoever sends many does not fill the memory.
    func post(_ frame:MeshFrame,bulk large:Bool = false) async throws {
        guard !ended else { throw MeshFault.closed }
        let data = MeshCode.pack(frame)
        if large { try await withCheckedThrowingContinuation { bulk.append(Item(data:data,done:$0)); pump() } }
        else { guard urgent.count < 4000 else { throw MeshFault.full }; urgent.append(Item(data:data,done:nil)); pump() }
    }
    private func pump() {
        guard !pumping else { return }
        pumping = true
        Task {
            while !ended, !(urgent.isEmpty && bulk.isEmpty) {
                let quick = !urgent.isEmpty
                var item = quick ? urgent[0] : bulk[0]
                if item.at == 0 { number &+= 1; item.number = number }
                let end = min(item.data.count,item.at + slice), last = end == item.data.count
                let head = Data([item.at == 0 && last ? 0 : last ? 2 : 1,UInt8(item.number >> 8),UInt8(item.number & 255)])
                let piece = head + item.data[item.data.startIndex + item.at ..< item.data.startIndex + end]
                item.at = end
                // What comes while this piece leaves stands behind it, so the first place is still its own.
                if last { if quick { urgent.removeFirst() } else { bulk.removeFirst() } } else if quick { urgent[0] = item } else { bulk[0] = item }
                do {
                    let closed = try lines!.close(piece)
                    if last, let mix = item.mix { lines!.mix(out:mix) }
                    try await pipe.send(closed)
                    if last { item.done?.resume() }
                } catch { if last { item.done?.resume(throwing:error) }; close() }
            }
            pumping = false
        }
    }
    func close() {
        guard !ended else { return }
        ended = true
        pipe.close()
        bulk.forEach { $0.done?.resume(throwing:MeshFault.closed) }
        urgent = []; bulk = []
    }
}

/// So many bytes in a second and no more.
struct MeshPace:Sendable {
    var rate:Int
    private var left:Double, at = ContinuousClock.now
    init(_ rate:Int) { self.rate = rate; left = Double(rate) }
    /// How long to wait before these may go.
    mutating func take(_ bytes:Int) -> Duration {
        guard rate > 0 else { return .zero }
        let now = ContinuousClock.now, past = now - at
        at = now
        left = min(Double(rate),left + Double(rate) * (Double(past.components.seconds) + Double(past.components.attoseconds) / 1e18)) - Double(bytes)
        return left >= 0 ? .zero : .seconds(-left / Double(rate))
    }
}
