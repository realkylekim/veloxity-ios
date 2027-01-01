import Foundation

/// How this device wants to use the internet of others.
struct NetWish:Codable,Equatable,Sendable {
    enum Reach:String,Codable,CaseIterable,Sendable { /** Everything the system lets a tunnel have. */ case all, /** Only what the rules name. */ listed }
    var reach = Reach.all
    /// Nothing leaves this device beside the tunnel, also while there is no exit.
    var strict = true
    /// Connects by itself as soon as an app wants the internet.
    var demand = false
    /// The person whose device is the exit. Empty lets StarMesh choose.
    var exit:MeshPersonID = ""
    var spread = true, steps = 4
    var people = MeshSettings.People.known
    var rules:[NetRule] = []
}
struct NetRule:Codable,Equatable,Identifiable,Sendable {
    enum Way:String,Codable,CaseIterable,Sendable { case mesh, direct, block }
    var id = UUID()
    /// A name with everything below it, or a range of addresses.
    var what:String, way:Way
    func fits(_ host:NetHost,_ name:String?) -> Bool {
        let parts = what.split(separator:"/")
        if let net = parts.first.flatMap({ NetHost(String($0)) }) { return host.inside(net,parts.count > 1 ? Int(parts[1]) ?? -1 : net.bytes.count * 8) }
        guard let name else { return false }
        let plain = what.lowercased().trimmingCharacters(in:.init(charactersIn:"*. "))
        return !plain.isEmpty && (name == plain || name.hasSuffix("." + plain))
    }
    static func way(_ rules:[NetRule],_ host:NetHost,_ name:String?,_ reach:NetWish.Reach) -> Way { rules.first { $0.fits(host,name) }?.way ?? (reach == .all ? .mesh : .direct) }
}

/// Finds the exit that serves best, from what it says and from what has been measured.
struct NetChooser:Sendable {
    struct Exit:Sendable,Identifiable,Equatable { let id:MeshAddress; var person:MeshPersonID?; var name = "", steps:Int, sign:MeshExitSign, verified = false; var delay:Double?, loss = 0.0, state = State.new }
    enum State:Sendable,Equatable { case new, asked, ready, refused(NetFrame.Refusal) }
    private(set) var exits:[MeshAddress:Exit] = [:]
    private var probes:[MeshAddress:[UInt64:ContinuousClock.Instant]] = [:], refusedAt:[MeshAddress:ContinuousClock.Instant] = [:]
    private(set) var main:MeshAddress?
    private var turn = 0

    /// Smaller is better. Roughly the milliseconds that a small page would take.
    static func cost(_ e:Exit) -> Double {
        var out = (e.delay ?? Double(e.sign.delay) * 10 + Double(e.steps) * 25) + 400_000 / (Double(e.sign.speed == 0 ? 8 : e.sign.speed) * 128)
        out *= 1 + e.loss * 6
        out += Double(e.steps - 1) * 15
        if e.sign.battery < 4 { out *= 1.6 }; if e.sign.warm { out *= 1.5 }; if e.sign.way == .mobile { out *= 1.15 }; if e.verified { out *= 0.85 }
        return out
    }
    mutating func see(_ all:[Exit]) {
        let there = Set(all.map(\.id)); exits = exits.filter { there.contains($0.key) }; probes = probes.filter { there.contains($0.key) }
        for one in all { var new = one; if let old = exits[one.id] { new.delay = old.delay; new.loss = old.loss; new.state = old.state }; exits[one.id] = new }
        choose()
    }
    /// The best one, unless the one in use is nearly as good. Changing costs open connections nothing, but every change is a risk.
    private mutating func choose() {
        let ready = exits.values.filter { $0.state == .ready && $0.loss < 0.7 }
        guard let best = ready.min(by:{ (Self.cost($0),$0.id) < (Self.cost($1),$1.id) }) else { main = nil; return }
        if let main, let now = ready.first(where:{ $0.id == main }), Self.cost(now) < Self.cost(best) * 1.3 + 10 { return }
        main = best.id
    }
    /// Several good exits share the connections, each by how good it is.
    mutating func pick(spread:Bool) -> MeshAddress? {
        guard let main, let first = exits[main] else { return nil }
        guard spread else { return main }
        let good = exits.values.filter { $0.state == .ready && Self.cost($0) < Self.cost(first) * 1.7 && $0.loss < 0.3 }.sorted { $0.id < $1.id }
        guard good.count > 1 else { return main }
        let parts = good.map { 1000 / Self.cost($0) }, all = parts.reduce(0,+); turn += 1
        var at = (Double(turn) * 0.618_033_988_7).truncatingRemainder(dividingBy:1) * all
        for (one,part) in zip(good,parts) { at -= part; if at <= 0 { return one.id } }
        return main
    }
    /// Whom to ask and to measure now.
    mutating func work() -> [(MeshAddress,NetFrame)] {
        let now = ContinuousClock.now; var out:[(MeshAddress,NetFrame)] = []
        for id in exits.keys {
            if case .refused = exits[id]!.state, now - (refusedAt[id] ?? now) > .seconds(30) { exits[id]!.state = .new }
            if exits[id]!.state == .new { exits[id]!.state = .asked; refusedAt[id] = now; out.append((id,.ask)) } else if exits[id]!.state == .asked, now - (refusedAt[id] ?? now) > .seconds(5) { exits[id]!.state = .new }
            guard exits[id]!.state == .ready else { continue }
            for (n,at) in probes[id] ?? [:] where now - at > .seconds(4) { probes[id]![n] = nil; exits[id]!.loss = exits[id]!.loss * 0.7 + 0.3 }
            let n = UInt64.random(in:0 ... .max); probes[id,default:[:]][n] = now; out.append((id,.probe(n)))
        }
        choose()
        return out
    }
    mutating func take(_ frame:NetFrame,from id:MeshAddress) {
        guard exits[id] != nil else { return }
        switch frame {
        case .welcome: exits[id]!.state = .ready
        case .no(let why): exits[id]!.state = .refused(why); refusedAt[id] = .now
        case .answer(let n): if let at = probes[id]?.removeValue(forKey:n) { let took = (ContinuousClock.now - at) / .milliseconds(1); exits[id]!.delay = exits[id]!.delay.map { $0 * 0.7 + took * 0.3 } ?? took; exits[id]!.loss *= 0.7 }
        default: return
        }
        choose()
    }
}
