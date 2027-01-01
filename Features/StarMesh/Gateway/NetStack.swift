import Foundation

/// The side of the tunnel that faces the apps of this device. It answers their TCP itself, so that a lost packet on the way
/// through the mesh never slows them down twice, and hands streams, datagrams, names and pings on to an exit.
struct NetStack {
    static let mtu = 1400, server = NetHost("198.18.0.1")!, server6 = NetHost("fd53:7461:724d::1")!, me = NetHost("198.18.0.2")!, me6 = NetHost("fd53:7461:724d::2")!
    /// What goes back to the apps, and what goes to which exit.
    var toApps:[Data] = [], toExits:[MeshAddress:[NetFrame]] = [:]
    /// Which exit a new connection takes. Nil while there is none; then nothing goes out at all.
    var choose:(NetHost?,Int) -> MeshAddress? = { _,_ in nil }
    private(set) var up:Int64 = 0, down:Int64 = 0
    /// Home networks are not reachable through the mesh. Tests need the machine they run on.
    var home = false
    struct Key:Hashable { let from:NetHost, port:Int, to:NetHost, far:Int }
    private enum Phase { case opening, open }
    private struct Tcp {
        let key:Key, exit:MeshAddress, first:UInt32
        var phase = Phase.opening, una:UInt32, nxt:UInt32, got:UInt32
        var window:Int, shift:UInt8?, most:Int
        var out = Data(), send = NetSend(), take = NetTake()
        var closing = false, finSent = false, finSeen = false, told = 0, same = 0
        var touched = ContinuousClock.now, moved = ContinuousClock.now
    }
    private struct Udp { let key:Key, exit:MeshAddress; var touched = ContinuousClock.now }
    private var tcp:[UInt32:Tcp] = [:], tcpAt:[Key:UInt32] = [:], udp:[UInt32:Udp] = [:], udpAt:[Key:UInt32] = [:]
    private var last:UInt32 = .random(in:1...1_000_000)
    /// Everything has to fit into the little memory that iOS gives a tunnel.
    private var room:Int { tcp.count > 128 ? 32_768 : tcp.count > 32 ? 98_304 : 262_144 }
    static let many = 600
    var streams:Int { tcp.count }
    /// Names that were asked for lately, so that rules can speak of names and not only of numbers.
    private(set) var names:[NetHost:String] = [:]

    private mutating func flow() -> UInt32 { last &+= 1; return last }
    private mutating func tell(_ exit:MeshAddress,_ frames:[NetFrame]) { if !frames.isEmpty { toExits[exit,default:[]] += frames } }

    // MARK: From the apps

