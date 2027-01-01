import Foundation
import Network

/// What the owner of an exit allows. Nothing is shared until they say so.
struct NetTerms:Codable,Equatable,Sendable {
    var on = false
    var wifi = true, mobile = false, other = false
    var people = MeshSettings.People.verified
    var most = 4
    /// Bytes for one day, and in a second. Zero is no limit.
    var quota:Int64 = 2_000_000_000, pace = 0
    var battery = 0.3
    /// Sharing ends by itself at this moment. Nil goes on until it is turned off.
    var until:Date?
}

/// Where the traffic of others leaves for the internet. It opens the connections they ask for and sees where they go, as any
/// network does. What is in them is closed by the apps themselves.
actor NetExit {
    typealias Send = @Sendable (Data,MeshAddress) async -> Void
    private let send:Send
    private(set) var terms = NetTerms()
    /// Devices in the home network of the owner are never reachable. Tests need the machine they run on.
    private let inner:Bool
    private struct Stream { let line:NWConnection; var send = NetSend(), take = NetTake(), waiting = 0, reading = false, open = false, shut = false, failed = false; var touched = ContinuousClock.now, began = ContinuousClock.now }
    private struct Guest { var streams:[UInt32:Stream] = [:], lines:[UInt32:(NWConnection,ContinuousClock.Instant)] = [:]; var out:[NetFrame] = [], flushing = false, seen = ContinuousClock.now, bytes:Int64 = 0 }
    private var guests:[MeshAddress:Guest] = [:]
    private let queue = DispatchQueue(label:"starmesh.exit")
    private var watch:NWPathMonitor?, path:NWPath?
    /// How long connections of others took to open here and the most that came in within a second. Zero until there were any.
    private var delay = 0.0, speed = 0.0, before:Int64 = 0
    private var pace = MeshPace(0), clock:Task<Void,Never>?
    private(set) var up:Int64 = 0, down:Int64 = 0
    /// Bytes of today, counted by whoever owns the exit and kept over a restart.
    var spend:(@Sendable (Int64)->Void)?
    init(inner:Bool = false,_ send:@escaping Send) { self.inner = inner; self.send = send }
    func set(_ new:NetTerms,spend:(@Sendable (Int64)->Void)? = nil) { look(new); if new.pace != terms.pace { pace = MeshPace(new.pace) }; terms = new; if let spend { self.spend = spend }; if !new.on { close() } else if clock == nil { clock = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for:.seconds(1)); await self?.tick() } } } }
    func close() { for who in guests.keys { leave(who) }; clock?.cancel(); clock = nil }
    private func look(_ new:NetTerms) {
        guard new.on, !inner else { watch?.cancel(); watch = nil; path = nil; return }
        guard watch == nil else { return }
        let made = NWPathMonitor(prohibitedInterfaceTypes:[.other,.loopback]); watch = made
        made.pathUpdateHandler = { [weak self] path in Task { await self?.found(path) } }
        made.start(queue:queue)
    }
    private func found(_ new:NWPath) { path = new; changed?() }
    /// Called when others should hear something new about this exit.
    private var changed:(@Sendable ()->Void)?
    func tell(_ changed:@escaping @Sendable ()->Void) { self.changed = changed }
    /// What to say about this exit. Nil while there is nothing to share.
    func sign(battery:Double,warm:Bool) -> MeshExitSign? {
        guard terms.on, terms.until.map({ $0 > Date() }) ?? true else { return nil }
        if inner { return MeshExitSign(way:.wifi,known:terms.people != .everyone,free:max(0,terms.most - guests.count),delay:0,speed:0,six:true,battery:Int((battery * 10).rounded()),warm:warm) }
        guard let path, path.status == .satisfied else { return nil }
        let way:MeshExitSign.Way = path.usesInterfaceType(.wifi) ? .wifi : path.usesInterfaceType(.wiredEthernet) ? .wired : path.usesInterfaceType(.cellular) ? .mobile : .other
        guard way == .mobile ? terms.mobile : way == .other ? terms.other : terms.wifi else { return nil }
        // Rounded, so that the network is not told of every small change.
        let round = speed > 0 ? Int(exp2((log2(speed / 128_000)).rounded())) : 0
        return MeshExitSign(way:way,known:terms.people != .everyone,free:max(0,terms.most - guests.count),delay:Int((delay / 50).rounded()) * 5,speed:round,six:path.supportsIPv6,battery:Int((battery * 10).rounded()),warm:warm)
    }
    private var scope:UInt32 { UInt32(path?.availableInterfaces.first { $0.type != .other && $0.type != .loopback }?.index ?? 0) }
    var count:Int { guests.count }
    var clients:[MeshAddress] { Array(guests.keys) }
    private var free:Bool { guests.count < terms.most }

    private func leave(_ who:MeshAddress) { guard let gone = guests.removeValue(forKey:who) else { return }; gone.streams.values.forEach { $0.line.cancel() }; gone.lines.values.forEach { $0.0.cancel() }; changed?() }
    func lost(_ there:(MeshAddress)->Bool) { for who in guests.keys where !there(who) { leave(who) } }

    /// Frames from someone. `why` is the reason of the owner for not serving them, if there is one.
    func take(_ frames:[NetFrame],from who:MeshAddress,why:NetFrame.Refusal?) async {
        if let why = terms.on ? why : .off { leave(who); await send(NetFrame.pack([.no(why)]),who); return }
        if guests[who] == nil {
            guard frames.contains(.ask) else { await send(NetFrame.pack([.no(.broken)]),who); return }
            guard free else { await send(NetFrame.pack([.no(.full)]),who); return }
            guests[who] = Guest(); changed?()
        }
        guests[who]!.seen = .now
        for frame in frames { take(frame,who) }
        flush(who)
    }
    private func reply(_ who:MeshAddress,_ frames:[NetFrame]) { guests[who]?.out += frames; flush(who) }
    private func flush(_ who:MeshAddress) {
        guard let guest = guests[who], !guest.out.isEmpty, !guest.flushing else { return }
        guests[who]!.flushing = true
        Task {
            while let all = guests[who]?.out, !all.isEmpty {
                var some:[NetFrame] = [], size = 0
                for one in all { let many = one.bytes.count; if !some.isEmpty, size + many > 32_000 { break }; some.append(one); size += many }
                guests[who]!.out.removeFirst(some.count)
                let wait = pace.take(size); if wait > .zero { try? await Task.sleep(for:wait) }
                await send(NetFrame.pack(some),who)
            }
            guests[who]?.flushing = false
        }
    }
    private func count(_ who:MeshAddress,up:Int = 0,down:Int = 0) { self.up += Int64(up); self.down += Int64(down); guests[who]?.bytes += Int64(up + down); spend?(Int64(up + down)) }
    private func way(_ made:NWParameters) -> NWParameters {
        var shut:[NWInterface.InterfaceType] = []
        if !terms.wifi { shut += [.wifi,.wiredEthernet] }; if !terms.mobile { shut.append(.cellular) }
        // A tunnel of this device counts as "other". Going out through it would lead back into the mesh.
        if !terms.other { shut.append(.other) }
        made.prohibitedInterfaceTypes = shut; if inner { made.prohibitedInterfaceTypes = [] }; made.includePeerToPeer = false
        return made
    }
    private func end(_ host:NetHost,_ port:Int) -> NWEndpoint? {
        guard inner || !host.inner, (1...65535).contains(port) else { return nil }
        let bytes = Data(host.bytes); guard let to:NWEndpoint.Host = host.six ? IPv6Address(bytes).map({ .ipv6($0) }) : IPv4Address(bytes).map({ .ipv4($0) }) else { return nil }
        return .hostPort(host:to,port:.init(integerLiteral:UInt16(port)))
    }
    private func take(_ frame:NetFrame,_ who:MeshAddress) {
        switch frame {
        case .ask: guests[who]!.out.append(.welcome)
        case .probe(let n): guests[who]!.out.append(.answer(n))
        case .open(let id,let host,let port):
            guard guests[who]!.streams[id] == nil else { return }
            // Mail to strangers is what makes people regret sharing.
            guard guests[who]!.streams.count < 400, port != 25, let to = end(host,port) else { guests[who]!.out.append(.closed(id)); return }
            let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.connectionTimeout = 20
            let line = NWConnection(to:to,using:way(NWParameters(tls:nil,tcp:tcp)))
            guests[who]!.streams[id] = Stream(line:line)
            line.stateUpdateHandler = { [weak self] state in switch state { case .ready: Task { await self?.ready(who,id) }; case .failed: Task { await self?.failed(who,id) }; case .cancelled: Task { await self?.broken(who,id) }; default: break } }
            line.start(queue:queue)
        case .data(let id,let at,let data):
            guard var one = guests[who]!.streams[id] else { guests[who]!.out.append(.closed(id)); return }
            one.touched = .now
            if one.waiting < 400_000, let new = one.take.take(at,data) {
                one.waiting += new.count; count(who,up:new.count)
                one.line.send(content:new,completion:.contentProcessed { [weak self] fault in Task { await self?.wrote(who,id,new.count,fault != nil) } })
            }
            guests[who]!.streams[id] = one; grant(who,id)
        case .end(let id,let at):
            guard var one = guests[who]!.streams[id] else { return }
            if !one.take.over, one.take.end(at) { one.line.send(content:nil,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { _ in }) }
            one.touched = .now; guests[who]!.streams[id] = one; grant(who,id)
        case .ack(let id,let at,let window):
            guard var one = guests[who]!.streams[id] else { return }
            one.send.ack(at,window); one.touched = .now; guests[who]!.out += one.send.take(id); guests[who]!.streams[id] = one; if one.failed, one.reading { broken(who,id) } else { read(who,id) }
        case .closed(let id): guests[who]!.streams.removeValue(forKey:id)?.line.cancel(); guests[who]!.lines.removeValue(forKey:id)?.0.cancel()
        case .datagram(let id,let host,let port,let data):
            count(who,up:data.count)
            if let (line,_) = guests[who]!.lines[id] { guests[who]!.lines[id]!.1 = .now; line.send(content:data,completion:.contentProcessed { _ in }); return }
            guard guests[who]!.lines.count < 800, let to = end(host,port) else { return }
            let line = NWConnection(to:to,using:way(.udp)); guests[who]!.lines[id] = (line,.now)
            line.start(queue:queue); line.send(content:data,completion:.contentProcessed { _ in }); hear(line,who,id,host,port)
        case .name(let id,let data):
            count(who,up:data.count)
            Task { if let answer = await NetName.ask(data,self.scope) { self.count(who,down:answer.count); self.reply(who,[.name(id,answer)]) } }
        case .ping(let id,let host,let data):
            guard inner || !host.inner, data.count <= 1500 else { return }
            Task { if let back = await NetPing.shared.ask(host,data) { self.reply(who,[.ping(id,host,back)]) } }
        default: break
        }
    }
    private func ready(_ who:MeshAddress,_ id:UInt32) { guard guests[who]?.streams[id]?.open == false else { return }; let took = (ContinuousClock.now - guests[who]!.streams[id]!.began) / .milliseconds(1); delay = delay == 0 ? took : delay * 0.8 + took * 0.2; guests[who]!.streams[id]!.open = true; guests[who]!.out.append(.opened(id)); grant(who,id); read(who,id); flush(who) }
    /// The connection is over. What had arrived before still belongs to the other side.
    private func failed(_ who:MeshAddress,_ id:UInt32) {
        guard let one = guests[who]?.streams[id] else { return }
        guard one.open else { broken(who,id); return }
        guests[who]!.streams[id]!.failed = true; read(who,id)
    }
    private func broken(_ who:MeshAddress,_ id:UInt32) {
        guard let one = guests[who]?.streams[id], !one.shut || one.send.done else { return }
        if one.failed, !one.send.held.isEmpty { return }
        guests[who]!.streams[id] = nil; one.line.cancel(); reply(who,[.closed(id)])
    }
    private func grant(_ who:MeshAddress,_ id:UInt32) { guard let one = guests[who]?.streams[id] else { return }; guests[who]!.out.append(.ack(id,one.take.at,UInt32(max(0,262_144 - one.waiting)))) }
    private func wrote(_ who:MeshAddress,_ id:UInt32,_ many:Int,_ fault:Bool) {
        guard guests[who]?.streams[id] != nil else { return }
        if fault { broken(who,id); return }
        guests[who]!.streams[id]!.waiting -= many; grant(who,id); flush(who)
    }
    /// Reads no more from the internet than the other side has room for.
    private func read(_ who:MeshAddress,_ id:UInt32) {
        guard let one = guests[who]?.streams[id], one.open, !one.reading, !one.shut, one.failed || one.send.held.count < 262_144 else { return }
        guests[who]!.streams[id]!.reading = true
        one.line.receive(minimumIncompleteLength:1,maximumLength:65_536) { [weak self] data,_,over,fault in Task { await self?.read(who,id,data,over,fault != nil) } }
    }
    private func read(_ who:MeshAddress,_ id:UInt32,_ data:Data?,_ over:Bool,_ fault:Bool) {
        guard var one = guests[who]?.streams[id] else { return }
        one.reading = false; one.touched = .now
        if let data, !data.isEmpty { one.send.push(data); count(who,down:data.count) }
        if over { one.shut = true; one.send.finish() }
        guests[who]!.out += one.send.take(id); guests[who]!.streams[id] = one
        if fault, !over { guests[who]!.streams[id]!.failed = true; guests[who]!.streams[id]!.reading = true; broken(who,id) } else { read(who,id) }
        flush(who)
    }
    private func hear(_ line:NWConnection,_ who:MeshAddress,_ id:UInt32,_ host:NetHost,_ port:Int) { line.receiveMessage { [weak self] data,_,_,fault in Task { await self?.heard(line,who,id,host,port,data,fault != nil) } } }
    private func heard(_ line:NWConnection,_ who:MeshAddress,_ id:UInt32,_ host:NetHost,_ port:Int,_ data:Data?,_ fault:Bool) {
        guard guests[who]?.lines[id]?.0 === line else { return }
        if let data { count(who,down:data.count); guests[who]!.lines[id]!.1 = .now; reply(who,[.datagram(id,host,port,data)]) }
        if fault { guests[who]!.lines[id] = nil; line.cancel() } else { hear(line,who,id,host,port) }
    }
    private func tick() {
        let now = ContinuousClock.now
        speed = max(speed * 0.998,Double(down - before)); before = down
        if let until = terms.until, until < Date() { close(); return }
        for who in guests.keys {
            if now - guests[who]!.seen > .seconds(90) { leave(who); continue }
            for id in guests[who]!.streams.keys { guests[who]!.streams[id]!.send.tick(); guests[who]!.out += guests[who]!.streams[id]!.send.take(id); if guests[who]!.streams[id]!.shut, guests[who]!.streams[id]!.send.done, guests[who]!.streams[id]!.take.over { guests[who]!.streams.removeValue(forKey:id)?.line.cancel() } else if now - guests[who]!.streams[id]!.touched > .seconds(1800) { broken(who,id) } }
            for (id,one) in guests[who]!.lines where now - one.1 > .seconds(120) { one.0.cancel(); guests[who]!.lines[id] = nil }
            flush(who)
        }
    }
}

