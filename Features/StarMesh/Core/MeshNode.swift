import CryptoKit
import Foundation

/// What this node may do. Every part can be turned off by itself.
struct MeshPolicy:Sendable,Equatable {
    enum Sight:String,Codable,CaseIterable,Sendable { case everyone, known, nobody }
    var name = "", sight = Sight.everyone
    var relay = true
    /// Bytes for the letters of others. Zero keeps none.
    var store = 64_000_000
    /// Bytes in a second for the traffic of others. Zero is no limit.
    var pace = 0
    var share = false, room = false, mind = ""
    var exit:MeshExitSign?, chains:[Data] = []
}

/// What the network looks like from here. Only what nodes have really said.
struct MeshMap:Sendable,Equatable {
    struct Node:Sendable,Equatable,Identifiable {
        let id:MeshAddress
        var card:MeshCard?
        /// Someone this device already knows, also when they show themselves to nobody else.
        var known:MeshPersonID?
        var near:[MeshAddress:MeshLinkKind]
        var gives:MeshBeacon.Gives
        /// Steps from here. Nil when there is no way.
        var steps:Int?
        var box:Data
        /// Can lead to the internet, on the terms it says.
        var exit:MeshExitSign? { gives.exit }
    }
    var me:MeshAddress = ""
    var nodes:[MeshAddress:Node] = [:]
    /// The neighbours of this device and what they are reached over.
    var links:[MeshAddress:MeshLinkKind] = [:]
    /// What each of those lines is closed with, as both ends agreed.
    var seals:[MeshAddress:MeshSuite] = [:]
    var next:[MeshAddress:MeshAddress] = [:]
    func path(to end:MeshAddress) -> [MeshAddress]? { ways[end] }
    var ways:[MeshAddress:[MeshAddress]] = [:]
    /// Letters of others that are carried here, their bytes, and how many have arrived so far.
    var held = 0, weight = 0, helped = 0
    /// Letters from here that nobody has received yet.
    var mail:[Mail] = []
    struct Mail:Sendable,Equatable,Identifiable { let id:String, to:MeshAddress, sort:MeshPost.Class, until:Date, given:Int, bytes:Int }
}
/// Bytes that really moved, and between whom.
struct MeshFlow:Sendable { enum Sort:Sendable { case mine, toMe, relayed }; let path:[MeshAddress], bytes:Int, sort:Sort, bulk:Bool }

