import CryptoKit
import Foundation

/// Any way to hand bytes to one Bitchat device.
protocol BitLink:AnyObject,Sendable { var id:UUID { get }; var limit:Int { get }; func send(_ data:Data) }

struct BitPeer:Identifiable,Equatable,Sendable {
    let id:String
    var name:String, noise:Data, sign:Data
    var seen:Date, direct = false, near:[String] = []
    /// Both sides have proven their keys, and what is said between the two is closed.
    var closed = false
    var tag:String { String(id.prefix(4)) }
}
struct BitLine:Identifiable,Equatable,Sendable {
    enum Fate:Int,Sendable { case waiting, sent, delivered, read }
    let id:String
    /// Nil when it was written here.
    var from:String?
    let name:String, text:String, at:Date
    var fate = Fate.sent
}
/// What this device is called there. Made for Bitchat alone, and tied to nothing else.
struct BitSelf:Sendable {
    let noise:Curve25519.KeyAgreement.PrivateKey, sign:Curve25519.Signing.PrivateKey
    init(_ vault:any MeshVault) {
        if let a = vault.read("bitchat noise").flatMap({ try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation:$0) }), let b = vault.read("bitchat sign").flatMap({ try? Curve25519.Signing.PrivateKey(rawRepresentation:$0) }) { noise = a; sign = b }
        else { noise = .init(); sign = .init(); vault.write("bitchat noise",noise.rawRepresentation); vault.write("bitchat sign",sign.rawRepresentation) }
    }
    static func forget(_ vault:any MeshVault) { vault.write("bitchat noise",nil); vault.write("bitchat sign",nil) }
    var id:Data { BitCard.id(noise.publicKey.rawRepresentation) }
}