/// Echo requests, sent through the sockets that iOS has for them.
actor NetPing {
    static let shared = NetPing()
    /// `rest` begins with the number of the app and the count; the number is the business of the system here.
    func ask(_ host:NetHost,_ rest:Data) async -> Data? {
        guard rest.count >= 4 else { return nil }
        let six = host.six, line = socket(six ? AF_INET6 : AF_INET,SOCK_DGRAM,six ? Int32(IPPROTO_ICMPV6) : Int32(IPPROTO_ICMP))
        guard line >= 0 else { return nil }
        _ = fcntl(line,F_SETFL,O_NONBLOCK)
        let count = [UInt8](rest)[2..<4]
        var body:[UInt8] = [six ? 128 : 8,0,0,0] + rest
        if !six { body.replaceSubrange(2..<4,with:NetPacket.two(Int(NetPacket.sum([body[...]])))) }
        let sent = if six { host.bytes.withUnsafeBytes { raw in var to = sockaddr_in6(); to.sin6_family = sa_family_t(AF_INET6); to.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); memcpy(&to.sin6_addr,raw.baseAddress!,16); return withUnsafePointer(to:&to) { $0.withMemoryRebound(to:sockaddr.self,capacity:1) { sendto(line,body,body.count,0,$0,socklen_t(MemoryLayout<sockaddr_in6>.size)) } } } }
        else { host.bytes.withUnsafeBytes { raw in var to = sockaddr_in(); to.sin_family = sa_family_t(AF_INET); to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); memcpy(&to.sin_addr,raw.baseAddress!,4); return withUnsafePointer(to:&to) { $0.withMemoryRebound(to:sockaddr.self,capacity:1) { sendto(line,body,body.count,0,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) } } } }
        guard sent == body.count else { Darwin.close(line); return nil }
        defer { Darwin.close(line) }
        var buffer = [UInt8](repeating:0,count:2048)
        for _ in 0..<400 {
            let got = recv(line,&buffer,buffer.count,0)
            if got > 0 {
                var reply = Array(buffer[..<got])
                // The older kind comes with its IP head.
                if !six, reply[0] >> 4 == 4 { reply = Array(reply.dropFirst(Int(reply[0] & 15) * 4)) }
                if reply.count >= 8, reply[0] == (six ? 129 : 0), reply[6..<8].elementsEqual(count) { return Data(rest.prefix(2)) + reply.dropFirst(6) }
            }
            try? await Task.sleep(for:.milliseconds(10))
        }
        return nil
    }
}