    mutating func take(_ data:Data) {
        guard let packet = NetPacket(data), packet.sound else { return }
        switch packet.kind {
        case NetPacket.Kind.tcp: segment(packet)
        case NetPacket.Kind.udp: datagram(packet)
        case NetPacket.Kind.icmp,NetPacket.Kind.icmp6: ping(packet)
        default: break
        }
    }
    private mutating func datagram(_ packet:NetPacket) {
        guard let ports = packet.ports else { return }
        let data = Data(packet.body.dropFirst(8)), key = Key(from:packet.from,port:ports.from,to:packet.to,far:ports.to), name = packet.to == Self.server || packet.to == Self.server6
        guard !name || ports.to == 53 else { return }
        if udpAt[key].flatMap({ udp[$0] }) == nil {
            // Names go to the exit too, so that nobody on the way or beside it learns them.
            guard home || !packet.to.inner || name, udp.count < 1200, let exit = choose(name ? nil : packet.to,ports.to) else { return }
            let id = flow(); udp[id] = Udp(key:key,exit:exit); udpAt[key] = id
        }
        let id = udpAt[key]!; udp[id]!.touched = .now; up += Int64(data.count)
        tell(udp[id]!.exit,[name ? .name(id,data) : .datagram(id,packet.to,ports.to,data)])
    }
    private mutating func ping(_ packet:NetPacket) {
        let type:UInt8 = packet.from.six ? 128 : 8
        guard packet.body.count >= 8, packet.body[0] == type, home || !packet.to.inner, let exit = choose(packet.to,0) else { return }
        let key = Key(from:packet.from,port:Int(packet.body[4]) << 8 | Int(packet.body[5]),to:packet.to,far:-1), id = udpAt[key] ?? flow()
        udp[id] = Udp(key:key,exit:exit); udpAt[key] = id
        tell(exit,[.ping(id,packet.to,Data(packet.body.dropFirst(4)))])
    }
    private mutating func segment(_ packet:NetPacket) {
        guard let s = packet.segment, let ports = packet.ports else { return }
        let key = Key(from:packet.from,port:ports.from,to:packet.to,far:ports.to)
        guard let id = tcpAt[key], var one = tcp[id] else {
            if s.flags & NetPacket.Flag.rst != 0 { return }
            guard s.flags & (NetPacket.Flag.syn | NetPacket.Flag.ack) == NetPacket.Flag.syn, home || !packet.to.inner, tcp.count < Self.many else { refuse(packet,s,ports); return }
            // With no exit there is no answer. The app asks again by itself, and by then there may be one.
            guard let exit = choose(packet.to,ports.to) else { return }
            var most = packet.from.six ? 1220 : 536, shift:UInt8?, at = s.options.startIndex
            while at < s.options.endIndex, s.options[at] != 0 {
                if s.options[at] == 1 { at += 1; continue }
                guard at + 1 < s.options.endIndex, s.options[at + 1] >= 2, at + Int(s.options[at + 1]) <= s.options.endIndex else { break }
                if s.options[at] == 2, s.options[at + 1] == 4 { most = Int(s.options[at + 2]) << 8 | Int(s.options[at + 3]) }; if s.options[at] == 3, s.options[at + 1] == 3 { shift = min(14,s.options[at + 2]) }
                at += Int(s.options[at + 1])
            }
            let id = flow(), first = UInt32.random(in:0 ... .max)
            tcp[id] = Tcp(key:key,exit:exit,first:first,una:first,nxt:first &+ 1,got:s.seq &+ 1,window:s.window,shift:shift,most:max(200,min(most,Self.mtu - (packet.from.six ? 60 : 40)))); tcpAt[key] = id
            tell(exit,[.open(id,packet.to,ports.to)]); return
        }
        one.touched = .now
        if s.flags & NetPacket.Flag.rst != 0 { if s.seq &- one.got < 65_536 { tell(one.exit,[.closed(id)]); drop(id) }; return }
        if s.flags & NetPacket.Flag.syn != 0 { tcp[id] = one; if one.phase == .open { greet(id) }; return }
        guard one.phase == .open, s.flags & NetPacket.Flag.ack != 0 else { return }
        // What the app has taken.
        let ahead = s.ack &- one.una
        if ahead > 0, ahead <= one.nxt &- one.una {
            var bytes = Int(ahead)
            if one.una == one.first { bytes -= 1 }
            if one.finSent, s.ack == one.nxt { bytes -= 1; one.finSeen = true }
            one.out = Data(one.out.dropFirst(max(0,bytes))); one.una = s.ack; one.moved = .now; one.same = 0
        } else if ahead == 0, one.nxt != one.una, s.data.isEmpty, one.una != one.first {
            // The same answer three times: something got lost on the last few centimetres.
            one.same += 1; if one.same == 3 { one.nxt = one.una; one.finSent = false; one.moved = .now }
        }
        one.window = s.window << Int(one.shift ?? 0)
        // What the app says. The room behind it was promised, so what is beyond it is said again.
        var data = Data(s.data), skip = one.got &- s.seq
        if skip > 0, skip < 1 << 31 { let many = min(Int(skip),data.count); data = Data(data.dropFirst(many)); skip = 0 } else if skip != 0 { data = Data(); skip = 1 }
        let free = max(0,room - one.send.held.count)
        if !data.isEmpty || s.flags & NetPacket.Flag.fin != 0 {
            let part = data.prefix(free)
            if !part.isEmpty, !one.closing { one.send.push(Data(part)); one.got &+= UInt32(part.count); up += Int64(part.count) }
            if s.flags & NetPacket.Flag.fin != 0, skip == 0, part.count == data.count, !one.closing, s.seq &+ UInt32(s.data.count) == one.got { one.got &+= 1; one.closing = true; one.send.finish() }
            tcp[id] = one; acknowledge(id); one = tcp[id]!
        }
        tell(one.exit,one.send.take(id)); tcp[id] = one
        push(id); credit(id); finish(id)
    }
    private mutating func refuse(_ packet:NetPacket,_ s:NetPacket.Segment,_ ports:(from:Int,to:Int)) {
        let size = UInt32(s.data.count) &+ (s.flags & NetPacket.Flag.syn != 0 ? 1 : 0) &+ (s.flags & NetPacket.Flag.fin != 0 ? 1 : 0), answer = s.flags & NetPacket.Flag.ack != 0
        toApps.append(NetPacket.tcp(packet.to,ports.to,packet.from,ports.from,seq:answer ? s.ack : 0,ack:answer ? 0 : s.seq &+ size,flags:NetPacket.Flag.rst | (answer ? 0 : NetPacket.Flag.ack),window:0))
    }