/// One Bitchat node. It takes part in the public chat, passes the packets of others on, and closes private messages.
actor BitMesh {
    enum Event:Sendable { case peers([BitPeer]), said(BitLine), whispered(String,BitLine), fate(String,BitLine.Fate) }
    nonisolated let events:AsyncStream<Event>
    private let tell:AsyncStream<Event>.Continuation
    private let me:BitSelf, id:Data
    private(set) var name:String, relay:Bool
    private var links:[UUID:any BitLink] = [:], owners:[UUID:Data] = [:], rest:[UUID:Data] = [:]
    private var peers:[Data:BitPeer] = [:]
    private var seen:[String:Date] = [:], waiting:[String:(from:UUID,job:Task<Void,Never>)] = [:]
    private var puzzle = BitPuzzle()
    private struct Talk { var asked:BitNoise?, answered:BitNoise?, sessions:[BitSession] = [], queue:[(String,Data)] = [], early:[Data] = [], began = Date.distantPast, tries:[Date] = [] }
    private var talks:[Data:Talk] = [:]
    private var clock:Task<Void,Never>?, told = Date.distantPast
    /// Public words of the last hours, for whoever comes later. In memory only.
    private var kept:[BitPacket] = [], asks:[Data:[Date]] = [:], asked = Date.distantPast

    init(_ me:BitSelf,name:String,relay:Bool) { self.me = me; id = me.id; self.name = name; self.relay = relay; (events,tell) = AsyncStream.makeStream(bufferingPolicy:.bufferingNewest(2000)) }
    func start() { clock?.cancel(); clock = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for:.seconds(2)); await self?.tick() } } }
    func stop() {
        guard clock != nil else { return }
        clock?.cancel(); clock = nil
        var bye = BitPacket(type:BitPacket.Kind.leave,sender:id,payload:Data()); bye.sign(me.sign); out(bye)
        waiting.values.forEach { $0.job.cancel() }; waiting = [:]; links = [:]; owners = [:]; rest = [:]; peers = [:]; talks = [:]; kept = []; show()
    }
    func set(name:String,relay:Bool) { let new = name != self.name; self.name = name; self.relay = relay; if new { announce() } }

    // MARK: Lines

    func attach(_ link:any BitLink) { links[link.id] = link; Task { try? await Task.sleep(for:.milliseconds(60)); announce() } }
    func detach(_ link:UUID) {
        links[link] = nil; rest[link] = nil
        if let who = owners.removeValue(forKey:link), !owners.values.contains(who) { peers[who]?.direct = false; show() }
    }
    /// Bytes as they come. A packet may be spread over several of them, or be filled up behind its end.
    func take(_ data:Data,from link:UUID,whole:Bool) async {
        if whole { if let one = BitPacket(data) { await take(one,link) }; return }
        var held = (rest[link] ?? Data()) + data
        while let size = BitPacket.length(held) {
            guard size > 0 else { held = Data(); break }
            guard held.count >= size else { break }
            if let one = BitPacket(Data(held.prefix(size))) { await take(one,link) }
            held = Data(held.dropFirst(size))
            // Only closed packets are filled up, each byte with how many there are.
            if let pad = held.first, pad != 1, pad != 2, held.count >= Int(pad), held.prefix(Int(pad)).allSatisfy({ $0 == pad }) { held = Data(held.dropFirst(Int(pad))) }
        }
        rest[link] = held.isEmpty || held.count > 1_100_000 ? nil : held
    }

    // MARK: Out

    private func out(_ packet:BitPacket,except:UUID? = nil,only:UUID? = nil) {
        let to = links.values.filter { $0.id != except && (only == nil || $0.id == only) }
        for link in to {
            let whole = packet.wire
            if whole.count <= link.limit { link.send(whole); continue }
            guard packet.type != BitPacket.Kind.fragment else { continue }
            let slices = packet.slices(link.limit)
            Task { for one in slices { link.send(one.wire); try? await Task.sleep(for:.milliseconds(30)) } }
        }
    }
    private func announce() {
        guard clock != nil else { return }
        told = Date()
        let card = BitCard(name:name,noise:me.noise.publicKey.rawRepresentation,sign:me.sign.publicKey.rawRepresentation,near:Array(Set(owners.values)))
        var packet = BitPacket(type:BitPacket.Kind.announce,sender:id,payload:card.bytes); packet.sign(me.sign); out(packet)
    }
    private func tick() {
        let now = Date()
        if now.timeIntervalSince(told) > (peers.isEmpty ? 4 : .random(in:13...19)) { announce() }
        seen = seen.filter { now.timeIntervalSince($0.value) < 300 }
        kept.removeAll { now.timeIntervalSince1970 - Double($0.time) / 1000 > 21_000 }
        if now.timeIntervalSince(asked) > 30, !owners.isEmpty { ask() }
        let gone = peers.filter { now.timeIntervalSince($0.value.seen) > ($0.value.direct ? 90 : 150) }.keys
        if !gone.isEmpty { gone.forEach { peers[$0] = nil }; show() }
        for (who,talk) in talks where !talk.queue.isEmpty && talk.sessions.isEmpty && now.timeIntervalSince(talk.began) > 12 && peers[who] != nil { greet(who) }
    }
    /// Asks the neighbours for what was said before this device came.
    private func ask() {
        asked = Date()
        let mine = BitFilter(kept)
        for (link,who) in owners { var packet = BitPacket(type:BitPacket.Kind.sync,sender:id,to:who,payload:mine.bytes); packet.ttl = 0; packet.sign(me.sign); out(packet,only:link) }
    }
    private func serve(_ packet:BitPacket,_ link:UUID) {
        guard packet.ttl == 0, owners[link] == packet.sender, packet.to == nil || packet.to == id, let peer = peers[packet.sender], packet.genuine(peer.sign), let filter = BitFilter(packet.payload) else { return }
        let now = Date(); asks[packet.sender] = (asks[packet.sender] ?? []).filter { now.timeIntervalSince($0) < 30 } + [now]
        guard asks[packet.sender]!.count <= 8 else { return }
        for one in kept where one.sender != packet.sender && !filter.has(one) { var copy = one; copy.ttl = 0; copy.answer = true; out(copy,only:link) }
    }
    private func keep(_ packet:BitPacket) { guard packet.payload.count < 4000 else { return }; kept.append(packet); if kept.count > 200 { kept.removeFirst() } }
    private func show() { tell.yield(.peers(peers.values.sorted { ($0.direct ? 0 : 1,$0.name,$0.id) < ($1.direct ? 0 : 1,$1.name,$1.id) })) }

    /// To everyone. The whole mesh can read it, and so can anyone who listens nearby.
    func say(_ text:String) {
        let packet = { var p = BitPacket(type:BitPacket.Kind.message,sender:id,payload:Data(text.utf8)); p.sign(me.sign); return p }()
        guard packet.payload.count <= 60_000 else { return }
        seen[packet.key] = Date(); keep(packet); out(packet)
        tell.yield(.said(BitLine(id:packet.key,name:name,text:text,at:Date(),fate:links.isEmpty ? .waiting : .sent)))
    }
    /// To one person. Bitchat has room for 255 bytes in a private message, so a longer one becomes several.
    func whisper(_ text:String,to peer:String) {
        guard let who = Data(hex:peer), peers[who] != nil else { return }
        for part in Self.parts(text) {
            let mark = UUID().uuidString, words = Data(part.utf8), title = Data(mark.utf8)
            tell.yield(.whispered(peer,BitLine(id:mark,name:name,text:part,at:Date(),fate:.waiting)))
            talks[who,default:Talk()].queue.append((mark,Data([1,0,UInt8(title.count)]) + title + [1,UInt8(words.count)] + words))
        }
        flush(who)
    }
    static func parts(_ text:String) -> [String] {
        var out:[String] = [], now = ""
        for one in text { if now.utf8.count + one.utf8.count > 255 { if !now.isEmpty { out.append(now) }; now = "" }; if one.utf8.count <= 255 { now.append(one) } }
        return now.isEmpty ? out : out + [now]
    }
    func read(_ marks:[String],by peer:String) { guard let who = Data(hex:peer) else { return }; for mark in marks { close(Data([2]) + Data(mark.utf8),who) } }
    private func flush(_ who:Data) {
        guard var talk = talks[who], !talk.queue.isEmpty else { return }
        guard let session = talk.sessions.last, !session.old else { if Date().timeIntervalSince(talk.began) > 10 { greet(who) }; return }
        let queue = talk.queue; talk.queue = []; talks[who] = talk
        // Nodes on the way wait a moment before they pass something on, each a different one. A little room keeps the order.
        Task { for (mark,body) in queue { self.close(body,who); self.tell.yield(.fate(mark,.sent)); try? await Task.sleep(for:.milliseconds(70)) } }
    }
    private func close(_ body:Data,_ who:Data) {
        guard var talk = talks[who], !talk.sessions.isEmpty, let closed = try? talk.sessions[talk.sessions.count - 1].close(body) else { return }
        talks[who] = talk; out(BitPacket(type:BitPacket.Kind.closed,sender:id,to:who,payload:closed))
    }
    private func greet(_ who:Data) {
        var talk = talks[who] ?? Talk(), noise = BitNoise(first:true,me:me.noise)
        guard let hello = try? noise.write() else { return }
        talk.asked = noise; talk.began = Date(); talks[who] = talk
        out(BitPacket(type:BitPacket.Kind.handshake,sender:id,to:who,payload:hello))
    }

    // MARK: In

    private func take(_ packet:BitPacket,_ link:UUID?) async {
        guard packet.sender != id else { return }
        let age = Date().timeIntervalSince1970 - Double(packet.time) / 1000
        guard age > -120, age < (packet.type == BitPacket.Kind.message ? 21_600 : packet.type == BitPacket.Kind.announce ? 900 : 120) else { return }
        if packet.type != BitPacket.Kind.fragment {
            guard seen.updateValue(Date(),forKey:packet.key) == nil else {
                // Someone else has passed it on already, so there is no need to do it again.
                if peers.count > 2, let mine = waiting[packet.key], mine.from != link { mine.job.cancel(); waiting[packet.key] = nil }
                return
            }
        }
        var keep = true
        switch packet.type {
        case BitPacket.Kind.announce: keep = hear(packet,link)
        case BitPacket.Kind.message:
            guard packet.broadcast, let peer = peers[packet.sender], packet.genuine(peer.sign), let text = String(data:packet.payload,encoding:.utf8), !text.isEmpty else { return }
            peers[packet.sender]!.seen = Date(); self.keep(packet)
            tell.yield(.said(BitLine(id:packet.key,from:peer.id,name:peer.name,text:text,at:Date(timeIntervalSince1970:Double(packet.time) / 1000))))
        case BitPacket.Kind.leave:
            guard let peer = peers[packet.sender], packet.genuine(peer.sign) else { return }
            peers[packet.sender] = nil; talks[packet.sender] = nil; show()
        case BitPacket.Kind.fragment:
            if packet.broadcast || packet.to == id, let whole = puzzle.take(packet) { await take(whole,nil) }
        case BitPacket.Kind.handshake: if packet.to == id { shake(packet) }
        case BitPacket.Kind.closed: if packet.to == id { open(packet.payload,packet.sender) }
        case BitPacket.Kind.sync: if let link { serve(packet,link) }; return
        // Kinds that are not spoken here are still carried for others, except those meant for one line only.
        default: break
        }
        if keep, packet.to != id { pass(packet,link) }
    }
    private func hear(_ packet:BitPacket,_ link:UUID?) -> Bool {
        guard let card = BitCard(packet.payload), card.id == packet.sender, packet.genuine(card.sign), peers[packet.sender].map({ $0.sign == card.sign }) ?? (peers.count < 300) else { return false }
        let new = peers[packet.sender] == nil
        var peer = peers[packet.sender] ?? BitPeer(id:card.id.hex,name:card.name,noise:card.noise,sign:card.sign,seen:Date())
        peer.name = card.name; peer.seen = Date(); peer.near = card.near.map(\.hex)
        // Only who has just sent it can still have all seven steps left.
        if packet.ttl == 7, let link { owners[link] = packet.sender; peer.direct = true }
        peers[packet.sender] = peer; show()
        if new { announce(); flush(packet.sender); if peer.direct { Task { try? await Task.sleep(for:.seconds(1)); if Date().timeIntervalSince(self.asked) > 5 { self.ask() } } } }
        return true
    }
    private func pass(_ packet:BitPacket,_ from:UUID?) {
        guard relay, let from, packet.ttl > 1, links.count > 1 else { return }
        let many = links.count, aimed = !packet.broadcast
        var on = packet
        on.ttl = (aimed ? packet.ttl : min(packet.ttl,many >= 6 ? 5 : many > 2 && packet.type != BitPacket.Kind.announce ? 6 : 7)) - 1
        let wait = aimed ? Int.random(in:10...50) : packet.type == BitPacket.Kind.fragment ? .random(in:8...25) : many > 5 ? .random(in:80...180) : many > 2 ? .random(in:60...150) : .random(in:10...40), key = packet.key
        let job = Task { try? await Task.sleep(for:.milliseconds(wait)); guard !Task.isCancelled else { return }; self.waiting[key] = nil; self.out(on,except:from) }
        if packet.type != BitPacket.Kind.fragment { waiting[key] = (from,job) }
    }

    // MARK: Between two

    private func shake(_ packet:BitPacket) {
        let who = packet.sender, data = packet.payload
        var talk = talks[who] ?? Talk()
        talk.tries = talk.tries.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        guard talk.tries.count <= 30, data.count <= 2048 else { return }
        switch data.count {
        case 32:
            // Both have begun at once: the smaller name goes on, the other one answers.
            if talk.asked != nil, Date().timeIntervalSince(talk.began) < 10 { if id.lexicographicallyPrecedes(who) { talks[who] = talk; return }; talk.asked = nil }
            var noise = BitNoise(first:false,me:me.noise)
            guard (try? noise.read(data)) != nil, let reply = try? noise.write() else { break }
            talk.answered = noise; talks[who] = talk
            out(BitPacket(type:BitPacket.Kind.handshake,sender:id,to:who,payload:reply)); return
        case 96:
            guard var noise = talk.asked, (try? noise.read(data)) != nil, let last = try? noise.write() else { break }
            talk.asked = nil; talks[who] = talk
            guard BitCard.id(noise.them!) == who else { return }
            out(BitPacket(type:BitPacket.Kind.handshake,sender:id,to:who,payload:last)); begin(noise.keys(),who); return
        case 64:
            guard var noise = talk.answered, (try? noise.read(data)) != nil else { break }
            talk.answered = nil; talks[who] = talk
            guard BitCard.id(noise.them!) == who else { return }
            begin(noise.keys(),who); return
        default: break
        }
        talks[who] = talk
    }
    private func begin(_ session:BitSession,_ who:Data) {
        var talk = talks[who] ?? Talk()
        talk.sessions = (talk.sessions + [session]).suffix(2)
        let early = talk.early; talk.early = []; talks[who] = talk
        peers[who]?.closed = true; show()
        // The original says who it is once more, inside.
        close(Data([0x21,1,1,1,0,2,32]) + me.sign.publicKey.rawRepresentation,who)
        early.forEach { open($0,who) }
        flush(who)
    }
    private func open(_ data:Data,_ who:Data) {
        guard var talk = talks[who], !talk.sessions.isEmpty || talk.answered != nil else { if peers[who] != nil, talks[who]?.asked == nil { greet(who) }; return }
        for at in talk.sessions.indices.reversed() {
            guard let text = try? talk.sessions[at].open(data) else { continue }
            // The other side writes with this one, so it is the one both have.
            let used = talk.sessions.remove(at:at); talk.sessions.append(used)
            talks[who] = talk; hear(text,who); return
        }
        // It may have come before the last word of the greeting.
        if talk.answered != nil, talk.early.count < 32 { talk.early.append(data); talks[who] = talk }
    }
    private func hear(_ text:Data,_ who:Data) {
        guard let kind = text.first, let peer = peers[who] else { return }
        let body = Data(text.dropFirst())
        peers[who]!.seen = Date()
        switch kind {
        case 1:
            guard let all = BitCard.fields(body), Set(all.keys) == [0,1], let mark = String(data:all[0]!,encoding:.utf8), !mark.isEmpty, let words = String(data:all[1]!,encoding:.utf8) else { return }
            tell.yield(.whispered(peer.id,BitLine(id:mark,from:peer.id,name:peer.name,text:words,at:Date())))
            close(Data([3]) + Data(mark.utf8),who)
        case 2: if let mark = String(data:body,encoding:.utf8) { tell.yield(.fate(mark,.read)) }
        case 3: if let mark = String(data:body,encoding:.utf8) { tell.yield(.fate(mark,.delivered)) }
        default: break
        }
    }
    func digits(_ peer:String) -> String? { Data(hex:peer).flatMap { peers[$0] }.map { MeshCard.digits(me.noise.publicKey.rawRepresentation,$0.noise) } }
}
