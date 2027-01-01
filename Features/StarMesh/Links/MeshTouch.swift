import CoreNFC
import NearbyInteraction
import UIKit

/// Two phones held against each other swap their cards. The cards travel over StarMesh; how close the phones are is measured
/// by their radios for distance. Because a third device could pass a measurement on, both screens then show the same four
/// digits, and a card counts as checked only when both people have seen them.
@MainActor @Observable final class MeshTouch:NSObject,NISessionDelegate {
    enum Phase:Equatable { case idle, near(Double), compare(MeshCard,MeshAddress,String), refused }
    private(set) var phase = Phase.idle
    static var can:Bool { NISession.deviceCapabilities.supportsPreciseDistanceMeasurement }
    private struct Peer { let session:NISession, number:Data; var sum:Data?, theirs:Data?, card:MeshCard?, close = false, told = false }
    @ObservationIgnored private var peers:[MeshAddress:Peer] = [:]
    @ObservationIgnored private var asking:Task<Void,Never>?
    @ObservationIgnored private weak var hub:MeshHub?
    /// Meters at which the phones count as held together, and at which the other card begins to shine through.
    private static let touch:Float = 0.09, shine:Float = 0.6

    func start(_ hub:MeshHub) {
        guard Self.can, asking == nil else { return }
        self.hub = hub
        hub.onTouch = { [weak self] word,card,address in self?.take(word,card,address) }
        asking = Task { [weak self] in while !Task.isCancelled { self?.look(); try? await Task.sleep(for:.seconds(2)) } }
    }
    func stop() {
        asking?.cancel(); asking = nil; hub?.onTouch = { _,_,_ in }
        for (address,peer) in peers { peer.session.invalidate(); if let hub { Task { await hub.touch(.gone,address) } } }
        peers = [:]; phase = .idle
    }
    /// Only devices in direct reach can be held against this one.
    private func look() {
        guard let hub, hub.running else { return }
        for id in peers.keys where hub.map.nodes[id] == nil { drop(id) }
        for node in hub.map.nodes.values where node.steps == 1 && peers.count < 4 && peers[node.id] == nil { open(node.id) }
        for (address,peer) in peers where peer.sum == nil { invite(address) }
    }
    private func open(_ address:MeshAddress) { let session = NISession(); session.delegate = self; session.delegateQueue = .main; peers[address] = Peer(session:session,number:MeshCode.random(32)) }
    private func invite(_ address:MeshAddress) {
        guard let hub, let peer = peers[address], let token = peer.session.discoveryToken, let data = try? NSKeyedArchiver.archivedData(withRootObject:token,requiringSecureCoding:true) else { return }
        Task { await hub.touch(.here(token:data,sum:Self.sum(hub.me,peer.number)),address) }
    }
    private static func sum(_ who:MeshPersonID,_ number:Data) -> Data { MeshCode.hash(Data("starmesh touch".utf8),Data(who.utf8),number) }
    private func drop(_ address:MeshAddress) { peers.removeValue(forKey:address)?.session.invalidate(); if case .near = phase { phase = .idle } }

    private func take(_ word:MeshTouchWord,_ card:MeshCard,_ address:MeshAddress) {
        switch word {
        case .here(let token,let sum):
            guard hub?.map.nodes[address]?.steps == 1, sum.count == 32, token.count < 4096, let theirs = try? NSKeyedUnarchiver.unarchivedObject(ofClass:NIDiscoveryToken.self,from:token) else { return }
            if peers[address]?.sum == sum { return }
            // They began anew, so this side does too.
            if peers[address]?.sum != nil { drop(address) }
            if peers[address] == nil { guard peers.count < 4 else { return }; open(address) }
            peers[address]!.sum = sum; peers[address]!.card = card
            peers[address]!.session.run(NINearbyPeerConfiguration(peerToken:theirs)); invite(address)
        case .number(let number):
            guard let peer = peers[address], let sum = peer.sum, let card = peer.card, number.count == 32 else { return }
            guard Self.sum(card.id,number) == sum else { drop(address); phase = .refused; return }
            peers[address]!.theirs = number; meet(address)
        case .gone: drop(address)
        }
    }
    /// The number is told only after theirs was promised, and only when this phone has felt the other one too.
    private func meet(_ address:MeshAddress) {
        guard let hub, var peer = peers[address], peer.close, peer.sum != nil, let card = peer.card else { return }
        if !peer.told { peer.told = true; peers[address] = peer; let mine = peer.number; Task { await hub.touch(.number(mine),address) } }
        guard let theirs = peer.theirs, !comparing else { return }
        let both = [Data(hub.me.utf8) + peer.number,Data(card.id.utf8) + theirs].sorted { $0.lexicographicallyPrecedes($1) }, sum = [UInt8](MeshCode.hash(Data("starmesh digits".utf8),both[0],both[1]))
        let digits = sum.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 10_000
        phase = .compare(card,address,String(format:"%04d",digits)); TouchFeedback.shared.play(.success)
    }
    private var comparing:Bool { if case .compare = phase { true } else { false } }
    /// Both have seen the same digits, or not.
    func answer(_ same:Bool) -> MeshPersonID? {
        guard case .compare(let card,let address,_) = phase, let hub else { return nil }
        drop(address)
        guard same else { phase = .refused; TouchFeedback.shared.play(.warning); return nil }
        phase = .idle; return hub.touched(card,address)
    }
    func again() { if phase == .refused { phase = .idle } }

