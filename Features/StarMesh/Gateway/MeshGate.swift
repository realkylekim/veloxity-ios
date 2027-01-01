import Foundation
import NetworkExtension
import Observation

/// The switch in the app for the tunnel of the system. iOS asks the owner before the first connection, keeps the setting,
/// and shows the VPN sign for as long as it runs.
@MainActor @Observable final class MeshGate {
    enum State:Equatable { case off, asking, starting, searching, on, ending, failed(String) }
    private(set) var state = State.off
    private(set) var report = NetReport()
    /// A few last seconds of speed, for the line on screen.
    private(set) var trace:[(down:Double,up:Double)] = []
    @ObservationIgnored private var manager:NETunnelProviderManager?
    @ObservationIgnored private var asking:Task<Void,Never>?
    @ObservationIgnored private var seat:NSObjectProtocol?
    @ObservationIgnored var changed:()->Void = {}
    /// Bytes that really went through since the last look, and which way.
    @ObservationIgnored var moved:([MeshAddress],_ down:Int,_ up:Int)->Void = { _,_,_ in }
    static var bundle:String { (Bundle.main.bundleIdentifier ?? "") + ".Tunnel" }
    var active:Bool { switch state { case .off,.failed: false; default: true } }

    init() {
        seat = NotificationCenter.default.addObserver(forName:.NEVPNStatusDidChange,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
    }
    /// Finds a tunnel that is running already, also after the app was closed.
    func find() async { if manager == nil { manager = try? await NETunnelProviderManager.loadAllFromPreferences().first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.bundle } }; follow() }

    func connect(_ brief:NetBrief) async {
        state = .asking
        brief.write()
        do {
            let one = manager ?? NETunnelProviderManager()
            Self.fill(one,brief.wish)
            try await one.saveToPreferences(); try await one.loadFromPreferences()
            manager = one; state = .starting
            try one.connection.startVPNTunnel(); follow()
        } catch { state = .failed(Self.words(error)); changed() }
    }
    /// New wishes while it runs. What decides over the routes of the system needs a new start.
    func change(_ brief:NetBrief,_ old:NetWish) async {
        guard let manager else { return }
        brief.write()
        let again = brief.wish.reach != old.reach || brief.wish.strict != old.strict || brief.wish.demand != old.demand || (brief.wish.reach == .listed && brief.wish.rules != old.rules)
        if again { Self.fill(manager,brief.wish); try? await manager.saveToPreferences(); try? await manager.loadFromPreferences() }
        guard active else { return }
        if again { manager.connection.stopVPNTunnel(); try? await Task.sleep(for:.seconds(1)); try? manager.connection.startVPNTunnel() } else { _ = await ask(NetMessage.again) }
    }
    func disconnect() async {
        guard let manager else { state = .off; return }
        // It would come back by itself otherwise.
        if manager.isOnDemandEnabled { manager.isOnDemandEnabled = false; try? await manager.saveToPreferences() }
        manager.connection.stopVPNTunnel()
    }
    /// What went wrong, in words that say what to do about it.
    private nonisolated static func words(_ fault:any Error) -> String {
        #if targetEnvironment(simulator)
        return meshText("The simulator cannot run a VPN. On an iPhone or iPad it connects.")
        #else
        let one = fault as NSError
        guard one.domain == NEVPNErrorDomain else { return fault.localizedDescription }
        switch NEVPNError.Code(rawValue:one.code) {
        case .configurationReadWriteFailed: return meshText("iOS did not add the VPN. Connect again and choose Allow.")
        case .configurationDisabled: return meshText("Another VPN is switched on. Choose StarMesh in Settings, VPN.")
        default: return fault.localizedDescription
        }
        #endif
    }
    static func fill(_ one:NETunnelProviderManager,_ wish:NetWish) {
        let way = NETunnelProviderProtocol()
        way.providerBundleIdentifier = bundle; way.serverAddress = "StarMesh"
        let all = wish.reach == .all && wish.strict
        // iOS holds back everything while the tunnel has no way out. What it keeps outside anyway is chosen here by name.
        way.includeAllNetworks = all; way.enforceRoutes = !all && wish.reach == .all
        way.excludeLocalNetworks = true; way.excludeCellularServices = true; way.excludeAPNs = false; way.excludeDeviceCommunication = true
        way.disconnectOnSleep = false
        one.protocolConfiguration = way; one.localizedDescription = "StarMesh"; one.isEnabled = true
        let rule = NEOnDemandRuleConnect(); rule.interfaceTypeMatch = .any
        one.onDemandRules = [rule]; one.isOnDemandEnabled = wish.demand
    }
    private func follow() {
        guard let manager else { return }
        let old = state
        switch manager.connection.status {
        case .connected: state = report.exits.contains(where:\.main) ? .on : .searching
        case .reasserting: state = .searching
        case .connecting: state = .starting
        case .disconnecting: state = .ending
        case .disconnected,.invalid: if case .failed = state {} else if old != .asking { state = .off }
        @unknown default: break
        }
        if active { listen() } else { asking?.cancel(); asking = nil; report = .init(); trace = [] }
        if state == .off, old == .starting { manager.connection.fetchLastDisconnectError { [weak self] fault in if let fault { let text = Self.words(fault); Task { @MainActor in if self?.state == .off { self?.state = .failed(text) } } } } }
        if state != old { changed() }
    }
    private func ask(_ message:Data) async -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession else { return nil }
        return await withCheckedContinuation { next in do { try session.sendProviderMessage(message) { next.resume(returning:$0) } } catch { next.resume(returning:nil) } }
    }
    /// Asks the tunnel once in a second how it goes. It keeps no record.
    private func listen() {
        guard asking == nil else { return }
        asking = Task { [weak self] in
            while !Task.isCancelled {
                if let self, let data = await ask(NetMessage.report), let new = MeshCode.open(NetReport.self,data) {
                    if new.since == report.since, let path = new.exits.first(where:\.main)?.path { moved(path,Int(max(0,new.down - report.down)),Int(max(0,new.up - report.up))) }
                    report = new; trace = (trace + [(new.downRate,new.upRate)]).suffix(60)
                    let now:State = new.exits.contains(where:\.main) ? .on : .searching
                    if state != now, state == .on || state == .searching { state = now; changed() }
                }
                try? await Task.sleep(for:.seconds(1))
            }
        }
    }
}
