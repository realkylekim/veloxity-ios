import Foundation
import Observation

/// The network as the app sees it: who is there, what is said, what is shared. It stands on the node and the depot,
/// which know nothing of the app.
@MainActor @Observable final class MeshHub {
    /// What the app lends to the network. Tests lend something smaller.
    struct Loans {
        var ports:[any MeshPort] = []
        /// Puts something that has arrived whole where the app keeps such things.
        var accept:@Sendable (MeshParcel,[URL]) async throws -> [URL] = { _,urls in urls }
        var run:MeshHost.Run = { _,_,_,_ in throw MeshMindWord.Refusal.off }
        /// The name of the model that answers for others, if there is one.
        var model:@MainActor () -> String? = { nil }
        var dot:@Sendable (MeshDot,[(name:String,text:String)]) async throws -> String = { _,_ in throw MeshMindWord.Refusal.off }
        var room:@Sendable () -> Int64 = { .max }
        var today:@MainActor () -> Double = { 0 }, spend:@MainActor (Double)->Void = { _ in }
        /// Bytes of today that others used of the internet here.
        var given:@MainActor () -> Int64 = { 0 }, give:@MainActor (Int64)->Void = { _ in }
        /// Tests have only the machine they run on.
        var home = false
    }
    var settings:MeshSettings { didSet { if settings != oldValue { if settings.on != oldValue.on || settings.bluetooth != oldValue.bluetooth || (settings.sight == .nobody) != (oldValue.sight == .nobody) { wanted() } else { apply() }; onSettings(settings) } } }
    @ObservationIgnored var onSettings:(MeshSettings)->Void = { _ in }
    var energy = MeshEnergy() { didSet { if energy != oldValue { apply() } } }
    private(set) var running = false
    private(set) var map = MeshMap()
    private(set) var ports:[MeshLinkKind:MeshPortState] = [:]
    private(set) var people:[MeshPersonID:MeshPerson]
    private(set) var chats:[String:MeshChat]
    private(set) var room:[MeshEntry] = []
    private(set) var shelves:[MeshAddress:[MeshOffer]] = [:]
    private(set) var getting:[MeshDepot.Progress] = []
    private(set) var arrived = 0
    private(set) var hosting = false
    /// Bytes of today, as they really moved.
    private(set) var moved = (mine:Int64(0),in:Int64(0),relayed:Int64(0))
    /// Everything that moves, for whoever draws it.
    @ObservationIgnored var onFlow:(MeshFlow)->Void = { _ in }
    /// The conversation on screen. What arrives there counts as seen.
    @ObservationIgnored var open:String? { didSet { if let open { see(open) } } }
    @ObservationIgnored let node:MeshNode
    @ObservationIgnored let depot:MeshDepot
    @ObservationIgnored let archive:MeshArchive
    /// The way out for others, the chains, and the devices that speak Bitchat.
    @ObservationIgnored let exit:NetExit
    let chain:ChainRoom
    let bit:BitRoom
    private(set) var guests = 0
    /// What others are told about the internet here. Nil while nothing is shared.
    private(set) var sign:MeshExitSign?
    /// The tunnel of this device is on and holds everything back that does not go through it.
    var tunnelled = false { didSet { if tunnelled != oldValue { apply() } } }
    @ObservationIgnored private let loans:Loans
    @ObservationIgnored private var host:MeshHost!
    @ObservationIgnored private var asker:MeshAsker!
    @ObservationIgnored private var listening:Task<Void,Never>?
    @ObservationIgnored private var watching:Task<Void,Never>?
    @ObservationIgnored private var clock:Task<Void,Never>?
    @ObservationIgnored private var strangers:[MeshPersonID:[Date]] = [:]
    @ObservationIgnored private var dotTurns:[Date] = []
    @ObservationIgnored private var greeted:Set<MeshAddress> = []
    @ObservationIgnored private(set) var keys:MeshKeys
    var me:MeshPersonID { keys.card("").id }
    var name:String { settings.name.isEmpty ? "Node " + me.prefix(4).uppercased() : settings.name }

