import Foundation
import NetworkExtension
import Network

/// The tunnel of the system. It is a node of its own in the mesh: iOS may close the app at any time, and the internet of the
/// whole device must not depend on that.
final class PacketTunnelProvider:NEPacketTunnelProvider {
    private var node:MeshNode?, client:NetClient?, clock:Task<Void,Never>?
    private let ports:[any MeshPort] = [WirePort(),BluePort()]
    private var brief:NetBrief?

    override func startTunnel(options:[String:NSObject]? = nil) async throws {
        guard let brief = NetBrief.read() else { throw NEVPNError(.configurationInvalid) }
        self.brief = brief
        try await setTunnelNetworkSettings(Self.settings(brief.wish))
        let node = MeshNode(keys:MeshKeys(MeshKeychain(),part:NetBrief.part),policy:Self.policy(brief),folder:nil)
        await node.set(known:brief.known,blocked:brief.blocked)
        let flow = packetFlow
        let client = NetClient(node,wish:brief.wish,trust:brief.trust) { packets in flow.writePackets(packets,withProtocols:packets.map { NSNumber(value:($0.first ?? 0) >> 4 == 6 ? AF_INET6 : AF_INET) }) }
        self.node = node; self.client = client
        _ = await node.turnKeys(); await node.start()
        // The system shows this as "reconnecting". Packets wait or are held back meanwhile, as the owner has chosen.
        await client.start { [weak self] now in self?.reasserting = !now }
        await look()
        clock = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for:.seconds(60)); if await self?.node?.turnKeys() == true { await self?.look() } } }
        read()
    }
    override func stopTunnel(with reason:NEProviderStopReason) async { clock?.cancel(); ports.forEach { $0.stop() }; await client?.stop(); client = nil; node = nil }
    /// Only looks for others and does not show itself: the app on this device stands for it.
    private func look() async {
        guard let node else { return }
        let address = await node.keys.now.address
        for port in ports where port.kind != .bluetooth || brief?.bluetooth == true { port.start(address,seen:false) { pipe in Task { await node.attach(pipe) } } state:{ _ in } }
    }
    private func read() {
        packetFlow.readPackets { [weak self] packets,_ in
            guard let self, let client else { return }
            // The next ones are taken when these are done, so they never pile up in the little memory there is.
            Task { await client.take(packets); self.read() }
        }
    }
    override func handleAppMessage(_ message:Data) async -> Data? {
        switch message {
        case NetMessage.report: return await client.asyncMap { MeshCode.pack(await $0.report()) }
        case NetMessage.again:
            guard let brief = NetBrief.read(), let node, let client else { return nil }
            self.brief = brief
            await node.set(Self.policy(brief)); await node.set(known:brief.known,blocked:brief.blocked); await client.set(brief.wish,trust:brief.trust)
            return Data()
        default: return nil
        }
    }
    override func wake() { Task { await look() } }

    private static func policy(_ brief:NetBrief) -> MeshPolicy { var p = MeshPolicy(); p.name = brief.label; p.sight = brief.sight; p.relay = false; p.store = 0; return p }
    private static func settings(_ wish:NetWish) -> NEPacketTunnelNetworkSettings {
        let made = NEPacketTunnelNetworkSettings(tunnelRemoteAddress:"127.0.0.1")
        made.mtu = NSNumber(value:NetStack.mtu)
        let four = NEIPv4Settings(addresses:[NetStack.me.description],subnetMasks:["255.255.255.0"]), six = NEIPv6Settings(addresses:[NetStack.me6.description],networkPrefixLengths:[64])
        let through = wish.rules.filter { $0.way != .direct }, ranges = through.compactMap { rule -> (NetHost,Int)? in let p = rule.what.split(separator:"/"); return p.first.flatMap { NetHost(String($0)) }.map { ($0,p.count > 1 ? Int(p[1]) ?? 32 : $0.bytes.count * 8) } }
        // Rules that name only addresses need only those addresses. Names are known only to who answers for them.
        let few = wish.reach == .listed && ranges.count == through.count
        if few {
            four.includedRoutes = ranges.filter { !$0.0.six }.map { NEIPv4Route(destinationAddress:$0.0.description,subnetMask:mask($0.1)) }
            six.includedRoutes = ranges.filter { $0.0.six }.map { NEIPv6Route(destinationAddress:$0.0.description,networkPrefixLength:NSNumber(value:$0.1)) }
        } else {
            four.includedRoutes = [.default()]; six.includedRoutes = [.default()]
            let names = NEDNSSettings(servers:[NetStack.server.description,NetStack.server6.description]); names.matchDomains = [""]; made.dnsSettings = names
        }
        made.ipv4Settings = four; made.ipv6Settings = six
        return made
    }
    private static func mask(_ bits:Int) -> String { let n = bits <= 0 ? UInt32(0) : UInt32.max << UInt32(32 - min(32,bits)); return NetHost(NetPacket.four(n))!.description }
}
private extension Optional { func asyncMap<T>(_ make:(Wrapped) async -> T) async -> T? { if let self { await make(self) } else { nil } } }
