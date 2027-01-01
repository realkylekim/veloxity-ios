import Foundation

/// The kernel says which programs wait for calls. Which computer they are on is known here.
extension LinuxLink {
    private static let known = Known()
    private final class Known:@unchecked Sendable {
        let line = NSLock(); var ids:[String:UUID] = [:], shared:Set<String> = [], heard = false
        subscript(name:String) -> UUID? { line.withLock { ids[name] } }
    }
    /// From now on the servers of this machine are heard of. Those that are there already are told at once.
    func listen(_ name:String,_ id:UUID) {
        Self.known.line.withLock { Self.known.ids[name] = id }
        guard Self.known.line.withLock({ defer { Self.known.heard = true }; return !Self.known.heard }) else { return }
        VXLinuxDoors({ _,name,pid,port,open,program in
            guard let name, let id = LinuxLink.known[String(cString:name)] else { return }
            let program = program.map { String(cString:$0) } ?? "", open = open != 0
            Task { @MainActor in LocalServers.shared.heard(computer:id,pid:Int(pid),port:Int(port),open:open,program:program) }
        },nil)
    }
    func deaf(_ name:String,_ id:UUID) { Self.known.line.withLock { Self.known.ids[name] = nil; Self.known.shared.remove(name) }; Task { @MainActor in PreviewDesk.shared.forget(id); LocalServers.shared.forget(computer:id) } }
    /// Whether servers may be reached by other devices. Nobody but the person turns this on, and it ends with the machine.
    var shares:Bool { Self.known.line.withLock { Self.known.shared.contains(machine) } }
    func share(_ on:Bool) { VXLinuxShare(machine,on ? 1 : 0); Self.known.line.withLock { if on { _ = Self.known.shared.insert(machine) } else { Self.known.shared.remove(machine) } } }
}
