import Foundation
import MultipeerConnectivity
import Network

/// One kind of radio. It finds devices and hands over a line to each.
protocol MeshPort:AnyObject,Sendable {
    var kind:MeshLinkKind { get }
    /// With `seen` off this device looks for others but does not say that it is there.
    func start(_ address:MeshAddress,seen:Bool,line:@escaping @Sendable (any MeshPipe)->Void,state:@escaping @Sendable (MeshPortState)->Void)
    func stop()
}
enum MeshPortState:Sendable,Equatable { case off, looking, denied, missing }

// MARK: Wi-Fi, with or without a network

final class WirePipe:MeshPipe,@unchecked Sendable {
    let kind = MeshLinkKind.wifi, arriving:AsyncStream<Data>
    private let into:AsyncStream<Data>.Continuation, line:NWConnection
    private var framer = MeshFramer()
    var ended:(@Sendable ()->Void)?
    init(_ line:NWConnection) { self.line = line; (arriving,into) = AsyncStream.makeStream() }
    func open(_ queue:DispatchQueue,ready:@escaping @Sendable ()->Void) {
        line.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: ready(); self?.read()
            case .failed,.cancelled: self?.finish()
            default: break
            }
        }
        line.start(queue:queue)
    }
    private func finish() { into.finish(); ended?(); ended = nil }
    private func read() {
        line.receive(minimumIncompleteLength:1,maximumLength:262_144) { [weak self] data,_,over,fault in
            guard let self else { return }
            if let data { do { for piece in try framer.take(data) { into.yield(piece) } } catch { close(); return } }
            if over || fault != nil { close() } else { read() }
        }
    }
    func send(_ data:Data) async throws {
        try await withCheckedThrowingContinuation { (next:CheckedContinuation<Void,any Error>) in
            line.send(content:MeshFramer.wrap(data),completion:.contentProcessed { fault in if let fault { next.resume(throwing:fault) } else { next.resume() } })
        }
    }
    func close() { line.cancel(); into.finish() }
}
final class WirePort:MeshPort,@unchecked Sendable {
    let kind = MeshLinkKind.wifi
    private static let type = "_starmesh-w._tcp"
    private let queue = DispatchQueue(label:"starmesh.wifi")
    private var listener:NWListener?, browser:NWBrowser?
    private var found:[String:NWEndpoint] = [:], open:Set<String> = [], tries:[String:Int] = [:]
    private var mine = "", seen = true, running = false
    private var line:(@Sendable (any MeshPipe)->Void)?, state:(@Sendable (MeshPortState)->Void)?
    private static var way:NWParameters {
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.enableKeepalive = true; tcp.keepaliveIdle = 15; tcp.keepaliveInterval = 5; tcp.keepaliveCount = 3; tcp.connectionTimeout = 10
        let way = NWParameters(tls:nil,tcp:tcp)
        // Two phones can reach each other over their own Wi-Fi, without any network around them. Never over the mobile network.
        way.includePeerToPeer = true; way.prohibitedInterfaceTypes = [.cellular]; way.preferNoProxies = true
        return way
    }
    func start(_ address:MeshAddress,seen:Bool,line:@escaping @Sendable (any MeshPipe)->Void,state:@escaping @Sendable (MeshPortState)->Void) {
        queue.async { [self] in
            halt(); mine = address; self.seen = seen; running = true; self.line = line; self.state = state
            if seen { listen() }
            browse()
        }
    }
    private func listen() {
        guard running, let made = try? NWListener(using:Self.way) else { return }
        made.service = .init(name:mine,type:Self.type)
        made.newConnectionHandler = { [weak self] one in guard let self else { return }; let pipe = WirePipe(one); pipe.open(queue) { self.line?(pipe) } }
        made.stateUpdateHandler = { [weak self,weak made] now in guard let self, made === listener else { return }; if case .failed(let fault) = now { told(fault); made?.cancel(); listener = nil; queue.asyncAfter(deadline:.now() + 4) { if self.running, self.listener == nil { self.listen() } } } }
        listener = made; made.start(queue:queue)
    }
    private func browse() {
        guard running else { return }
        let made = NWBrowser(for:.bonjour(type:Self.type,domain:nil),using:Self.way)
        made.stateUpdateHandler = { [weak self,weak made] now in
            guard let self, made === browser else { return }
            switch now {
            case .ready: state?(.looking)
            case .waiting(let fault): told(fault)
            case .failed(let fault): told(fault); made?.cancel(); browser = nil; queue.asyncAfter(deadline:.now() + 4) { if self.running, self.browser == nil { self.browse() } }
            default: break
            }
        }
        made.browseResultsChangedHandler = { [weak self,weak made] results,_ in
            guard let self, made === browser else { return }
            found = [:]
            for one in results { if case .service(let name,_,_,_) = one.endpoint, name != mine { found[name] = one.endpoint } }
            let there = found; tries = tries.filter { there[$0.key] != nil }
            for name in found.keys { reach(name) }
        }
        browser = made; made.start(queue:queue)
    }
    private func told(_ fault:NWError) { if case .dns(let code) = fault, code == -65570 { state?(.denied) } }
    /// Of two devices the one with the smaller address calls, so there is one line and not two.
    private func reach(_ name:String) {
        guard running, let end = found[name], !open.contains(name), !seen || mine < name else { return }
        open.insert(name)
        let pipe = WirePipe(NWConnection(to:end,using:Self.way))
        pipe.ended = { [weak self] in self?.queue.async { [weak self] in
            guard let self else { return }
            self.open.remove(name)
            let count = min(5,(self.tries[name] ?? 0) + 1); self.tries[name] = count
            self.queue.asyncAfter(deadline:.now() + Double(1 << count) * .random(in:0.5...1)) { self.reach(name) }
        } }
        pipe.open(queue) { [weak self] in self?.tries[name] = 0; self?.line?(pipe) }
    }
    private func halt() { running = false; listener?.cancel(); browser?.cancel(); listener = nil; browser = nil; found = [:]; open = []; tries = [:] }
    func stop() { queue.async { [self] in halt(); state?(.off) } }
}