    // MARK: To the apps

    private func window(_ one:Tcp) -> Int { let free = max(0,room - one.send.held.count); return one.shift == nil ? min(65535,free) : min(65535,free >> 7) }
    private mutating func out(_ one:Tcp,_ seq:UInt32,_ flags:UInt8,options:[UInt8] = [],_ data:Data = Data()) { toApps.append(NetPacket.tcp(one.key.to,one.key.far,one.key.from,one.key.port,seq:seq,ack:one.got,flags:flags,window:flags & NetPacket.Flag.syn != 0 ? min(65535,room) : window(one),options:options,data:data)) }
    private mutating func greet(_ id:UInt32) { guard let one = tcp[id] else { return }; out(one,one.first,NetPacket.Flag.syn | NetPacket.Flag.ack,options:[2,4] + NetPacket.two(Self.mtu - (one.key.from.six ? 60 : 40)) + (one.shift == nil ? [] : [1,3,3,7])) }
    private mutating func acknowledge(_ id:UInt32) { if let one = tcp[id] { out(one,one.nxt,NetPacket.Flag.ack) } }
    /// As much as the app has room for.
    private mutating func push(_ id:UInt32) {
        guard var one = tcp[id], one.phase == .open, one.una != one.first else { return }
        while true {
            let flying = Int(one.nxt &- one.una) - (one.finSent ? 1 : 0), left = one.out.count - flying, free = one.window - flying, many = min(one.most,left,free)
            guard many > 0, !one.finSent else { break }
            let from = one.out.startIndex + flying; out(one,one.nxt,NetPacket.Flag.ack | (many == left ? NetPacket.Flag.push : 0),Data(one.out[from..<from + many])); one.nxt &+= UInt32(many); down += Int64(many)
        }
        if one.take.over, !one.finSent, Int(one.nxt &- one.una) == one.out.count { out(one,one.nxt,NetPacket.Flag.ack | NetPacket.Flag.fin); one.nxt &+= 1; one.finSent = true }
        tcp[id] = one
    }
    /// Tells the exit how much more may come.
    private mutating func credit(_ id:UInt32,force:Bool = false) {
        guard var one = tcp[id], one.phase == .open else { return }
        let free = max(0,room - one.out.count), now = Int(one.take.at) + free
        guard force || now - one.told >= room / 4 else { return }
        one.told = now; tcp[id] = one
        tell(one.exit,[.ack(id,one.take.at,UInt32(free))])
    }
    private mutating func finish(_ id:UInt32) { if let one = tcp[id], one.finSeen, one.closing, one.send.done { tell(one.exit,[.closed(id)]); drop(id) } }
    private mutating func drop(_ id:UInt32) { if let gone = tcp.removeValue(forKey:id) { tcpAt[gone.key] = nil } }
    private mutating func reset(_ id:UInt32) { if let one = tcp[id] { out(one,one.nxt,NetPacket.Flag.rst | NetPacket.Flag.ack); drop(id) } }

    // MARK: From an exit