/// One node. It knows its neighbours, passes things on, and opens only what is meant for it.
actor MeshNode {
    enum Event:Sendable {
        case map(MeshMap)
        case letter(MeshSeal.Inner,id:String,from:MeshAddress)
        case room(MeshSeal.Inner,id:String,from:MeshAddress)
        case flow(MeshFlow)
    }
    nonisolated let events:AsyncStream<Event>
    private let tell:AsyncStream<Event>.Continuation
    private(set) var keys:MeshKeys
    private(set) var policy:MeshPolicy
    /// Shared with each known person, to recognize one another.
    private var known:[MeshPersonID:Data] = [:], blocked:Set<MeshPersonID> = []

    private struct Line { let link:MeshLink, address:MeshAddress, suite:MeshSuite }
    private var lines:[UUID:Line] = [:]
    private var beacons:[MeshAddress:(beacon:MeshBeacon,turn:UInt64,at:ContinuousClock.Instant)] = [:]
    private var passports:[MeshAddress:MeshPassport] = [:], wanted:[MeshAddress:ContinuousClock.Instant] = [:]
    /// The last full beacon of this node, and how often it has only said that nothing changed since.
    private var said:MeshBeacon?, beats = 0, mine:MeshPassport?
    private var tunnels:[Data:MeshTunnel] = [:], doors:[MeshAddress:Data] = [:], lost:[MeshAddress:ContinuousClock.Instant] = [:]
    private var digging:[MeshAddress:(id:Data,key:XWingMLKEM768X25519.PrivateKey,offer:Data,at:ContinuousClock.Instant)] = [:]
    private var seen:[String:ContinuousClock.Instant] = [:]
    private var hold:BundleStore
    /// What each neighbour has, as far as it is known, and where a bundle was last taken straight to.
    private var has:[MeshAddress:Set<Data>] = [:], tried:[Data:ContinuousClock.Instant] = [:], goneBy:[MeshAddress:Int] = [:], saving:Task<Void,Never>?
    private var map = MeshMap()
    private var turn:UInt64 = 0
    private var announcing:Task<Void,Never>?, clock:Task<Void,Never>?
    private var relayed:[(MeshPacket,MeshAddress)] = [], relaying = false, pace:MeshPace
    private var beaconPace:[UUID:MeshPace] = [:]
    private(set) var asleep = false
    /// How long a node is believed to be there after its last word.
    private let patience:Duration, beat:Duration

    init(keys:MeshKeys,policy:MeshPolicy,folder:URL?,beat:Duration = .seconds(25)) {
        self.keys = keys; self.policy = policy; self.beat = beat; patience = beat * 4
        hold = BundleStore(folder); pace = MeshPace(policy.pace)
        (events,tell) = AsyncStream.makeStream(bufferingPolicy:.bufferingNewest(8192))
        map.me = keys.now.address
    }
    var address:MeshAddress { keys.now.address }

    // MARK: Life

    func start() {
        asleep = false
        clock?.cancel()
        clock = Task { [weak self,beat] in while !Task.isCancelled { try? await Task.sleep(for:beat); await self?.tick() } }
        changed()
    }
    /// Says goodbye, so that nobody waits for a device that is about to be paused.
    func stop() async {
        asleep = true
        clock?.cancel(); announcing?.cancel(); announcing = nil
        let last = beacon(leaving:true); said = nil
        for line in lines.values { try? await line.link.post(.beacon(last,hops:MeshPacket.reach),bulk:true) }
        hold.save()
        let ending = lines.values.map(\.link)
        lines = [:]; has = [:]; beacons = [:]; passports = [:]; tunnels = [:]; doors = [:]; digging = [:]
        for link in ending { await link.close() }
        redraw()
    }
    func set(_ new:MeshPolicy) {
        guard new != policy else { return }
        policy = new; pace = MeshPace(new.pace); sweep()
        changed()
    }
    func set(known:[MeshPersonID:Data],blocked:Set<MeshPersonID>) {
        self.known = known; self.blocked = blocked
        for line in lines.values { if let face = passports[line.address]?.face, blocked.contains(face.card.id) { let link = line.link; Task { await link.close() } } }
        for address in beacons.keys where passports[address]?.face.map({ blocked.contains($0.card.id) }) == true { beacons[address] = nil }
        for (id,one) in tunnels where blocked.contains(one.card.id) { tunnels[id] = nil }
        changed()
    }
    /// A new address. The lines begin again under it.
    func turnKeys(force:Bool = false) async -> Bool {
        guard keys.turn(force:force) else { return false }
        let ending = lines.values.map(\.link)
        lines = [:]; tunnels = [:]; doors = [:]; digging = [:]; mine = nil; said = nil
        for link in ending { await link.close() }
        changed()
        return true
    }
    private func tick() async {
        let now = ContinuousClock.now
        for (address,one) in beacons where now - one.at > patience { beacons[address] = nil }
        if passports.count > 500 { passports = passports.filter { beacons[$0.key] != nil } }
        wanted = wanted.filter { now - $0.value < .seconds(5) }; lost = lost.filter { now - $0.value < .seconds(5) }; digging = digging.filter { now - $0.value.at < .seconds(20) }
        // An old tunnel stays a little longer for what is still on the way.
        for (id,one) in tunnels where now - one.made > MeshTunnel.life + .seconds(120) { tunnels[id] = nil }
        if seen.count > 20_000 { seen = seen.filter { now - $0.value < .seconds(3600) } }
        for (id,line) in lines { if now - (await line.link.heard) > patience { await line.link.close(); lines[id] = nil } else { try? await line.link.post(.ping(0)); await line.link.refresh() } }
        sweep(); goneBy = [:]
        has = has.filter { map.links[$0.key] != nil }; tried = tried.filter { now - $0.value < .seconds(300) }
        await flush(); saveSoon()
        await announce()
    }

    // MARK: Lines

    func attach(_ pipe:any MeshPipe) {
        guard !asleep else { pipe.close(); return }
        let link = MeshLink(pipe)
        Task {
            await link.run { bond in await self.hello(bond) } open:{ frame,bond in await self.meet(link,frame,bond) } each:{ frame,size in await self.take(frame,from:link,size) }
            self.ended(link)
        }
    }
    /// The line itself is closed to everyone else, so both sides can show their key here.
    private func hello(_ bond:Data) -> MeshFrame? {
        guard !asleep, let proof = try? keys.now.sign.sign(bond) else { return nil }
        let now = fullBeacon()
        return .hello(passport(),beacon:now,bond:proof)
    }
    private func meet(_ link:MeshLink,_ frame:MeshFrame,_ bond:Data) async -> Bool {
        guard case .hello(let pass,let theirs,let proof) = frame, let suite = await link.suite, pass.genuine, theirs.address == pass.address, theirs.address != address, !asleep, theirs.genuine(pass.keys),
              MeshSigner.check(pass.keys,proof,bond), pass.face.map({ blocked.contains($0.card.id) }) != true else { return false }
        // A second line over the same radio takes the place of the first, which is probably dead.
        for twin in lines.values.filter({ $0.address == theirs.address && $0.link.kind == link.kind && link.kind != .loop }) { lines[twin.link.id] = nil; await twin.link.close() }
        lines[link.id] = Line(link:link,address:theirs.address,suite:suite)
        passports[theirs.address] = pass
        learn(theirs)
        for (_,one) in beacons where one.beacon.address != theirs.address { if let pass = passports[one.beacon.address] { try? await link.post(.passport(pass)) }; try? await link.post(.beacon(one.beacon,hops:MeshPacket.reach - 1)) }
        changed()
        let line = lines[link.id]!; has[line.address] = nil
        Task { await greet(line) }
        return true
    }
    private func ended(_ link:MeshLink) {
        beaconPace[link.id] = nil
        guard let line = lines.removeValue(forKey:link.id) else { return }
        if self.line(to:line.address) == nil { has[line.address] = nil }
        changed()
    }
    private func line(to address:MeshAddress) -> MeshLink? { lines.values.filter { $0.address == address }.min { $0.link.kind.cost < $1.link.kind.cost }?.link }

    // MARK: Beacons

    private func passport() -> MeshPassport {
        let shows = policy.sight == .everyone
        if let mine, mine.address == address, (mine.face != nil) == shows, mine.face.map({ $0.card.name == String(policy.name.prefix(32)) }) ?? true { return mine }
        let made = MeshPassport(keys:keys.now.sign.keys,box:keys.now.open,face:shows ? MeshPassport.face(keys,policy.name) : nil)
        mine = made; return made
    }
    private func fullBeacon() -> MeshBeacon { let made = beacon(); if made.content != said?.content { said = made; beats = 0; return made }; return said! }
    private func beacon(leaving:Bool = false) -> MeshBeacon {
        turn = max(turn + 1,UInt64(Date().timeIntervalSince1970 * 1000))
        var near:[MeshAddress:Int] = [:]
        for line in lines.values { near[line.address] = min(near[line.address] ?? .max,line.link.kind.rawValue) }
        var made = MeshBeacon(address:address,turn:turn,near:leaving ? [:] : near)
        made.gives = .init(relay:policy.relay,store:policy.relay && policy.store > 0,share:policy.share,mind:policy.mind,room:policy.room,exit:policy.exit,chains:Array(policy.chains.prefix(16)))
        made.face = passport().face?.mark
        if policy.sight == .known { made.veil = known.sorted { $0.key < $1.key }.prefix(200).map { MeshBeacon.token($0.value,keys.now.address) } }
        made.past = keys.turns.dropFirst().prefix(6).map { MeshBeacon.trace($0.address,keys.now.address) }
        made.leaving = leaving
        made.sign(keys.now)
        return made
    }
    @discardableResult private func learn(_ beacon:MeshBeacon) -> Bool {
        guard beacon.address != address, beacons[beacon.address].map({ $0.turn < beacon.turn }) ?? (beacons.count < 400) else { return false }
        if beacon.face != nil, let face = passports[beacon.address]?.face, blocked.contains(face.card.id) { return false }
        if beacon.leaving { return beacons.removeValue(forKey:beacon.address) != nil }
        beacons[beacon.address] = (beacon,beacon.turn,.now)
        return true
    }
    /// Several changes at once are told once.
    private func changed() {
        redraw()
        guard announcing == nil, !asleep else { return }
        announcing = Task { try? await Task.sleep(for:.milliseconds(120)); guard !Task.isCancelled else { return }; self.announcing = nil; await self.announce() }
    }
    private func announce() async {
        guard !asleep else { return }
        let mine = beacon()
        // Said in full when something is new, and now and then for whoever missed it. In between a small sign is enough.
        if let old = said, old.content == mine.content, beats < 12 {
            beats += 1
            let beat = MeshBeat(old,mine.turn,keys.now)
            for line in lines.values { try? await line.link.post(.beat(beat,hops:MeshPacket.reach)) }
        } else {
            let showed = said?.face; said = mine; beats = 0
            for line in lines.values { if mine.face != showed { try? await line.link.post(.passport(passport())) }; try? await line.link.post(.beacon(mine,hops:MeshPacket.reach)) }
        }
        redraw()
        await flush()
    }

    // MARK: Ways

    /// The cheapest way to each node. Only nodes that pass things on are walked through, and a line counts when both ends name it.
    private func redraw() {
        var out = MeshMap(); let me = address
        out.me = me; let others = hold.all.values.filter { one in !one.mine && !keys.turns.contains { $0.address == one.to } }; out.held = Set(others.map(\.id)).count; out.weight = others.reduce(0) { $0 + $1.bytes }; out.helped = hold.helped
        out.mail = Dictionary(grouping:hold.all.values.filter { $0.mine && !$0.to.isEmpty },by:\.id).values.map { all in
            let one = all[0]; return .init(id:one.name,to:one.to,sort:.init(rawValue:one.sort) ?? .normal,until:one.came + (one.life - one.age),given:all.map(\.given).min() ?? 0,bytes:all.reduce(0) { $0 + $1.bytes })
        }.sorted { ($0.until,$0.id) < ($1.until,$1.id) }
        for line in lines.values { let old = out.links[line.address]; if old == nil || old!.cost > line.link.kind.cost { out.links[line.address] = line.link.kind; out.seals[line.address] = line.suite } }
        var cost:[MeshAddress:Double] = [me:0], open:Set<MeshAddress> = [me], done:Set<MeshAddress> = []
        out.ways[me] = [me]
        while let at = open.min(by:{ (cost[$0]!,$0) < (cost[$1]!,$1) }) {
            open.remove(at); done.insert(at)
            guard at == me || beacons[at]?.beacon.gives.relay == true else { continue }
            let steps:[(MeshAddress,Double)] = at == me ? out.links.map { ($0.key,$0.value.cost) } :
                beacons[at]!.beacon.near.compactMap { far,kind in beacons[far]?.beacon.near[at] != nil ? (far,MeshLinkKind(rawValue:kind)?.cost ?? 4) : nil }
            for (far,price) in steps where !done.contains(far) && far != me {
                let sum = cost[at]! + price
                if sum < cost[far] ?? .infinity { cost[far] = sum; out.ways[far] = out.ways[at]! + [far]; open.insert(far) }
            }
        }
        for (address,one) in beacons {
            guard let pass = passports[address] else { continue }
            let b = one.beacon, way = out.ways[address], face = b.face == nil ? nil : pass.face
            var friend = face.flatMap { known[$0.card.id] != nil ? $0.card.id : nil }
            if friend == nil, !b.veil.isEmpty { friend = known.first { b.veil.contains(MeshBeacon.token($0.value,address)) }?.key }
            out.nodes[address] = .init(id:address,card:face?.card,known:friend,near:b.near.compactMapValues(MeshLinkKind.init),gives:b.gives,steps:way.map { $0.count - 1 },box:pass.box)
            if let way, way.count > 1 { out.next[address] = way[1] }
        }
        out.ways[me] = nil
        guard out != map else { return }
        map = out
        tell.yield(.map(out))
    }
    /// Where an address is now. Letters to yesterday's address still find their way.
    private func now(_ to:MeshAddress) -> MeshAddress? {
        if map.next[to] != nil { return to }
        return beacons.first { address,one in !one.beacon.past.isEmpty && map.next[address] != nil && one.beacon.past.contains(MeshBeacon.trace(to,address)) }?.key
    }

    // MARK: Sending

    enum Fate:Sendable,Equatable { case sent, waiting, nowhere }
    /// Closes a letter for one address and sends it on its way.
    func send(_ body:Data,id:String,to:MeshAddress,box:Data,waits:Bool,bulk:Bool = false,post:MeshPost = .init(),dig:MeshSeal.Dig? = nil) async throws -> Fate {
        let card = keys.card(policy.name)
        let key = waits ? MeshCode.random(16) : nil
        let sealed = try MeshSeal.close(body,id:id,to:to,box:box,card:card,keys:keys,dig:dig,key:key)
        guard sealed.count <= MeshPacket.most else { throw MeshFault.tooLarge }
        let packet = MeshPacket(id:id,from:address,to:to,hops:MeshPacket.reach,born:Int(Date().timeIntervalSince1970),waits:waits,body:sealed)
        seen[id] = .now
        let fate = await route(packet,bulk:bulk)
        guard fate == .nowhere, let key else { return fate }
        var kept = false
        for one in Bundle7(packet,post,lock:MeshCode.hash(key)).cut(BundleStore.piece) { if hold.keep(one,mine:true,by:"",within:64_000_000) != nil { kept = true } }
        guard kept else { return .nowhere }
        hold.save(); for line in best { await share(line) }; redraw()
        return .waiting
    }
    /// To everyone who is in the room near here. It is signed and not secret.
    func shout(_ body:Data,id:String) async throws {
        let proof = try keys.me.prove(MeshCode.hash(Data("starmesh room 2".utf8),Data(id.utf8),body))
        let packet = MeshPacket(id:id,from:address,to:"",hops:MeshPacket.reach,born:Int(Date().timeIntervalSince1970),waits:false,body:MeshCode.pack(MeshSeal.Inner(card:keys.card(policy.name),body:body,proof:proof)))
        guard packet.body.count <= MeshPacket.most else { throw MeshFault.tooLarge }
        seen[id] = .now
        for line in best { try? await line.link.post(.packet(packet)); tell.yield(.flow(.init(path:[address,line.address],bytes:packet.body.count,sort:.mine,bulk:false))) }
        // Whoever comes later hears it too, for a day.
        guard packet.body.count <= 24_000 else { return }
        if hold.keep(Bundle7(packet,.init(sort:.normal,life:86_400),lock:MeshCode.random(32)),mine:true,by:"",within:64_000_000) != nil { hold.save(); for line in best { await share(line) } }
    }
    private var best:[Line] { Set(lines.values.map(\.address)).compactMap { a in lines.values.filter { $0.address == a }.min { $0.link.kind.cost < $1.link.kind.cost } } }
    private func route(_ packet:MeshPacket,bulk:Bool) async -> Fate {
        if let end = now(packet.to), let step = map.next[end], let link = line(to:step) {
            do {
                try await link.post(.packet(packet),bulk:bulk)
                let mine = packet.from == address
                tell.yield(.flow(.init(path:mine ? map.ways[end] ?? [address,step] : [address,step],bytes:packet.body.count,sort:mine ? .mine : .relayed,bulk:bulk)))
                return .sent
            } catch {}
        }
        return .nowhere
    }

    // MARK: Carrying

    private func sweep() {
        // What is meant for this device stays also when it carries nothing for others.
        if policy.store == 0 { for one in Array(hold.all.values) where !one.mine && !keys.turns.contains(where:{ $0.address == one.to }) { hold.drop(one.id) } }
        hold.sweep(within:max(policy.store,16_000_000)); saveSoon()
    }
    /// The list of what is here changes often; it is written at most once in a second.
    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { try? await Task.sleep(for:.seconds(1)); saving = nil; hold.save() }
    }

    private func post(_ line:Line,_ frame:MeshFrame,_ bytes:Int,_ sort:MeshFlow.Sort) async -> Bool {
        guard (try? await line.link.post(frame,bulk:true)) != nil else { return false }
        tell.yield(.flow(.init(path:[address,line.address],bytes:bytes,sort:sort,bulk:false))); return true
    }
    /// Two devices meet: each says what it has, and gets what it lacks.
    private func greet(_ line:Line) async {
        let list = hold.list(line.link.kind == .bluetooth ? 600 : 4000)
        try? await line.link.post(.list(list),bulk:true)
    }
    /// Gives a neighbour what it does not have, the most urgent first. Half of the copies go along, so that they spread
    /// without flooding everyone; the last copy waits for the person it is meant for.
    private func share(_ line:Line) async {
        guard beacons[line.address]?.beacon.gives.store == true, has[line.address] != nil else { return }
        for key in hold.all.values.sorted(by:BundleStore.first).map(\.key) {
            // Asked again each time, because the last one may have taken a while.
            guard let one = hold.all[key], has[line.address]?.contains(key) == false, one.by != line.address, one.from != line.address, one.mine || (policy.relay && policy.store > 0), one.to.isEmpty || (one.copies > 1 && now(one.to) == nil && !keys.turns.contains { $0.address == one.to }) else { continue }
            let give = one.to.isEmpty ? 1 : one.copies / 2
            guard let data = hold.read(one.key,copies:give,last:address) else { continue }
            if !one.mine { let wait = pace.take(data.count); if wait > .zero { try? await Task.sleep(for:wait) } }
            has[line.address,default:[]].insert(one.key)
            guard await post(line,.bundle(data),data.count,one.mine ? .mine : .relayed) else { has[line.address]?.remove(one.key); return }
            hold.gave(one.key,give); saveSoon()
        }
    }
    /// Whoever is there now gets their letters. They stay here until the other side has shown that they arrived.
    private func flush() async {
        var moved = false
        for one in hold.all.values.sorted(by:BundleStore.first) where !one.to.isEmpty && tried[one.key].map({ ContinuousClock.now - $0 > .seconds(45) }) ?? true {
            guard let end = now(one.to), one.mine || policy.relay, let data = hold.read(one.key,copies:1,last:address) else { continue }
            tried[one.key] = .now
            let packet = MeshPacket(id:MeshCode.random(8).hex,from:address,to:end,hops:MeshPacket.reach,born:Int(Date().timeIntervalSince1970),waits:false,bundle:true,body:data)
            if await route(packet,bulk:true) == .sent { moved = true } else { tried[one.key] = nil }
        }
        for line in best { await share(line) }
        if moved { redraw() }
    }
    private func arrive(_ data:Data,from line:Line?,by station:MeshAddress? = nil) async {
        guard let bundle = try? Bundle7(data), let id = BundleStore.id(bundle), let packet = bundle.packet else { return }
        let known = hold.all.count
        if keys.turns.contains(where:{ $0.address == packet.to }) {
            if let done = hold.gone[id] { await announce([BundleKey(id:id,key:done.key)],except:nil); return }
            guard hold.keep(bundle,mine:false,by:station ?? line?.address ?? packet.from,within:max(policy.store,16_000_000)) != nil || hold.all.values.contains(where:{ $0.id == id }), let whole = hold.whole(id)?.packet else { return }
            hold.drop(id)
            guard let inner = try? MeshSeal.open(whole.body,id:whole.id,from:whole.from,to:whole.to,keys:keys) else { return }
            // The proof goes out also for someone who is blocked here: it says nothing but that the way is free again.
            if let key = inner.key, MeshCode.hash(key) == bundle.mark?.lock { await gone([BundleKey(id:id,key:key)],from:nil) }
            guard seen.updateValue(.now,forKey:whole.id) == nil, !blocked.contains(inner.card.id), !inner.body.isEmpty else { return }
            tell.yield(.letter(inner,id:whole.id,from:whole.from)); saveSoon(); return
        }
        guard let by = station ?? line?.address else { return }
        if packet.to.isEmpty {
            guard let inner = MeshCode.open(MeshSeal.Inner.self,packet.body), inner.proof?.holds(inner.card.key,MeshCode.hash(Data("starmesh room 2".utf8),Data(packet.id.utf8),inner.body)) == true, !blocked.contains(inner.card.id) else { return }
            if seen.updateValue(.now,forKey:packet.id) == nil, policy.room { tell.yield(.room(inner,id:packet.id,from:packet.from)) }
        }
        guard policy.relay, policy.store > 0, let one = hold.keep(bundle,mine:false,by:by,within:policy.store) else { return }
        if let line { has[line.address,default:[]].insert(one.key); tell.yield(.flow(.init(path:[line.address,address],bytes:data.count,sort:.relayed,bulk:false))) }
        if hold.all.count != known { saveSoon(); redraw(); await flush() }
    }
    // MARK: Stations
    // A station keeps closed letters like any other device, but it speaks a smaller language, because it is a small computer.
    // What it lent is told in its words here; what is opened, kept and forgotten follows the same rules as everywhere.

    /// What is written on the outside of one letter that a station may take along.
    struct Load:Sendable { let key:Data, id:Data, to:Data, sort:Int, life:Int, lock:Data, mine:Bool }
    func loads() -> [Load] {
        hold.all.values.sorted(by:BundleStore.first).compactMap { one in
            guard one.mine || (policy.relay && policy.store > 0), one.to.isEmpty || one.copies > 1, one.bytes < 65_000, one.left > 60, !keys.turns.contains(where:{ $0.address == one.to }), let to = one.to.isEmpty ? Data() : Data(hex:one.to), to.isEmpty || to.count == 16 else { return nil }
            return Load(key:one.key,id:one.id,to:to,sort:one.sort,life:Int(one.left),lock:one.lock,mine:one.mine)
        }
    }
    /// The letter itself, with half of the copies. `took` is called once the station has it.
    func load(_ key:Data) -> (Data,Int)? { guard let one = hold.all[key] else { return nil }; let give = one.to.isEmpty ? 1 : max(1,one.copies / 2); return hold.read(key,copies:give,last:address).map { ($0,give) } }
    func took(_ key:Data,_ copies:Int) { hold.gave(key,copies); saveSoon(); redraw() }
    enum Want:Int,Sendable { case no, carry, near, mine }
    /// Whether a letter that lies on a station is of use here: for this device, for someone who is there now, or to carry on.
    func wants(_ key:Data,_ id:Data,_ to:Data) -> Want {
        let to = to.hex; if keys.turns.contains(where:{ $0.address == to }) { return hold.gone[id] == nil ? .mine : .no }
        guard hold.all[key] == nil, hold.gone[id] == nil, policy.relay, policy.store > 0 else { return .no }
        return !to.isEmpty && now(to) != nil ? .near : .carry
    }
    /// A letter that lay on a station, for so many seconds.
    func bring(_ data:Data,lain:Double,station:String) async {
        guard var bundle = try? Bundle7(data) else { return }
        bundle.age += UInt64(max(0,min(lain,Double(MeshPost.longest))) * 1000)
        await arrive(bundle.data,from:nil,by:station)
    }
    /// The proofs for letters that lie on a station and have arrived, so that it can let go of them.
    func proofs(_ ids:Set<Data>) -> [BundleKey] { hold.gone.filter { ids.contains($0.key) }.map { BundleKey(id:$0.key,key:$0.value.key) } }
    func settle(_ all:[BundleKey]) async { await gone(all,from:nil) }

    /// Hears of letters that have arrived, lets go of the copies here and passes it on.
    private func gone(_ all:[BundleKey],from line:Line?) async {
        if let line { goneBy[line.address,default:0] += all.count; guard goneBy[line.address]! < 3000 else { return } }
        let news = all.prefix(1000).filter { hold.settle($0) }
        guard !news.isEmpty else { return }
        await announce(news,except:line?.address); saveSoon(); redraw()
    }
    private func announce(_ all:[BundleKey],except:MeshAddress?) async { for line in best where line.address != except { try? await line.link.post(.gone(all),bulk:true) } }
    /// The other side has it, so nobody needs to keep it.
    func settled(_ start:String) { for one in Array(hold.all.values) where one.mine && one.name.hasPrefix(start) { hold.drop(one.id) }; saveSoon(); redraw() }
    /// To a node that is there now. It does not wait and is not kept. The first ones go as letters while a tunnel is dug.
    func pass(_ body:Data,to address:MeshAddress,bulk:Bool) async -> Bool {
        if let id = doors[address], var tunnel = tunnels[id], !tunnel.stale {
            guard map.next[address] != nil, let closed = try? tunnel.close(body,Data((self.address + address).utf8)), closed.count <= MeshPacket.most else { return false }
            tunnels[id] = tunnel
            return await route(MeshPacket(id:"",from:self.address,to:address,hops:MeshPacket.reach,born:Int(Date().timeIntervalSince1970),waits:false,tunnel:true,body:closed),bulk:bulk) == .sent
        }
        guard let box = map.nodes[address]?.box else { return false }
        return (try? await send(body,id:MeshCode.random(8).hex,to:address,box:box,waits:false,bulk:bulk,dig:offer(address))) == .sent
    }
    private func offer(_ address:MeshAddress) -> MeshSeal.Dig? {
        guard digging[address].map({ ContinuousClock.now - $0.at > .seconds(8) }) ?? true, let key = try? XWingMLKEM768X25519.PrivateKey() else { return nil }
        let id = MeshCode.random(8), dig = MeshSeal.Dig.offer(id:id,key:key.publicKey.rawRepresentation,suites:Data(MeshSuite.spoken.map(\.rawValue)))
        digging[address] = (id,key,MeshCode.pack(dig),.now)
        return dig
    }
    /// Which cipher the tunnel to a node uses, if there is one.
    func tunnel(to address:MeshAddress) -> MeshSuite? { doors[address].flatMap { tunnels[$0]?.suite } }
    private func dig(_ data:Data,_ inner:MeshSeal.Inner,_ from:MeshAddress) async {
        guard let dig = MeshCode.open(MeshSeal.Dig.self,data) else { return }
        switch dig {
        case .offer(let id,let key,let suites):
            guard id.count == 8, tunnels[id] == nil, tunnels.count < 256, let suite = MeshSuite.common(suites), let box = map.nodes[from]?.box,
                  let made = try? XWingMLKEM768X25519.PublicKey(rawRepresentation:key).encapsulate() else { return }
            tunnels[id] = MeshTunnel(id:id,peer:from,card:inner.card,secret:made.sharedSecret,said:MeshCode.hash(data,made.encapsulated,Data([suite.rawValue])),suite:suite,first:false)
            _ = try? await send(Data(),id:MeshCode.random(8).hex,to:from,box:box,waits:false,dig:.answer(id:id,wrap:made.encapsulated,suite:suite))
            // The other side can open from the moment it has the answer, which goes ahead of whatever follows.
            doors[from] = id
        case .answer(let id,let wrap,let suite):
            guard let mine = digging[from], mine.id == id, MeshSuite.spoken.contains(suite), let secret = try? mine.key.decapsulate(wrap) else { return }
            digging[from] = nil
            tunnels[id] = MeshTunnel(id:id,peer:from,card:inner.card,secret:secret,said:MeshCode.hash(mine.offer,wrap,Data([suite.rawValue])),suite:suite,first:true); doors[from] = id
        case .lost(let id): if tunnels[id]?.peer == from { tunnels[id] = nil; doors[from] = nil }
        }
    }
    private func through(_ packet:MeshPacket) async {
        let id = Data(packet.body.prefix(8))
        guard var tunnel = tunnels[id], tunnel.peer == packet.from else {
            guard lost[packet.from] == nil, let box = map.nodes[packet.from]?.box else { return }
            lost[packet.from] = .now
            _ = try? await send(Data(),id:MeshCode.random(8).hex,to:packet.from,box:box,waits:false,dig:.lost(id:id)); return
        }
        guard !blocked.contains(tunnel.card.id), let body = try? tunnel.open(packet.body,Data((packet.from + packet.to).utf8)) else { return }
        tunnels[id] = tunnel
        tell.yield(.letter(.init(card:tunnel.card,body:body),id:"",from:packet.from))
    }

    // MARK: Receiving

    private func take(_ frame:MeshFrame,from link:MeshLink,_ size:Int) async {
        guard let line = lines[link.id] else { return }
        switch frame {
        case .passport(let pass):
            guard (beaconPace[link.id,default:MeshPace(200_000)]).take(size) < .seconds(2), pass.address != address, passports[pass.address] != pass, passports.count < 1000 || beacons[pass.address] != nil, pass.genuine else { return }
            passports[pass.address] = pass; wanted[pass.address] = nil
        case .want(let who):
            guard (beaconPace[link.id,default:MeshPace(200_000)]).take(4000) < .seconds(2) else { return }
            if who == address { try? await link.post(.passport(passport())); try? await link.post(.beacon(fullBeacon(),hops:MeshPacket.reach)) }
            else if let pass = passports[who], let one = beacons[who] { try? await link.post(.passport(pass)); try? await link.post(.beacon(one.beacon,hops:MeshPacket.reach - 1)) }
        case .beat(let beat,let hops):
            guard (beaconPace[link.id,default:MeshPace(200_000)]).take(size) < .seconds(2), hops > 0, hops <= MeshPacket.reach, beat.address != address else { return }
            guard let one = beacons[beat.address], let pass = passports[beat.address], one.beacon.content == beat.of else { await want(beat.address,link); return }
            guard one.turn < beat.turn, beat.genuine(pass.keys) else { return }
            beacons[beat.address] = (one.beacon,beat.turn,.now)
            if policy.relay, hops > 1 { for other in best where other.address != line.address && other.address != beat.address { try? await other.link.post(.beat(beat,hops:hops - 1)) } }
        case .beacon(let beacon,let hops):
            // Nobody may fill the network with beacons.
            guard (beaconPace[link.id,default:MeshPace(200_000)]).take(size) < .seconds(2), hops > 0, hops <= MeshPacket.reach, beacon.address != address,
                  beacons[beacon.address].map({ $0.turn < beacon.turn }) ?? true else { return }
            guard let pass = passports[beacon.address], beacon.face == nil || pass.face?.mark == beacon.face else { if !beacon.leaving { await want(beacon.address,link) }; return }
            guard beacon.genuine(pass.keys) else { return }
            let old = beacons[beacon.address]?.beacon
            let first = beacon.leaving ? seen.updateValue(.now,forKey:"bye\(beacon.address)\(beacon.turn)") == nil : true
            guard learn(beacon) || (beacon.leaving && first) else { return }
            if policy.relay, hops > 1 { for other in best where other.address != line.address && other.address != beacon.address {
                if !beacon.leaving, old == nil || old!.face != beacon.face { try? await other.link.post(.passport(pass)) }
                try? await other.link.post(.beacon(beacon,hops:hops - 1))
            } }
            redraw()
            if old == nil || old!.near != beacon.near { await flush() }
        case .packet(let packet): await take(packet,from:line)
        case .list(let list):
            guard list.have.count <= 64_000, list.gone.count <= 2000 else { return }
            let have = [UInt8](list.have); has[line.address] = Set(stride(from:0,to:have.count - 7,by:8).map { Data(have[$0..<$0 + 8]) })
            await gone(list.gone,from:line); await share(line)
        case .bundle(let data): await arrive(data,from:line)
        case .gone(let all): await gone(all,from:line)
        default: break
        }
    }
    private func want(_ who:MeshAddress,_ link:MeshLink) async {
        guard wanted[who].map({ ContinuousClock.now - $0 > .seconds(2) }) ?? true else { return }
        wanted[who] = .now
        try? await link.post(.want(who))
    }
    private func take(_ packet:MeshPacket,from line:Line) async {
        // A tunnel counts its pieces itself. Everything else is taken once.
        guard packet.fresh, packet.body.count <= MeshPacket.most, packet.id.count <= 64, packet.tunnel ? !packet.waits && !packet.to.isEmpty : seen.updateValue(.now,forKey:packet.id) == nil else { return }
        if packet.to.isEmpty {
            tell.yield(.flow(.init(path:[line.address,address],bytes:packet.body.count,sort:.toMe,bulk:false)))
            if policy.relay, packet.hops > 1 { var on = packet; on.hops -= 1; for other in best where other.address != line.address { try? await other.link.post(.packet(on)) } }
            guard policy.room, let inner = MeshCode.open(MeshSeal.Inner.self,packet.body), !blocked.contains(inner.card.id),
                  inner.proof?.holds(inner.card.key,MeshCode.hash(Data("starmesh room 2".utf8),Data(packet.id.utf8),inner.body)) == true else { return }
            tell.yield(.room(inner,id:packet.id,from:packet.from))
        } else if keys.turns.contains(where:{ $0.address == packet.to }) {
            tell.yield(.flow(.init(path:map.ways[packet.from]?.reversed() ?? [line.address,address],bytes:packet.body.count,sort:.toMe,bulk:packet.body.count > 20_000)))
            if packet.tunnel { await through(packet); return }
            if packet.bundle { await arrive(packet.body,from:nil); return }
            guard let inner = try? MeshSeal.open(packet.body,id:packet.id,from:packet.from,to:packet.to,keys:keys), !blocked.contains(inner.card.id) else { return }
            if let dig = inner.dig { await self.dig(dig,inner,packet.from) }
            guard !inner.body.isEmpty else { return }
            tell.yield(.letter(inner,id:packet.id,from:packet.from))
        } else if policy.relay, packet.hops > 1 {
            var on = packet; on.hops -= 1
            guard relayed.count < 256 else { return }
            relayed.append((on,line.address)); relay()
        }
    }
    /// The traffic of others, no faster than allowed.
    private func relay() {
        guard !relaying else { return }
        relaying = true
        Task {
            while !relayed.isEmpty {
                let (packet,from) = relayed.removeFirst()
                let wait = pace.take(packet.body.count)
                if wait > .zero { try? await Task.sleep(for:wait) }
                if await route(packet,bulk:packet.body.count > 20_000) == .sent { tell.yield(.flow(.init(path:[from,address],bytes:packet.body.count,sort:.relayed,bulk:packet.body.count > 20_000))) }
            }
            relaying = false
        }
    }
}