    nonisolated func session(_ session:NISession,didUpdate nearbyObjects:[NINearbyObject]) {
        guard let far = nearbyObjects.first?.distance else { return }
        MainActor.assumeIsolated {
            guard let address = peers.first(where:{ $0.value.session === session })?.key else { return }
            if far < Self.touch, peers[address]?.close == false { peers[address]!.close = true; meet(address) }
            guard !comparing, phase != .refused else { return }
            phase = far < Self.shine ? .near(Double(1 - max(0,far - Self.touch) / (Self.shine - Self.touch))) : .idle
        }
    }
    nonisolated func session(_ session:NISession,didRemove nearbyObjects:[NINearbyObject],reason:NINearbyObject.RemovalReason) { MainActor.assumeIsolated { if case .near = phase { phase = .idle } } }
    nonisolated func session(_ session:NISession,didInvalidateWith error:any Error) { MainActor.assumeIsolated { if let address = peers.first(where:{ $0.value.session === session })?.key { peers[address] = nil; if !comparing { phase = .idle } } } }
}

/// A card on an NFC tag: a sticker, a ring, a paper card. Whoever holds a phone to it gets the card.
@MainActor final class MeshSticker:NSObject,@preconcurrency NFCNDEFReaderSessionDelegate {
    static var can:Bool { NFCNDEFReaderSession.readingAvailable }
    private static var live:MeshSticker?
    private var session:NFCNDEFReaderSession?
    private let words:String?, done:(String)->Void
    private init(_ words:String?,_ done:@escaping (String)->Void) { self.words = words; self.done = done }
    static func write(_ card:String,_ done:@escaping ()->Void) { begin(card,meshText("Hold the top of your phone to the tag.")) { _ in done() } }
    static func read(_ done:@escaping (String)->Void) { begin(nil,meshText("Hold the top of your phone to a tag with a card on it."),done) }
    private static func begin(_ words:String?,_ hint:String,_ done:@escaping (String)->Void) {
        let made = MeshSticker(words,done), session = NFCNDEFReaderSession(delegate:made,queue:.main,invalidateAfterFirstRead:false)
        made.session = session; live = made; session.alertMessage = hint; session.begin()
    }
    func readerSessionDidBecomeActive(_ session:NFCNDEFReaderSession) {}
    func readerSession(_ session:NFCNDEFReaderSession,didInvalidateWithError error:any Error) { Self.live = nil }
    func readerSession(_ session:NFCNDEFReaderSession,didDetectNDEFs messages:[NFCNDEFMessage]) {}
    func readerSession(_ session:NFCNDEFReaderSession,didDetect tags:[any NFCNDEFTag]) {
        guard let tag = tags.first else { return }
        Task {
            do {
                try await session.connect(to:tag)
                let (state,room) = try await tag.queryNDEFStatus()
                guard state != .notSupported else { session.invalidate(errorMessage:meshText("This tag cannot hold a card.")); return }
                if let words {
                    guard state == .readWrite else { session.invalidate(errorMessage:meshText("This tag is locked.")); return }
                    guard let record = NFCNDEFPayload.wellKnownTypeURIPayload(string:words) else { return }
                    let message = NFCNDEFMessage(records:[record])
                    guard message.length <= room else { session.invalidate(errorMessage:meshText("This tag is too small. It needs room for %lld bytes.",message.length)); return }
                    try await tag.writeNDEF(message)
                    session.alertMessage = meshText("Your card is on the tag."); session.invalidate(); done("")
                } else {
                    guard let text = try await tag.readNDEF().records.lazy.compactMap({ $0.wellKnownTypeURIPayload()?.absoluteString }).first(where:{ MeshHub.read($0) != nil }) else { session.invalidate(errorMessage:meshText("This is not a StarMesh card.")); return }
                    session.invalidate(); done(text)
                }
            } catch { session.invalidate(errorMessage:meshText("The tag moved away too soon. Try again.")) }
        }
    }
}