    mutating func take(_ frame:NetFrame,from exit:MeshAddress) {
        switch frame {
        case .opened(let id): guard tcp[id]?.exit == exit, tcp[id]?.phase == .opening else { return }; tcp[id]!.phase = .open; greet(id); credit(id,force:true); tcp[id]!.touched = .now
        case .closed(let id): if tcp[id]?.exit == exit { reset(id) } else if let one = udp[id], one.exit == exit { udp[id] = nil; udpAt[one.key] = nil }
        case .data(let id,let at,let data):
            guard var one = tcp[id], one.exit == exit, one.phase == .open else { return }
            one.touched = .now
            guard one.out.count + data.count <= room + NetSend.piece, let new = one.take.take(at,data) else { tcp[id] = one; credit(id,force:true); return }
            one.out.append(new); tcp[id] = one; push(id); credit(id,force:tcp[id].map { Int($0.take.at) + room / 2 > $0.told } ?? false)
        case .end(let id,let at): guard tcp[id]?.exit == exit else { return }; if tcp[id]!.take.end(at) { credit(id,force:true); push(id); finish(id) } else { credit(id,force:true) }
        case .ack(let id,let at,let window):
            guard var one = tcp[id], one.exit == exit else { return }
            let full = room - one.send.held.count < 4096
            one.send.ack(at,window); one.touched = .now; tell(exit,one.send.take(id)); tcp[id] = one
            // The app was waiting for room.
            if full, one.phase == .open, room - one.send.held.count >= 4096 { acknowledge(id) }
            finish(id)
        case .datagram(let id,let from,let port,let data):
            guard let one = udp[id], one.exit == exit, one.key.to == from, one.key.far == port, data.count <= 65_000 else { return }
            udp[id]!.touched = .now; down += Int64(data.count); toApps.append(NetPacket.udp(from,port,one.key.from,one.key.port,data))
        case .name(let id,let data):
            guard let one = udp[id], one.exit == exit else { return }
            for (host,name) in NetName.read(data) { if names.count > 4000 { names = [:] }; names[host] = name }
            toApps.append(NetPacket.udp(one.key.to,53,one.key.from,one.key.port,data)); udp[id] = nil; udpAt[one.key] = nil
        case .ping(let id,let from,let rest):
            guard let one = udp[id], one.exit == exit, one.key.to == from, rest.count >= 4 else { return }
            let six = from.six; toApps.append(NetPacket(from:from,to:one.key.from,kind:six ? NetPacket.Kind.icmp6 : NetPacket.Kind.icmp,body:[six ? 129 : 0,0,0,0] + NetPacket.two(one.key.port) + rest.dropFirst(2)).bytes)
        default: break
        }
    }
    /// An exit has gone. What ran over it cannot be moved, so the apps are told at once and begin again elsewhere.
    mutating func lost(_ exit:MeshAddress) { for (id,one) in tcp where one.exit == exit { reset(id) }; for (id,one) in udp where one.exit == exit { udp[id] = nil; udpAt[one.key] = nil } }
    mutating func tick() {
        let now = ContinuousClock.now
        for id in Array(tcp.keys) {
            guard var one = tcp[id] else { continue }
            if now - one.touched > (one.phase == .opening ? .seconds(40) : one.closing || one.finSent ? .seconds(90) : .seconds(1800)) { tell(one.exit,[.closed(id)]); reset(id); continue }
            one.send.tick(); tell(one.exit,one.send.take(id))
            // The system may drop what it cannot take. Then it is sent again from where the app is.
            if one.nxt != one.una, now - one.moved > .seconds(1) { one.moved = now; if one.una == one.first { if one.phase == .open { tcp[id] = one; greet(id) } } else { one.nxt = one.una; one.finSent = false } }
            tcp[id] = one; push(id)
        }
        for (id,one) in udp where now - one.touched > (one.key.far == 53 || one.key.far == -1 ? .seconds(15) : .seconds(120)) { udp[id] = nil; udpAt[one.key] = nil; if one.key.to != Self.server, one.key.to != Self.server6 { tell(one.exit,[.closed(id)]) } }
    }
}
