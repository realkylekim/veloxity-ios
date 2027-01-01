import Foundation
#if canImport(IPtProxy)
import IPtProxy
#endif

/// Where the bridge transports listen on this device. iOS starts no other programs, so they run inside the app.
actor BridgeDoors {
    static let shared = BridgeDoors()
    private var running:Set<String> = []
    private var through = ""
    static var present:Bool {
        #if canImport(IPtProxy)
        true
        #else
        false
        #endif
    }
    #if canImport(IPtProxy)
    private let doors:IPtProxyController? = {
        let home = URL.applicationSupportDirectory.appending(path:"Tor/transports")
        try? FileManager.default.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication,.posixPermissions:0o700])
        return IPtProxyController(home.path,enableLogging:false,unsafeLogging:false,logLevel:"ERROR",transportEvents:nil)
    }()
    #endif

    /// Opens what these bridges need, and closes the rest. Plain bridges need nothing.
    func open(_ bridges:[TorSettings.Bridge],proxy:String) throws -> [String:String] {
        let wanted = Set(bridges.map(\.transport)).subtracting([""])
        // Snowflake cannot go through a proxy. It must not go around it either.
        guard proxy.isEmpty || !wanted.contains("snowflake") else { throw AgentProblem("Snowflake cannot use a proxy. The person can choose another bridge or turn the proxy off in Settings, Network.") }
        if proxy != through { close() }
        for name in running.subtracting(wanted) { stop(name) }
        guard !wanted.isEmpty else { return [:] }
        #if canImport(IPtProxy)
        guard let doors else { throw AgentProblem("The bridges could not start.") }
        var found:[String:String] = [:]
        for name in wanted {
            if !running.contains(name) { try doors.start(name,proxy:proxy); running.insert(name) }
            let place = doors.localAddress(name)
            if !place.isEmpty { found[name] = place }
        }
        through = proxy
        guard !found.isEmpty else { throw AgentProblem("The bridges could not start.") }
        return found
        #else
        throw AgentProblem("This copy of the app has no bridge transports. Use a plain bridge instead.")
        #endif
    }
    func close() { running.forEach(stop); through = "" }
    private func stop(_ name:String) {
        #if canImport(IPtProxy)
        doors?.stop(name)
        #endif
        running.remove(name)
    }
}