// MARK: Multipeer Connectivity

final class PeerPipe:NSObject,MeshPipe,MCSessionDelegate,@unchecked Sendable {
    let kind = MeshLinkKind.multipeer, arriving:AsyncStream<Data>
    private let into:AsyncStream<Data>.Continuation
    let session:MCSession
    var ready:(@Sendable ()->Void)?, ended:(@Sendable ()->Void)?
    // The lines of StarMesh are closed already, with keys that both sides check.
    init(_ me:MCPeerID) { session = MCSession(peer:me,securityIdentity:nil,encryptionPreference:.none); (arriving,into) = AsyncStream.makeStream(); super.init(); session.delegate = self }
    /// One message may hold about a hundred thousand bytes, so longer ones go in parts. The first byte says if more follows.
    func send(_ data:Data) async throws {
        guard !session.connectedPeers.isEmpty else { throw MeshFault.closed }
        var at = data.startIndex
        repeat {
            let end = min(data.endIndex,at + 60_000)
            try session.send(Data([end < data.endIndex ? 1 : 0]) + data[at..<end],toPeers:session.connectedPeers,with:.reliable)
            at = end
        } while at < data.endIndex
        // The session keeps everything it is given. A little rest keeps its queue short.
        if data.count > 20_000 { try await Task.sleep(for:.milliseconds(4)) }
    }
    private var held = Data()
    func session(_ session:MCSession,didReceive data:Data,fromPeer peerID:MCPeerID) {
        guard let more = data.first, held.count + data.count <= MeshFramer.most else { close(); return }
        held.append(data.dropFirst())
        if more == 0 { into.yield(held); held = Data() }
    }
    func session(_ session:MCSession,peer peerID:MCPeerID,didChange state:MCSessionState) {
        switch state { case .connected: ready?(); ready = nil; case .notConnected: into.finish(); ended?(); ended = nil; default: break }
    }
    func close() { session.disconnect(); into.finish(); ended?(); ended = nil }
    func session(_ session:MCSession,didReceive stream:InputStream,withName streamName:String,fromPeer peerID:MCPeerID) { stream.close() }
    func session(_ session:MCSession,didStartReceivingResourceWithName resourceName:String,fromPeer peerID:MCPeerID,with progress:Progress) { progress.cancel() }
    func session(_ session:MCSession,didFinishReceivingResourceWithName resourceName:String,fromPeer peerID:MCPeerID,at localURL:URL?,withError error:(any Error)?) {}
}
final class PeerPort:NSObject,MeshPort,MCNearbyServiceAdvertiserDelegate,MCNearbyServiceBrowserDelegate,@unchecked Sendable {
    let kind = MeshLinkKind.multipeer
    private let queue = DispatchQueue(label:"starmesh.multipeer")
    private var me:MCPeerID?, shown:MCNearbyServiceAdvertiser?, looking:MCNearbyServiceBrowser?, seen = true
    private var open:[String:PeerPipe] = [:], found:[String:MCPeerID] = [:]
    private var line:(@Sendable (any MeshPipe)->Void)?, state:(@Sendable (MeshPortState)->Void)?
    func start(_ address:MeshAddress,seen:Bool,line:@escaping @Sendable (any MeshPipe)->Void,state:@escaping @Sendable (MeshPortState)->Void) {
        queue.async { [self] in
            halt(); let me = MCPeerID(displayName:address); self.me = me; self.seen = seen; self.line = line; self.state = state
            if seen { shown = MCNearbyServiceAdvertiser(peer:me,discoveryInfo:nil,serviceType:"starmesh-mc"); shown?.delegate = self; shown?.startAdvertisingPeer() }
            looking = MCNearbyServiceBrowser(peer:me,serviceType:"starmesh-mc"); looking?.delegate = self; looking?.startBrowsingForPeers()
            state(.looking)
        }
    }
    private func pipe(_ name:String) -> PeerPipe {
        let made = PeerPipe(me!)
        made.ready = { [weak self,weak made] in if let self, let made { line?(made) } }
        made.ended = { [weak self,weak made] in self?.queue.async { guard let self, self.open[name] === made else { return }; self.open[name] = nil; self.queue.asyncAfter(deadline:.now() + .random(in:4...9)) { self.reach(name) } } }
        open[name] = made
        return made
    }
    private func reach(_ name:String) { guard let peer = found[name], open[name] == nil, let me, !seen || me.displayName < name else { return }; looking?.invitePeer(peer,to:pipe(name).session,withContext:nil,timeout:15) }
    func advertiser(_ advertiser:MCNearbyServiceAdvertiser,didReceiveInvitationFromPeer peerID:MCPeerID,withContext context:Data?,invitationHandler:@escaping (Bool,MCSession?)->Void) {
        nonisolated(unsafe) let answer = invitationHandler, peer = peerID
        queue.async { [self] in
            // Who it is shows when the line is there. Too many at once are turned away.
            guard me != nil, open.count < 12 else { answer(false,nil); return }
            open[peer.displayName]?.close(); answer(true,pipe(peer.displayName).session)
        }
    }
    func browser(_ browser:MCNearbyServiceBrowser,foundPeer peerID:MCPeerID,withDiscoveryInfo info:[String:String]?) { nonisolated(unsafe) let peer = peerID; queue.async { [self] in guard peer.displayName != me?.displayName else { return }; found[peer.displayName] = peer; reach(peer.displayName) } }
    func browser(_ browser:MCNearbyServiceBrowser,lostPeer peerID:MCPeerID) { let name = peerID.displayName; queue.async { [self] in found[name] = nil } }
    func browser(_ browser:MCNearbyServiceBrowser,didNotStartBrowsingForPeers error:any Error) { state?(.denied) }
    func advertiser(_ advertiser:MCNearbyServiceAdvertiser,didNotStartAdvertisingPeer error:any Error) { state?(.denied) }
    private func halt() { shown?.stopAdvertisingPeer(); looking?.stopBrowsingForPeers(); shown = nil; looking = nil; let all = open.values; open = [:]; found = [:]; me = nil; all.forEach { $0.close() } }
    func stop() { queue.async { [self] in halt(); state?(.off) } }
}