    init(_ home:URL,vault:any MeshVault,settings:MeshSettings,loans:Loans,beat:Duration = .seconds(25)) {
        self.settings = settings; self.loans = loans
        archive = MeshArchive(home); keys = MeshKeys(vault)
        people = Dictionary(uniqueKeysWithValues:archive.people().map { ($0.id,$0) }); chats = Dictionary(archive.chats().map { ($0.id,$0) }) { a,_ in a }
        let node = MeshNode(keys:keys,policy:MeshPolicy(),folder:home.appending(path:"Hold"),beat:beat)
        self.node = node
        exit = NetExit(inner:loans.home) { data,to in _ = await node.pass(data,to:to,bulk:data.count > 20_000) }
        let lent = keys
        chain = ChainRoom(home,signer:{ lent.me }) { word,to in await node.pass(MeshCode.pack(MeshLetter(box:Data(),word:.chain(word))),to:to,bulk:false) }
        bit = BitRoom(vault)
        let accept = loans.accept, received = home.appending(path:"Received")
        depot = MeshDepot(home.appending(path:"Parts")) { word,address,bulk in
            await node.pass(MeshCode.pack(MeshLetter(box:Data(),word:.share(word))),to:address,bulk:bulk)
        } accept:{ parcel,urls in
            guard parcel.kind == .file else { return try await accept(parcel,urls) }
            let folder = received.appending(path:parcel.id); try? FileManager.default.removeItem(at:folder)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            return try urls.map { let to = folder.appending(path:$0.lastPathComponent); try FileManager.default.moveItem(at:$0,to:to); return to }
        }
        host = MeshHost(send:{ [weak self] in await self?.pass(.mind($0),$1) ?? false },run:loans.run)
        asker = MeshAsker { [weak self] in await self?.pass(.mind($0),$1) ?? false }
        chain.changed = { [weak self] in self?.apply() }
        host.changed = { [weak self] in guard let self else { return }; hosting = host.working }
        host.spent = loans.spend
        host.closed = { [weak self] in self?.closed }
        listening = Task { [weak self,events = node.events] in for await event in events { await self?.take(event) } }
        watching = Task { [weak self,changes = depot.changes] in for await now in changes { self?.show(now) } }
        Task { [weak self,gifts = depot.gifts] in for await now in gifts { self?.show(now) } }
        for chat in chats.values { for entry in chat.entries { if let file = entry.file, let parcel = entry.note.piece?.parcel { let url = archive.files.appending(path:file); Task { await depot.offer(parcel,[url],listed:false) } } } }
    }

    // MARK: On and off

    /// Called when the app comes to the front, goes away, or the switch is turned.
    var front = true { didSet {
        guard front != oldValue else { return }
        follow()
        // A model needs the graphics chip, which only the app on screen may use.
        if front { if let open { see(open) } } else { host.halt() }
    } }
    /// Something the person started may finish while the app is in the background, for as long as iOS allows it.
    var spared = false { didSet { if spared != oldValue { follow() } } }
    /// iOS lets the app run on although it is not on screen.
    var kept = false { didSet { if kept != oldValue { follow() } } }
    /// Something new was said while nobody was looking.
    @ObservationIgnored var onWord:(MeshChat,MeshEntry)->Void = { _,_ in }
    /// A file that was fetched is here, or a conversation has been looked at.
    @ObservationIgnored var onFile:(MeshChat,MeshEntry)->Void = { _,_ in }
    @ObservationIgnored var onSeen:(String)->Void = { _ in }
    /// What people say about their stations.
    @ObservationIgnored var onStation:(StationWord,MeshPerson,MeshAddress)->Void = { _,_,_ in }
    @ObservationIgnored var onRun:(Bool)->Void = { _ in }
    @ObservationIgnored var onTouch:(MeshTouchWord,MeshCard,MeshAddress)->Void = { _,_,_ in }
    /// How much of a file from here the others have, by the name of the file.
    private(set) var giving:[String:[MeshPersonID:Int64]] = [:]
    @ObservationIgnored private var turning:Task<Void,Never>?
    @ObservationIgnored private var aim = false
    private var due:Bool { settings.on && (front || spared || kept) }
    /// The lines to others stay up while there is still one reason to run.
    private func follow() { if due != aim { wanted() } else { apply() } }
    private func wanted() {
        aim = due
        let last = turning
        turning = Task { await last?.value; await turn(due) }
    }
    func settle() async { await turning?.value }
    private func turn(_ on:Bool) async {
        defer { onRun(running) }
        guard on else { if running { running = false; stopPorts(); await exit.close(); chain.stop(); bit.turn(false,name:"",relay:false); host.halt(); await depot.stop(); await node.stop(); shelves = [:]; greeted = []; archive.flush() }; return }
        _ = await node.turnKeys(); keys = await node.keys
        running = true
        await push()
        await node.start(); await depot.start()
        await exit.tell { [weak self] in Task { @MainActor in self?.apply() } }
        chain.start()
        startPorts()
        clock?.cancel()
        clock = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for:.seconds(60)); await self?.minute() } }
    }
    private func startPorts() {
        for port in loans.ports {
            guard port.kind != .bluetooth || settings.bluetooth else { port.stop(); continue }
            port.start(keys.now.address,seen:settings.sight != .nobody) { [node] pipe in Task { await node.attach(pipe) } } state:{ [weak self] state in Task { @MainActor in self?.ports[port.kind] = state } }
        }
    }
    private func stopPorts() { loans.ports.forEach { $0.stop() }; ports = [:]; clock?.cancel() }
    private func minute() async {
        guard running else { return }
        if await node.turnKeys() { keys = await node.keys; startPorts() }
        apply()
        for chat in chats.values { again(chat.id) }
    }
    /// A new address at once. Old letters no longer find this device.
    func newAddress() async { guard running else { return }; _ = await node.turnKeys(force:true); keys = await node.keys; greeted = []; startPorts() }

    var resting:MeshEnergy.Rest? { energy.rest(settings) }
    private var closed:MeshMindWord.Refusal? {
        if settings.mind == .nobody || loans.model() == nil { return .off }
        if !front { return .busy }
        if resting != nil || (settings.mindCharging && !energy.charging) { return .tired }
        if loans.today() >= Double(settings.mindMinutes) * 60 { return .spent }
        return nil
    }
    /// Why the owner does not let someone out through this device now.
    private func shut(_ person:MeshPerson?) -> NetFrame.Refusal? {
        let terms = settings.terms
        if !terms.on || tunnelled { return .off }
        if !settings.allows(terms.people,person) { return .people }
        if let until = terms.until, until < Date() { return .late }
        if terms.quota > 0, loans.given() >= terms.quota { return .spent }
        if !energy.charging, energy.level < terms.battery || energy.saving { return .battery }
        return nil
    }
    private func apply() { Task { await push() } }
    private func push() async {
        let rest = resting != nil
        var policy = MeshPolicy()
        policy.name = String(name.prefix(32)); policy.sight = settings.sight; policy.room = settings.room
        policy.relay = settings.relay && !rest; policy.store = policy.relay ? settings.store : 0; policy.pace = settings.relayPace
        policy.share = settings.share && !rest; policy.mind = closed == nil ? String((loans.model() ?? "").prefix(80)) : ""
        var terms = settings.terms; terms.on = terms.on && running && shutAll == nil
        await exit.set(terms) { [weak self] bytes in Task { @MainActor in self?.loans.give(bytes) } }
        sign = await exit.sign(battery:energy.charging ? 1 : energy.level,warm:energy.hot); guests = await exit.count
        policy.exit = sign; policy.chains = chain.shown
        bit.turn(running && settings.bitchat && settings.bluetooth,name:String(name.prefix(32)),relay:policy.relay,radio:!loans.home)
        await node.set(policy)
        await node.set(known:people.values.reduce(into:[:]) { if $1.trusted, let secret = $1.secret { $0[$1.id] = secret } },blocked:Set(people.values.filter { $0.trust == .blocked }.map(\.id)))
        await depot.set(.init(share:policy.share,pace:settings.sharePace))
    }

    /// A reason that holds for everyone.
    private var shutAll:NetFrame.Refusal? { let why = shut(nil); return why == .people && settings.terms.people != .nobody ? nil : why }

    // MARK: What arrives

    private func take(_ event:MeshNode.Event) async {
        switch event {
        case .map(let new): await draw(new)
        case .flow(let flow):
            switch flow.sort { case .mine: moved.mine += Int64(flow.bytes); case .toMe: moved.in += Int64(flow.bytes); case .relayed: moved.relayed += Int64(flow.bytes) }
            onFlow(flow)
        case .room(let inner,let id,_): hear(inner,id)
        case .letter(let inner,_,let address):
            // The tunnel of this very device looks for a way out too, and must not find it here.
            guard inner.card.key != keys.me.name else { return }
            if inner.body.first == NetFrame.mark {
                guard settings.terms.on else { return }
                let person = people[inner.card.id]; if person?.trust == .blocked { return }
                await exit.take(NetFrame.read(inner.body),from:address,why:shut(person)); return
            }
            guard let letter = MeshCode.open(MeshLetter.self,inner.body) else { return }
            let known = meet(inner.card,address,letter.box)
            guard known.trust != .blocked else { return }
            switch letter.word {
            case .share(let word):
                if case .offers(let offers) = word { if map.nodes[address] != nil { shelves[address] = Array(offers.prefix(200)) } }
                else { await depot.take(word,from:address,trusted:settings.allows(settings.shareTo,known)) }
            case .mind(let word): switch word { case .ask,.stop: host.take(word,from:address,allowed:settings.allows(settings.mind,known)); default: asker.take(word,from:address) }
            case .touch(let word): onTouch(word,inner.card,address)
            case .station(let word): onStation(word,known,address)
            case .chain(let word): await chain.take(word,from:address,known.id,key:inner.card.key,known:known.trusted)
            default: hear(letter.word,known)
            }
        }
    }
    private func draw(_ now:MeshMap) async {
        // The tunnel of this device is a node of its own with the same card. It is not somebody else.
        var new = now; new.nodes = now.nodes.filter { ($0.value.card?.id ?? $0.value.known) != me }
        let old = map
        map = new
        var changed = false
        for node in new.nodes.values {
            guard let id = node.card?.id ?? node.known, var person = people[id] else { continue }
            let back = old.nodes[person.address]?.steps == nil
            if person.address != node.id || person.box != node.box { person.address = node.id; person.box = node.box; changed = true }
            if let name = node.card?.name, person.name != name { person.name = name; changed = true }
            if person.seen.map({ Date().timeIntervalSince($0) > 60 }) ?? true { person.seen = Date(); changed = true }
            people[id] = person
            if person.trusted, person.secret == nil, back { greet(person) }
            if node.steps != nil, back { again(id); for chat in chats.values where chat.circle?.has(id) == true { again(chat.id) } }
        }
        if changed { archive.keep(Array(people.values)) }
        shelves = shelves.filter { new.nodes[$0.key]?.gives.share == true }
        greeted.formIntersection(new.nodes.keys)
        let givers = new.nodes.values.filter { $0.gives.share && $0.steps != nil }.map(\.id)
        await depot.set(near:Set(givers + (new.nodes.values.filter { node in (node.card?.id ?? node.known).map { people[$0]?.trusted == true } == true && node.steps != nil }.map(\.id))))
        for giver in givers where greeted.insert(giver).inserted { _ = await pass(.share(.shelf),giver) }
        chain.set(near:new)
        await exit.lost { new.nodes[$0]?.steps != nil }
        asker.lost { new.nodes[$0]?.steps == nil }
    }
    func refresh() async { for node in map.nodes.values where node.gives.share && node.steps != nil { _ = await pass(.share(.shelf),node.id) } }
    /// Writes down who sent something. Someone new stays a stranger until the person here says otherwise.
    @discardableResult private func meet(_ card:MeshCard,_ address:MeshAddress,_ box:Data) -> MeshPerson {
        var person = people[card.id] ?? MeshPerson(id:card.id,key:card.key,name:"")
        let old = person
        person.name = String(card.name.prefix(32)); person.address = address
        if let box = map.nodes[address]?.box ?? (box.count == MeshPassport.box ? box : nil) { person.box = box }
        if person != old, people[card.id] != nil || chats[card.id] != nil { people[card.id] = person; archive.keep(Array(people.values)) }
        return person
    }
    private func save(_ person:MeshPerson) { people[person.id] = person; archive.keep(Array(people.values)); apply() }
    /// The seconds a stranger may use up.
    func calm(_ id:MeshPersonID) -> Bool {
        let now = Date(); strangers[id] = (strangers[id] ?? []).filter { now.timeIntervalSince($0) < 3600 } + [now]
        return strangers[id]!.count <= 5
    }
    private func hear(_ word:MeshWord,_ person:MeshPerson) {
        switch word {
        case .greet(let half,let answer):
            guard half.count == 32, person.trusted else { return }
            var person = person; person.theirs = half
            if person.mine.isEmpty { person.mine = MeshCode.random(32) }
            save(person)
            if !answer { tell(.greet(half:person.mine,answer:true),person) }
        case .note(let note): hear(note,person)
        case .got(let ids): mark(ids,person.id) { $0.delivered.insert(person.id) }
        case .read(let ids): mark(ids,person.id) { $0.delivered.insert(person.id); $0.read.insert(person.id) }
        case .circle(let circle):
            guard circle.members.count <= MeshCircle.most, circle.id.count <= 64, circle.name.count <= 80, circle.dots.count <= 8 else { return }
            let old = chats[circle.id]?.circle
            // Only who made the group can change it.
            guard circle.owner == person.id, old.map({ $0.owner == person.id && $0.turn < circle.turn }) ?? true else { return }
            guard circle.has(me) else { if var chat = chats[circle.id] { chat.gone = true; put(chat) }; return }
            guard old != nil || (settings.allows(settings.receive,person) && (person.trusted || calm(person.id))) else { return }
            var chat = chats[circle.id] ?? MeshChat(id:circle.id,request:!person.trusted)
            chat.circle = circle; chat.gone = false; put(chat)
        case .left(let id): if var chat = chats[id], chat.circle?.owner == me { chat.circle!.members.removeAll { $0.card.id == person.id }; chat.circle!.dots.removeAll { $0.owner == person.id }; chat.circle!.turn += 1; put(chat); spread(chat.circle!) }
            else if var chat = chats[id] { chat.circle?.members.removeAll { $0.card.id == person.id }; put(chat) }
        default: break
        }
    }
    private func hear(_ note:MeshNote,_ person:MeshPerson) {
        guard note.id.count <= 40, note.text.count <= MeshNote.most, note.at.timeIntervalSinceNow < 900 else { return }
        let id = note.circle.isEmpty ? person.id : note.circle
        if let circle = chats[id]?.circle { guard circle.has(person.id), chats[id]?.gone == false, note.dot.map({ $0.owner == person.id && circle.dots.contains($0) }) ?? true else { return } }
        else { guard note.circle.isEmpty, note.dot == nil, settings.allows(settings.receive,person) else { return } }
        var chat = chats[id] ?? MeshChat(id:id,request:!person.trusted)
        let first = !chat.entries.contains { $0.id == note.id }
        if first {
            if chat.request { guard calm(person.id), note.piece == nil || note.piece?.data == nil else { return } }
            var entry = MeshEntry(note:note,author:person.id,name:person.name,state:.sent)
            if var piece = note.piece {
                guard piece.name.count <= 200 else { return }
                if let data = piece.data { guard data.count <= MeshPiece.inside, let file = try? archive.store(data,note.id,piece.name) else { return }; entry.file = file; piece.data = nil }
                else { guard let parcel = piece.parcel, parcel.sound, parcel.kind == .file, parcel.files.count == 1 else { return } }
                entry.note.piece = piece
            }
            if people[person.id] == nil { people[person.id] = person; archive.keep(Array(people.values)) }
            entry.seen = open == id && front
            chat.entries.append(entry); chat.entries.sort { $0.note.at < $1.note.at }
            put(chat); arrived += 1
            if !front || open != id { onWord(chat,entry) }
            // Small enough, and from someone who is known: it comes by itself.
            if !chat.request, person.trusted, resting == nil, let parcel = entry.note.piece?.parcel, parcel.bytes <= settings.grab { Task { try? await get(entry) } }
        }
        // Someone who is not known here learns nothing, not even that it arrived.
        guard !chat.request else { return }
        tell(.got([note.id]),person)
        if first, open == id, front, settings.receipts { tell(.read([note.id]),person) }
        if first, let circle = chat.circle { answer(note,circle,person.title) }
    }
    private func mark(_ ids:[String],_ from:MeshPersonID,_ edit:(inout MeshEntry)->Void) {
        let ids = Set(ids.prefix(400))
        for var chat in chats.values where chat.id == from || chat.circle?.has(from) == true {
            var hit = false
            for at in chat.entries.indices where ids.contains(chat.entries[at].id) && chat.entries[at].author == nil { edit(&chat.entries[at]); hit = true; let start = Self.packet(chat.entries[at].id,from); Task { await node.settled(start) } }
            if hit { put(chat) }
        }
    }
    private func put(_ chat:MeshChat) { chats[chat.id] = chat; archive.keep(chat) }

    // MARK: Sending

    private func pass(_ word:MeshWord,_ address:MeshAddress) async -> Bool { await node.pass(MeshCode.pack(MeshLetter(box:keys.now.open,word:word)),to:address,bulk:false) }
    private static func packet(_ id:String,_ person:MeshPersonID) -> String { MeshCode.hash(Data(id.utf8),Data(person.utf8)).prefix(10).hex + "." }
    /// To a person, wherever they are now. It waits on the way if they are not there.
    @discardableResult private func tell(_ word:MeshWord,_ person:MeshPerson,id:String? = nil,tries:Int = 0,sort:MeshPost.Class = .normal,life:Int? = nil) -> Task<MeshNode.Fate,Never> {
        let body = MeshCode.pack(MeshLetter(box:keys.now.open,word:word)), packet = id.map { Self.packet($0,person.id) + String(tries) } ?? MeshCode.random(12).hex
        return Task { [node] in person.box.count == MeshPassport.box ? (try? await node.send(body,id:packet,to:person.address,box:person.box,waits:true,bulk:body.count > 20_000,post:MeshPost(sort:sort,life:life ?? MeshPost.usual))) ?? .nowhere : .nowhere }
    }
    /// Waits on the way like every letter when the person is not there. False when nothing is known that it could be closed with.
    func station(_ word:StationWord,to id:MeshPersonID) async -> Bool { guard let person = people[id] else { return false }; return await tell(word:.station(word),person) != .nowhere }
    func station(_ word:StationWord,at address:MeshAddress) async -> Bool { await pass(.station(word),address) }
    private func tell(word:MeshWord,_ person:MeshPerson) async -> MeshNode.Fate { await tell(word,person).value }
    /// Someone who asked about a station and is not known here is written down, so that they can be answered.
    func note(_ person:MeshPerson) { if people[person.id] == nil { people[person.id] = person; archive.keep(Array(people.values)) } }
    func others(_ chat:MeshChat) -> [MeshPerson] {
        guard let circle = chat.circle else { return people[chat.id].map { [$0] } ?? [] }
        return circle.members.filter { $0.card.id != me }.compactMap { member in
            if let known = people[member.card.id] { return known.trust == .blocked ? nil : known.box.count == MeshPassport.box ? known : { var k = known; k.address = member.address; k.box = member.box; return k }() }
            var made = MeshPerson(id:member.card.id,key:member.card.key,name:member.card.name); made.address = member.address; made.box = member.box
            if let now = map.nodes.values.first(where:{ $0.card?.id == made.id }) { made.address = now.id; made.box = now.box }
            return made
        }
    }
    func say(_ text:String,piece:MeshPiece? = nil,file:URL? = nil,reply:String? = nil,in id:String,as dot:MeshDot? = nil) throws {
        guard var chat = chats[id] ?? people[id].map({ MeshChat(id:$0.id) }), !chat.gone else { throw MeshFault.unreachable }
        let note = MeshNote(id:MeshCode.random(10).hex,circle:chat.circle == nil ? "" : id,at:Date(),text:String(text.prefix(MeshNote.most)),reply:reply,piece:piece,dot:dot,life:settings.life)
        var entry = MeshEntry(note:note,seen:true)
        if let piece {
            let name = MeshArchive.name(note.id,piece.name), url = archive.files.appending(path:name)
            if let data = piece.data { try data.write(to:url,options:.atomic); entry.note.piece?.data = nil }
            else if let file, let parcel = piece.parcel { try FileManager.default.copyItem(at:file,to:url); Task { await depot.offer(parcel,[url],listed:false) } }
            entry.file = name
        }
        if chat.request { chat.request = false }
        if chat.circle == nil, var person = people[id], person.trust == .stranger { person.trust = .known; save(person); greet(person) }
        chat.entries.append(entry); put(chat)
        for person in others(chat) { send(entry,to:person,in:id) }
        if dot == nil, let circle = chat.circle { answer(note,circle,name) }
    }
    private func send(_ entry:MeshEntry,to person:MeshPerson,in id:String) {
        var note = entry.note
        if note.piece != nil, note.piece?.parcel == nil { guard let file = entry.file, let data = try? Data(contentsOf:archive.files.appending(path:file)) else { return }; note.piece?.data = data }
        let sending = tell(.note(note),person,id:note.id,tries:entry.tries,sort:entry.urgent == true ? .urgent : (note.piece?.data?.count ?? 0) > 60_000 ? .bulk : .normal,life:note.life.map { max(60,$0 - Int(Date().timeIntervalSince(note.at))) })
        Task { if await sending.value == .sent, var chat = chats[id], let at = chat.entries.firstIndex(where:{ $0.id == entry.id }) { chat.entries[at].state = .sent; put(chat) } }
    }
    /// What has not arrived goes again when there is a way.
    private func again(_ id:String) {
        guard var chat = chats[id], !chat.gone else { return }
        let there = others(chat).filter { map.next[$0.address] != nil }
        guard !there.isEmpty else { return }
        for at in chat.entries.indices.suffix(200) where chat.entries[at].author == nil && Date().timeIntervalSince(chat.entries[at].note.at) > 4 {
            let missing = there.filter { !chat.entries[at].delivered.contains($0.id) }
            guard !missing.isEmpty, chat.entries[at].tries < 200, !chat.entries[at].late else { continue }
            chat.entries[at].tries += 1; missing.forEach { send(chat.entries[at],to:$0,in:id) }
        }
        chats[id] = chat
    }
    /// Sends a message on its way again, ahead of everything else and with more carriers. Also gives one whose time was over a new one.
    func hurry(_ entry:String,in id:String) {
        guard var chat = chats[id], let at = chat.entries.firstIndex(where:{ $0.id == entry && $0.author == nil }) else { return }
        chat.entries[at].urgent = true; chat.entries[at].tries += 1; chat.entries[at].state = .waiting
        if let life = chat.entries[at].note.life { chat.entries[at].note.life = max(life,Int(Date().timeIntervalSince(chat.entries[at].note.at)) + settings.life) }
        put(chat)
        for person in others(chat) where !chat.entries[at].delivered.contains(person.id) { let old = Self.packet(entry,person.id), one = chat.entries[at]; Task { await node.settled(old); send(one,to:person,in:id) } }
    }
    /// Which message a letter in the outgoing box is. Greetings and receipts have none.
    func message(_ mail:MeshMap.Mail) -> (chat:MeshChat,entry:MeshEntry)? {
        for chat in chats.values { for entry in chat.entries.reversed() where entry.author == nil && entry.state == .waiting || entry.author == nil && entry.delivered.isEmpty { for person in others(chat) where mail.id.hasPrefix(Self.packet(entry.id,person.id)) { return (chat,entry) } } }
        return nil
    }
    /// `away` when it was answered from a notification.
    func see(_ id:String,away:Bool = false) {
        guard var chat = chats[id], chat.unread > 0, front || away else { return }
        var by:[MeshPersonID:[String]] = [:]
        for at in chat.entries.indices where !chat.entries[at].seen { chat.entries[at].seen = true; if let author = chat.entries[at].author { by[author,default:[]].append(chat.entries[at].id) } }
        put(chat); onSeen(id)
        guard settings.receipts, !chat.request else { return }
        for person in others(chat) { if let ids = by[person.id] { tell(.read(ids),person) } }
    }
    func erase(_ id:String) { guard let chat = chats.removeValue(forKey:id) else { return }; archive.drop(chat); if chat.circle != nil, !chat.gone { for person in others(chat) { tell(.left(id),person) } } }
    /// Gets a file that was too large to travel inside its message.
    func get(_ entry:MeshEntry) async throws {
        guard let parcel = entry.note.piece?.parcel else { return }
        try make(room:parcel.bytes)
        var from:[MeshAddress] = entry.author.flatMap { people[$0]?.address }.map { [$0] } ?? []
        if !entry.note.circle.isEmpty, let chat = chats[entry.note.circle] { from += others(chat).map(\.address) }
        try await depot.fetch(parcel,from:from)
    }
    private func show(_ now:[MeshDepot.Progress]) {
        for one in now where one.state == .done { finished(one.parcel) }
        getting = now
    }
    private func show(_ now:[String:[MeshAddress:Int64]]) {
        for (id,by) in now {
            var out = giving[id] ?? [:]
            for (address,bytes) in by { if let person = people.values.first(where:{ $0.address == address })?.id ?? chats.values.lazy.compactMap({ $0.circle?.members.first { $0.address == address }?.card.id }).first { out[person] = max(out[person] ?? 0,bytes) } }
            guard out != giving[id] else { continue }
            giving[id] = out
            for var chat in chats.values { for at in chat.entries.indices where chat.entries[at].author == nil && chat.entries[at].note.piece?.parcel?.id == id {
                let whole = chat.entries[at].note.piece!.bytes, done = Set(out.filter { $0.value >= whole }.keys).union(chat.entries[at].fetched ?? [])
                if !done.isEmpty, done != chat.entries[at].fetched { chat.entries[at].fetched = done; put(chat) }
            } }
        }
    }
    /// Something said between two phones that are held together.
    @discardableResult func touch(_ word:MeshTouchWord,_ address:MeshAddress) async -> Bool { await pass(.touch(word),address) }
    @discardableResult func touched(_ card:MeshCard,_ address:MeshAddress) -> MeshPersonID { add(card,address,Data(),trust:.verified).id }
    private func finished(_ parcel:MeshParcel) {
        guard parcel.kind == .file else { return }
        for var chat in chats.values { if let at = chat.entries.firstIndex(where:{ $0.file == nil && $0.note.piece?.parcel?.id == parcel.id }) {
            let entry = chat.entries[at], name = MeshArchive.name(entry.id,entry.note.piece!.name), to = archive.files.appending(path:name)
            Task { guard let from = await depot.files(parcel.id)?.first else { return }
                if from != to { try? FileManager.default.moveItem(at:from,to:to); try? FileManager.default.removeItem(at:from.deletingLastPathComponent()); await depot.offer(parcel,[to],listed:false) }
                chat = chats[chat.id] ?? chat
                if let at = chat.entries.firstIndex(where:{ $0.id == entry.id }) { chat.entries[at].file = name; put(chat); if chat.entries[at].author != nil, !front || open != chat.id { onFile(chat,chat.entries[at]) } } }
        } }
    }

    // MARK: People and groups

    var requests:[MeshChat] { chats.values.filter(\.request).sorted { $0.last > $1.last } }
    var talks:[MeshChat] { chats.values.filter { !$0.request }.sorted { $0.last > $1.last } }
    var unread:Int { chats.values.reduce(0) { $0 + $1.unread } }
    func title(_ chat:MeshChat) -> String { chat.circle?.name ?? people[chat.id]?.title ?? String(chat.id.prefix(8)) }
    func person(at node:MeshMap.Node) -> MeshPerson? { (node.card?.id ?? node.known).flatMap { people[$0] } }
    private func greet(_ person:MeshPerson) {
        var person = person
        if person.mine.isEmpty { person.mine = MeshCode.random(32); save(person) }
        tell(.greet(half:person.mine,answer:false),person)
    }
    @discardableResult func add(_ card:MeshCard,_ address:MeshAddress,_ box:Data,trust:MeshPerson.Trust = .known) -> MeshPerson {
        var person = people[card.id] ?? MeshPerson(id:card.id,key:card.key,name:card.name)
        if !box.isEmpty || person.box.isEmpty || person.address != address { person.address = address; person.box = map.nodes[address]?.box ?? box }
        // Only looking at someone changes nothing about them.
        if trust != .stranger, trust == .blocked || trust == .verified || !person.trusted { person.trust = trust }
        save(person); if person.trusted { greet(person) }
        if person.trusted, var chat = chats[card.id], chat.request { chat.request = false; put(chat); see(card.id) }
        return person
    }
    func trust(_ id:MeshPersonID,_ trust:MeshPerson.Trust) {
        guard var person = people[id] else { return }
        person.trust = trust
        if trust == .blocked { person.mine = Data(); person.theirs = Data() }
        save(person)
        if person.trusted { greet(person); if var chat = chats[id], chat.request { chat.request = false; put(chat); see(id) } }
        if trust == .blocked { shelves[person.address] = nil }
    }
    func call(_ id:MeshPersonID,_ nick:String) { if var person = people[id] { person.nick = String(nick.prefix(32)); save(person) } }
    func forget(_ id:MeshPersonID) { people[id] = nil; archive.keep(Array(people.values)); if let chat = chats.removeValue(forKey:id) { archive.drop(chat) }; apply() }
    func accept(_ id:String) { if people[id] != nil { trust(id,.known) } else if var chat = chats[id] { chat.request = false; put(chat); if let owner = chat.circle?.owner { trust(owner,.known) }; see(id) } }
    func digits(_ person:MeshPerson) -> String { MeshCard.digits(keys.me.name,person.key) }
    /// A card to scan. It holds the name, the key and where to find this device today. The address stands for the large keys, which the network brings.
    var pass:String { "veloxity://starmesh/" + MeshCode.pack(MeshPass(card:keys.card(name),address:keys.now.address)).base64EncodedString().replacing("+",with:"-").replacing("/",with:"_").replacing("=",with:"") }
    struct MeshPass:Codable { let card:MeshCard, address:MeshAddress }
    static func read(_ text:String) -> MeshPass? {
        guard let code = text.split(separator:"/").last, text.hasPrefix("veloxity://starmesh/"), text.count < 1200 else { return nil }
        let plain = code.replacing("-",with:"+").replacing("_",with:"/")
        guard let data = Data(base64Encoded:plain + String(repeating:"=",count:(4 - plain.count % 4) % 4)), let pass = MeshCode.open(MeshPass.self,data), pass.card.key.count == 32, pass.address.count == 32 else { return nil }
        return pass
    }
    /// Seen with one's own camera, so nobody can be in between.
    @discardableResult func scan(_ text:String) -> MeshPerson? { guard let pass = Self.read(text), pass.card.id != me else { return nil }; return add(pass.card,pass.address,Data(),trust:.verified) }

    /// A card that came some other way. It says who it is, not that it is true.
    func meet(_ pass:MeshPass,trust:MeshPerson.Trust = .stranger) -> MeshPersonID? { pass.card.id == me ? nil : add(pass.card,pass.address,Data(),trust:trust).id }

    func circle(_ name:String,_ ids:[MeshPersonID],dots:[MeshDot] = []) -> String {
        let mine = MeshCircle.Member(card:keys.card(self.name),address:keys.now.address,box:keys.now.open)
        let circle = MeshCircle(id:MeshCode.random(16).hex,owner:me,name:String(name.prefix(80)),members:[mine] + ids.prefix(MeshCircle.most - 1).compactMap { people[$0] }.map { .init(card:MeshCard(name:$0.name,key:$0.key),address:$0.address,box:$0.box) },dots:dots)
        put(MeshChat(id:circle.id,circle:circle)); spread(circle)
        return circle.id
    }
    func change(_ id:String,_ edit:(inout MeshCircle)->Void) {
        guard var chat = chats[id], var circle = chat.circle, circle.owner == me else { return }
        let before = others(chat); edit(&circle); circle.turn += 1
        circle.members[0] = .init(card:keys.card(name),address:keys.now.address,box:keys.now.open)
        chat.circle = circle; put(chat); spread(circle,also:before)
    }
    func member(_ id:MeshPersonID) -> MeshCircle.Member? { people[id].map { .init(card:MeshCard(name:$0.name,key:$0.key),address:$0.address,box:$0.box) } }
    private func spread(_ circle:MeshCircle,also before:[MeshPerson] = []) { guard let chat = chats[circle.id] else { return }; var done:Set<MeshPersonID> = []; for person in others(chat) + before where done.insert(person.id).inserted { tell(.circle(circle),person) } }

    // MARK: The room of everyone near

    func shout(_ text:String) async throws {
        let id = MeshCode.random(12).hex, note = MeshNote(id:id,circle:"room",at:Date(),text:String(text.prefix(1000)))
        try await node.shout(MeshCode.pack(note),id:id)
        room.append(MeshEntry(note:note,state:.sent,seen:true)); if room.count > 300 { room.removeFirst() }
    }
    private func hear(_ inner:MeshSeal.Inner,_ id:String) {
        guard let note = MeshCode.open(MeshNote.self,inner.body), note.id == id, note.text.count <= 1000, note.piece == nil, !room.contains(where:{ $0.id == id }), inner.card.key != keys.me.name else { return }
        let now = Date(), key = "room" + inner.card.id
        strangers[key] = (strangers[key] ?? []).filter { now.timeIntervalSince($0) < 60 } + [now]
        guard strangers[key]!.count <= 20 else { return }
        room.append(MeshEntry(note:note,author:inner.card.id,name:people[inner.card.id]?.title ?? String(inner.card.name.prefix(32)),state:.sent)); if room.count > 300 { room.removeFirst() }
    }

    // MARK: Dot

    private(set) var thinking:Set<String> = []
    /// A Dot answers on the device of its owner when somebody says its name or replies to it.
    private func answer(_ note:MeshNote,_ circle:MeshCircle,_ from:String) {
        guard front, note.dot == nil, resting == nil, let chat = chats[circle.id] else { return }
        let meant = note.reply.flatMap { id in chat.entries.first { $0.id == id }?.note.dot }
        guard let dot = circle.dots.first(where:{ $0.owner == me && ($0 == meant || note.text.localizedCaseInsensitiveContains("@" + $0.name)) }), !thinking.contains(circle.id) else { return }
        dotTurns = dotTurns.filter { Date().timeIntervalSince($0) < 3600 }
        guard dotTurns.count < 60 else { return }
        dotTurns.append(Date()); thinking.insert(circle.id)
        let lines = chat.entries.suffix(16).filter { !$0.note.text.isEmpty }.map { (name:$0.note.dot?.name ?? ($0.author == nil ? name : people[$0.author!]?.title ?? $0.name),text:$0.note.text) }
        Task {
            defer { thinking.remove(circle.id) }
            guard let text = try? await loans.dot(dot,lines), !text.isEmpty, chats[circle.id]?.circle?.dots.contains(dot) == true else { return }
            try? say(text,reply:note.id,in:circle.id,as:dot)
        }
    }

    // MARK: Using the model of someone else

    /// Nodes that answer questions now.
    var minds:[MeshMap.Node] { map.nodes.values.filter { !$0.gives.mind.isEmpty && $0.steps != nil }.sorted { ($0.steps!,$0.id) < ($1.steps!,$1.id) } }
    func ask(_ address:MeshAddress,rules:String,turns:[MeshMindWord.Turn],limit:Int = 512,update:@escaping @MainActor (String,Int?)->Void) async throws -> MeshMindAnswer {
        guard running, map.nodes[address]?.steps != nil else { throw MeshMindWord.Refusal.gone }
        return try await asker.ask(address,rules:rules,turns:turns,limit:limit,update:update)
    }

    // MARK: Things

    /// What is on the shelves around, one line for the same thing however many have it.
    var around:[(offer:MeshOffer,from:[MeshAddress])] {
        var all:[String:(MeshOffer,[MeshAddress])] = [:]
        for (address,offers) in shelves { for offer in offers { var line = all[offer.id] ?? (offer,[]); line.1.append(address); if offer.part > line.0.part { line.0 = offer }; all[offer.id] = line } }
        return all.values.map { ($0.0,$0.1) }.sorted { ($1.1.count,$0.0.title) < ($0.1.count,$1.0.title) }
    }
    private func make(room bytes:Int64) throws { guard bytes < loans.room() - 500_000_000 else { throw MeshFault.full } }
    func take(_ offer:MeshOffer,from:[MeshAddress]) async throws {
        guard MeshLicense.free(offer.license), offer.kind != .file else { throw MeshFault.refused }
        try make(room:offer.bytes)
        guard offer.bytes + getting.reduce(0,{ $0 + $1.parcel.bytes }) <= settings.space else { throw MeshFault.full }
        for address in from { if let parcel = await depot.outline(offer.id,from:address), parcel.id == offer.id, MeshLicense.free(parcel.license) { try await depot.fetch(parcel,from:from); return } }
        throw MeshFault.unreachable
    }
}
