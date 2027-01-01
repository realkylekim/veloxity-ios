import CryptoKit
import Foundation
import Observation

/// The stations around: which there are, which this device knows, and what is agreed with their owners. It asks no server
/// for anything.
@MainActor @Observable final class StationHub {
    /// A station that calls out nearby. Until there was a line to it, its name is only what it says.
    struct Found:Identifiable, Equatable { let id:UUID; var name:String, rssi:Int, seen:Date, card:StationCard?, info:StationInfo?, tried:Date? }
    /// Someone wants to join a station that is run from here.
    struct Ask:Codable, Identifiable, Equatable { let ask:StationAsk, person:MeshPersonID, name:String, at:Date; var id:String { ask.id } }
    enum Asked:String, Codable { case waiting, yes, no }
    private struct Pending:Codable { let id:String, owner:MeshPersonID }
    private struct Book:Codable {
        var stations:[Station] = [], passes:[StationPass] = [], asks:[Ask] = [], asked:[String:Asked] = [:], grants:[String:[StationAsk]] = [:]
        // Optional for books written before requests and one-use invitations were tracked.
        var pending:[String:Pending]?, retired:[String:Date]?, tokens:[Data:Date]?
    }
    private var book:Book { didSet { save() } }
    var stations:[Station] { book.stations }
    var passes:[StationPass] { book.passes }
    var asks:[Ask] { book.asks }
    /// People whom the owner let in while the station was out of reach. It learns of them at the next meeting.
    var grants:[String:[StationAsk]] { book.grants }
    private(set) var found:[UUID:Found] = [:]
    /// Stations whose owners told of them through StarMesh.
    private(set) var told:[String:StationCard] = [:]
    private(set) var lives:[String:StationLive] = [:]
    private(set) var radioOn:Bool?
    private(set) var running = false
    /// The station on screen is asked more often.
    var open:String? { didSet { if open != oldValue, let open { Task { await tend(open) } } } }
    @ObservationIgnored let mesh:MeshHub
    @ObservationIgnored private let vault:any MeshVault
    @ObservationIgnored private let file:URL
    @ObservationIgnored private let folder:URL
    /// Where a station answers on its own Wi-Fi. Tests have theirs on this machine.
    @ObservationIgnored private let door:(host:String,port:UInt16,here:Bool)
    @ObservationIgnored private var radio:StationRadio?
    @ObservationIgnored private var clock:Task<Void,Never>?
    @ObservationIgnored private var busy:Set<String> = []
    /// Keep discovery ephemeral until the user actually asks the owner to join.
    @ObservationIgnored private var nearbyOwners:[MeshPersonID:MeshPerson] = [:]
    @ObservationIgnored private var due:[String:(measure:Date,mail:Date)] = [:]
    @ObservationIgnored private var doorNext = Date.distantPast
    @ObservationIgnored let me:P256.Signing.PrivateKey

    private static func prepareFolder(_ folder:URL) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
    }

    init(_ mesh:MeshHub,vault:any MeshVault,home:URL,door:(String,UInt16)? = nil) {
        self.mesh = mesh; self.vault = vault; self.door = (door?.0 ?? StationWire.host,door?.1 ?? StationWire.port,door != nil)
        folder = home.appending(path:"Stations"); file = folder.appending(path:"book")
        try? Self.prepareFolder(folder)
        book = (try? Data(contentsOf:file)).flatMap { MeshCode.open(Book.self,$0) } ?? Book()
        if let raw = vault.read("station me"), let key = try? P256.Signing.PrivateKey(rawRepresentation:raw) { me = key } else { me = .init(); vault.write("station me",me.rawRepresentation) }
        for pass in book.passes where pass.invite.sim && (pass.mine || !pass.live || pass.marks[StationStep.installed.rawValue] != nil) {
            vault.write(secret(pass.id),nil)
        }
        mesh.onRun = { [weak self] on in self?.turn(on) }
        mesh.onStation = { [weak self] word,person,address in self?.hear(word,person,address) }
        if mesh.running { turn(true) }
    }
    private func save() { try? MeshCode.pack(book).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) }
    func station(_ id:String) -> Station? { book.stations.first { $0.id == id } }
    private func edit(_ id:String,_ change:(inout Station)->Void) { if let at = book.stations.firstIndex(where:{ $0.id == id }) { var one = book.stations[at]; change(&one); if one != book.stations[at] { book.stations[at] = one } } }
    var myName:String { StationLine.short(mesh.name,32) }

    // MARK: On and off

    private func turn(_ on:Bool) {
        guard on != running else { return }
        running = on; clock?.cancel()
        guard on else { radio?.stop(); radio = nil; for live in lives.values { Task { await live.line.close() } }; lives = [:]; found = [:]; told = [:]; nearbyOwners = [:]; due = [:]; radioOn = nil; return }
        if !door.here {
            radio = StationRadio(found:{ [weak self] id,name,rssi in Task { @MainActor in self?.heard(id,name,rssi) } },changed:{ [weak self] on in Task { @MainActor in self?.radioOn = on } })
            if mesh.settings.bluetooth { radio?.start() }
        }
        clock = Task { [weak self] in while !Task.isCancelled { await self?.beat(); try? await Task.sleep(for:.seconds(2)) } }
    }
    private func beat() async {
        let now = Date()
        for (id,one) in found where now.timeIntervalSince(one.seen) > 40 && !lives.values.contains(where:{ station($0.id)?.blue == id }) { found[id] = nil }
        if Int(now.timeIntervalSince1970) % 16 < 2 { radio?.again() }
        // On the Wi-Fi of a station there is one at the door. That line is faster than Bluetooth and takes its place.
        if now > doorNext, door.here || StationWire.near, !lives.values.contains(where:{ $0.reach == .wifi }) { doorNext = now + 8; Task { await knock() } }
        for one in found.values where one.card == nil && one.tried == nil { found[one.id]?.tried = now; Task { await meet(one.id) } }
        for one in book.stations where lives[one.id] == nil && one.role != .guest { if let blue = one.blue, found[blue] != nil { Task { await call(one.id,blue) } } }
        for id in lives.keys where !busy.contains(id) { Task { await tend(id) } }
    }
    private func heard(_ id:UUID,_ name:String,_ rssi:Int) {
        var one = found[id] ?? Found(id:id,name:name,rssi:rssi,seen:Date(),card:nil,info:nil,tried:nil); one.name = name.isEmpty ? one.name : name; one.seen = Date()
        // A single reading jumps. The mean of the last few says how near it is.
        if rssi < 0 { one.rssi = found[id] == nil ? rssi : (one.rssi * 2 + rssi) / 3 }
        found[id] = one
    }

    // MARK: Lines

    private func link(_ pipe:any StationPipe,_ known:Data?) async throws -> StationLive {
        let line = StationLine(pipe)
        do {
            try await line.open(known); let (_,waits) = try await line.enter(me), info = StationInfo(try await line.call(.info)), key = await line.key
            var card = StationCard(key:key,name:info.name,owner:info.owner); card.by = told[card.id]?.by ?? station(card.id)?.card.by
            return StationLive(line,card,info,info.role,waits)
        } catch { await line.close(); throw error }
    }
    private func keep(_ live:StationLive,_ blue:UUID?) {
        if let old = lives[live.id], old !== live { Task { await old.line.close() } }
        lives[live.id] = live; due[live.id] = nil
        edit(live.id) { $0.role = live.role; $0.seen = Date(); $0.card.name = live.info.name; $0.card.owner = live.info.owner; $0.chip = live.info.chip; $0.version = live.info.version; if let blue { $0.blue = blue } }
        if live.role != .guest, station(live.id) == nil { add(live,blue) }
        if live.role != .guest, book.asked[live.id] != nil { book.asked[live.id] = nil; book.pending?[live.id] = nil }
    }
    private func add(_ live:StationLive,_ blue:UUID? = nil) { guard station(live.id) == nil else { return }; var one = Station(card:live.card,role:live.role); one.seen = Date(); one.blue = blue ?? found.values.first { $0.card?.id == live.id }?.id; one.chip = live.info.chip; one.version = live.info.version; one.vouch = live.card.by; book.stations.append(one) }
    /// A first word with a station nobody here knows: who it is and whom it belongs to.
    private func meet(_ id:UUID) async {
        guard let radio, let known = found[id] else { return }
        let old = book.stations.first { $0.blue == id }
        guard let live = try? await link(try await radio.connect(id),nil) else { return }
        found[id]?.card = live.card; found[id]?.info = live.info
        // The same radio with another key is another station, whatever it calls itself.
        if let old, old.id != live.id { edit(old.id) { $0.blue = nil } }
        if station(live.id) != nil || open == live.id { if lives[live.id] == nil { keep(live,id) } else { await live.line.close() } } else { await live.line.close() }
        _ = known
    }
    private func call(_ id:String,_ blue:UUID) async {
        guard busy.insert("call " + id).inserted, let radio, let card = station(id)?.card else { return }
        defer { busy.remove("call " + id) }
        guard lives[id] == nil, let live = try? await link(try await radio.connect(blue),card.key) else { return }
        if lives[id] == nil { keep(live,blue) } else { await live.line.close() }
    }
    private func knock() async {
        guard busy.insert("door").inserted else { return }; defer { busy.remove("door") }
        let wire = StationWire(door.host,door.port,over:door.here ? nil : .wifi)
        guard (try? await wire.start()) != nil, let live = try? await link(wire,nil) else { return }
        keep(live,nil)
    }
    /// Opens a line to a station that is near, for as long as its page is open.
    func reach(_ id:String) async {
        guard lives[id] == nil, let blue = found.values.first(where:{ $0.card?.id == id })?.id ?? station(id)?.blue, let radio, busy.insert("call " + id).inserted else { return }
        defer { busy.remove("call " + id) }
        if let live = try? await link(try await radio.connect(blue),station(id)?.card.key), lives[live.id] == nil { keep(live,blue) }
    }
    func leave(_ id:String) { if open == id { open = nil }; if station(id)?.role ?? .guest == .guest, let live = lives.removeValue(forKey:id) { Task { await live.line.close() } } }
    private func lost(_ id:String,_ live:StationLive) { if lives[id] === live { lives[id] = nil }; Task { await live.line.close() } }

    /// What a line is used for while it is open.
    private func tend(_ id:String) async {
        guard let live = lives[id], live.work == nil, busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        let now = Date(), first = due[id] == nil; var next = due[id] ?? (.distantPast,.distantPast)
        do {
            if await live.line.closed { throw StationFault.closed }
            if first, live.role != .guest { try await live.clock() }
            if first, live.role == .owner { for one in book.grants[id] ?? [] { try await live.admit(one.key,one.name) }; book.grants[id] = nil; try await live.readPeople(); try await live.readConfig() }
            if now >= next.measure {
                next.measure = now + (open == id ? 2 : 20); let was = live.role; try await live.measure()
                if live.role != was || live.role != station(id)?.role { keep(live,nil) }
                if open == id, live.role == .owner { try await live.readPeople() }
                edit(id) { if $0.seen.map({ now.timeIntervalSince($0) > 30 }) ?? true { $0.seen = now }; $0.version = live.info.version }
                if live.reach == .wifi { prove(live) }
            }
            if now >= next.mail, live.role != .guest || live.info.services.contains(.guestMail) { next.mail = now + 12; try await live.mail(mesh.node) }
            due[id] = next
        } catch StationFault.said { due[id] = next } catch { lost(id,live) }
    }
    /// Something the person asked for. It goes ahead at once.
    func act(_ id:String,_ work:(StationLive) async throws -> Void) async -> String? {
        guard let live = lives[id] else { return StationFault.closed.text }
        do { try await work(live); return nil } catch let fault as StationFault { if case .said = fault {} else { lost(id,live) }; return fault.text } catch { return meshText("That did not work. Try again.") }
    }

    // MARK: Owning

    func claim(_ id:String,_ code:String,name:String) async -> String? {
        let clean = String(code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        let trouble = await act(id) { live in try await live.line.claim(clean,self.me,owner:self.myName,name:name); try await live.look(); live.claimed(); self.add(live); self.keep(live,nil) }
        if trouble != nil, lives[id] != nil { return meshText("The code is not right, or someone owns this station already.") }
        return trouble
    }
    func forget(_ id:String) { book.stations.removeAll { $0.id == id }; book.asks.removeAll { $0.ask.station == id }; book.grants[id] = nil; book.asked[id] = nil; book.pending?[id] = nil; told[id] = nil; if let live = lives.removeValue(forKey:id) { Task { await live.line.close() } } }
    func show(_ id:String,_ on:Bool) { edit(id) { $0.shown = on } }
    func trust(_ card:StationCard) -> StationTrust {
        if let one = station(card.id) { if one.role == .owner { return .mine } }
        if let by = told[card.id]?.by ?? station(card.id)?.vouch, let person = mesh.people[by], person.trusted { return person.trust == .verified ? .verified : .vouched }
        return station(card.id) == nil ? .new : .known
    }
    /// The stations of one owner hand letters and shared files to each other over the air, closed with a key that only they have.
    func join() async -> String? {
        let mine = book.stations.filter { $0.role == .owner }.compactMap { lives[$0.id] }
        let key = vault.read("station fleet") ?? { let new = MeshCode.random(32); vault.write("station fleet",new); return new }()
        let channel = mine.first?.config?.channel ?? 6
        for live in mine { if let trouble = await act(live.id,{ live in try await live.readConfig(); guard var new = live.config else { return }; new.fleet = key; new.channel = channel; new.services.insert(.air); try await live.configure(new) }) { return trouble } }
        return nil
    }
    func joined(_ live:StationLive) -> Bool { live.config.map { $0.services.contains(.air) && $0.fleet.count == 32 && $0.fleet == vault.read("station fleet") } ?? false }

    // MARK: Copies of the settings

    struct Copy:Identifiable, Equatable { let url:URL, at:Date; var id:String { url.lastPathComponent } }
    func copies(_ id:String) -> [Copy] {
        ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(id + "-") }.compactMap { url in Double(url.lastPathComponent.dropFirst(id.count + 1)).map { Copy(url:url,at:Date(timeIntervalSince1970:$0)) } }.sorted { $0.at > $1.at }
    }
    func backup(_ id:String) async -> String? {
        var data = Data()
        if let trouble = await act(id,{ data = try await $0.backup() }) { return trouble }
        guard !data.isEmpty else { return StationFault.said(.broken).text }
        do {
            // Initial directory creation is best effort. A firmware update must
            // still have a protected, writable store at the time of the copy.
            try Self.prepareFolder(folder)
            let url = folder.appending(path:id + "-" + String(format:"%.3f",Date().timeIntervalSince1970))
            try data.write(to:url,options:[.atomic,.completeFileProtection])
            for old in copies(id).dropFirst(12) { try? FileManager.default.removeItem(at:old.url) }
            return nil
        } catch CocoaError.fileWriteOutOfSpace {
            return meshText("There is not enough space.")
        } catch {
            return meshText("The station settings could not be saved on this device.")
        }
    }
    func restore(_ id:String,_ copy:Copy) async -> String? { await act(id) { try await $0.restore(Data(contentsOf:copy.url)) } }
    /// Firmware never goes in before the settings are safe.
    func install(_ id:String,_ firmware:StationFirmware) async -> String? { if let trouble = await backup(id) { return trouble }; return await act(id) { try await $0.install(firmware) } }

    // MARK: Joining, through StarMesh or at the station itself

    func asked(_ id:String) -> Asked? { lives[id]?.waits == true ? .waiting : book.asked[id] }
    func ask(_ card:StationCard,note:String,cellular:Bool = false,eid:String = "") async -> String? {
        guard !cellular || eid.isEmpty || SimChip.fine(eid) else { return meshText("This is not a valid EID. It has 32 digits.") }
        let ask = StationAsk(id:UUID().uuidString,station:card.id,key:me.publicKey.x963Representation,name:myName,note:String(note.prefix(200)),cellular:cellular,eid:cellular ? eid : "")
        // A nearby board can accept a membership request, but cannot forward an EID.
        if let by = station(card.id)?.vouch ?? card.by ?? told[card.id]?.by, mesh.people[by]?.trust != .blocked {
            if let owner = nearbyOwners[by] { mesh.note(owner) }
            if book.pending == nil { book.pending = [:] }
            book.pending?[card.id] = Pending(id:ask.id,owner:by)
            book.asked[card.id] = .waiting
            if await mesh.station(.ask(ask),to:by) { return nil }
            if book.pending?[card.id]?.id == ask.id { book.pending?[card.id] = nil; book.asked[card.id] = nil }
        }
        guard !cellular, let live = lives[card.id], live.role == .guest else { return meshText("Neither the station nor its owner can be reached now.") }
        do { try await live.line.call(.ask,.text(myName),.text(StationLine.short(note,64))); live.asked() }
        catch StationFault.said(.have) {}
        catch let fault as StationFault { return fault.text }
        catch { return StationFault.closed.text }
        book.asked[card.id] = .waiting; return nil
    }
    func answer(_ ask:Ask,_ yes:Bool) async -> String? {
        let lock = "answer " + ask.id
        guard book.asks.contains(ask), let one = station(ask.ask.station), one.role == .owner,
              mesh.people[ask.person]?.trust != .blocked, busy.insert(lock).inserted else { return meshText("That did not work. Try again.") }
        defer { busy.remove(lock) }
        if yes {
            if lives[one.id] != nil {
                if let trouble = await act(one.id,{ try await $0.admit(ask.ask.key,ask.name) }) { return trouble }
            } else if book.grants[one.id]?.contains(where:{ $0.key == ask.ask.key }) != true {
                var grant = ask.ask
                grant.eid = ""
                book.grants[one.id,default:[]].append(grant)
            }
        }
        var card = one.card; card.by = mesh.me
        guard await mesh.station(.answer(id:ask.id,yes:yes,card:card),to:ask.person) else { return meshText("The invitation could not be closed for this person. Meet them in StarMesh once.") }
        book.asks.removeAll { $0 == ask }
        retire(ask.id,from:ask.person)
        return nil
    }

    // MARK: Invitations

    private func secret(_ id:String) -> String { "station code " + id }
    private func retired(_ id:String,from person:MeshPersonID) -> Bool { (book.retired?[person + "/" + id] ?? .distantPast) > Date() }
    private func retire(_ id:String,from person:MeshPersonID) {
        let now = Date()
        var retired = (book.retired ?? [:]).filter { $0.value > now }
        if retired.count >= 4096, let first = retired.min(by:{ $0.value < $1.value }) { retired[first.key] = nil }
        retired[person + "/" + id] = now + 400 * 86_400
        book.retired = retired
    }
    private func valid(_ invite:StationInvite) -> Bool {
        let now = Date()
        guard sound(invite.card), UUID(uuidString:invite.id)?.uuidString == invite.id,
              invite.made < now + 600, invite.made < invite.until, invite.until > now,
              invite.until < now + 400 * 86_400, invite.until.timeIntervalSince(invite.made) <= 400 * 86_400 else { return false }
        switch invite.what {
        case .profile(let data,let name):
            guard name.utf8.count <= 256, data.count < 200_000, let seen = StationProfile.read(data), seen.station == invite.card.id else { return false }
            return seen.until.map { $0 > now } ?? true
        case .sim(let network,let code,let confirm,let service):
            return !network.isEmpty && network.utf8.count <= 256 && SimCode(code) != nil && SimCode.validConfirmation(confirm)
                && (service.isEmpty || SimEye.endpoint(service) != nil)
        }
    }
    func invite(_ card:StationCard,_ what:StationInvite.What,to person:MeshPersonID,days:Int,until:Date? = nil,id:String = UUID().uuidString) async -> String? {
        var card = card; card.by = mesh.me
        let now = Date()
        var end = min(until ?? .distantFuture,now + Double(days) * 86_400)
        if case .profile(let data,_) = what, let expiration = StationProfile.read(data)?.until { end = min(end,expiration) }
        let invite = StationInvite(id:id,card:card,what:what,made:now,until:end)
        guard station(card.id)?.role == .owner, valid(invite), !book.passes.contains(where:{ $0.id == id }),
              let recipient = mesh.people[person], recipient.trust != .blocked, recipient.id != mesh.me else { return meshText("Choose a person and a station first.") }
        // Publish the record before awaiting delivery so a fast receipt cannot get lost.
        book.passes.append(.init(invite:sealed(invite),person:person,name:recipient.title,mine:true))
        guard await mesh.station(.invite(invite),to:person) else {
            book.passes.removeAll { $0.id == id }
            return meshText("The invitation could not be closed for this person. Meet them in StarMesh once.")
        }
        return nil
    }
    /// Only the recipient needs a keychain entry here. The issuer keeps its own copy with the subscription.
    private func sealed(_ invite:StationInvite) -> StationInvite {
        guard case .sim(let network,_,_,let service) = invite.what else { return invite }
        return StationInvite(id:invite.id,card:invite.card,what:.sim(network:network,code:"",confirm:"",service:service),made:invite.made,until:invite.until)
    }
    func code(_ pass:StationPass) -> (code:String,confirm:String)? {
        guard let current = book.passes.first(where:{ $0.id == pass.id }), !current.mine, current.live, current.invite.sim,
              current.marks[StationStep.installed.rawValue] == nil,
              let both = vault.read(secret(pass.id)).flatMap({ MeshCode.open([String].self,$0) }), both.count == 2 else { return nil }
        return (both[0],both[1])
    }
    func revoke(_ pass:StationPass) async {
        guard let current = book.passes.first(where:{ $0.id == pass.id }), current.revoked == nil else { return }
        change(current.id) { $0.revoked = Date() }; vault.write(secret(current.id),nil)
        if current.mine { _ = await mesh.station(.revoke(invite:current.id),to:current.person) }
    }
    func remove(_ pass:StationPass) {
        guard let current = book.passes.first(where:{ $0.id == pass.id }) else { return }
        retire(current.id,from:current.person)
        vault.write(secret(current.id),nil); book.passes.removeAll { $0.id == current.id }
    }
    private func change(_ id:String,_ edit:(inout StationPass)->Void) { if let at = book.passes.firstIndex(where:{ $0.id == id }) { var one = book.passes[at]; edit(&one); if one != book.passes[at] { book.passes[at] = one } } }
    func shareUpdates(_ id:String,_ yes:Bool) {
        guard let pass = book.passes.first(where:{ $0.id == id }), pass.live, !pass.mine else { return }
        change(id) { $0.shareUpdates = yes }
        if yes {
            for step in StationStep.allCases where step != .received {
                if let mark = pass.marks[step.rawValue] { report(id,step,seen:mark.seen) }
            }
        }
    }
    private func report(_ id:String,_ step:StationStep,seen:Bool) {
        Task {
            guard let pass = book.passes.first(where:{ $0.id == id }), pass.live,
                  step == .received || pass.shareUpdates == true, mesh.people[pass.person]?.trust != .blocked else { return }
            _ = await mesh.station(.step(invite:id,step,seen:seen),to:pass.person)
        }
    }
    func step(_ id:String,_ step:StationStep,seen:Bool) {
        guard let pass = book.passes.first(where:{ $0.id == id }), !pass.mine, pass.accepts(step,seen:seen) else { return }
        change(id) { $0.marks[step.rawValue] = .init(at:Date(),seen:seen) }
        if step == .installed { vault.write(secret(id),nil) }
        if step == .received || pass.shareUpdates == true { report(id,step,seen:seen) }
    }
    /// A Wi-Fi connection to the authenticated station is evidence of reachability, never of installation itself.
    private func prove(_ live:StationLive) {
        for pass in book.passes where !pass.mine && pass.live && pass.invite.card.id == live.id
            && pass.marks[StationStep.installed.rawValue] != nil && pass.marks[StationStep.connected.rawValue] == nil {
            guard case .profile(let data,_) = pass.invite.what,
                  StationProfile.read(data)?.parts.contains(where:{ $0.kind == StationProfile.kinds[0] }) == true else { continue }
            step(pass.id,.connected,seen:true)
        }
    }

    // MARK: What is said

    func seek() async { for node in mesh.map.nodes.values where node.steps != nil { _ = await mesh.station(.look,at:node.id) } }
    private func hear(_ word:StationWord,_ person:MeshPerson,_ address:MeshAddress) {
        guard person.id != mesh.me, person.trust != .blocked else { return }
        switch word {
        case .look:
            let cards = book.stations.filter { $0.role == .owner && $0.shown }.map { var card = $0.card; card.by = mesh.me; return card }
            if !cards.isEmpty { Task { _ = await mesh.station(.here(Array(cards.prefix(12))),at:address) } }
        case .here(let cards):
            for var card in cards.prefix(12) where sound(card) && told.count < 200 {
                guard belongs(card,to:person.id), station(card.id)?.role != .owner else { continue }
                card.by = person.id; told[card.id] = card
                nearbyOwners[person.id] = person
            }
        case .ask(let ask):
            guard let one = station(ask.station), one.role == .owner, ask.key.count == 65, (try? P256.Signing.PublicKey(x963Representation:ask.key)) != nil,
                  ask.name.utf8.count <= 32, !ask.name.isEmpty, ask.note.count <= 200, ask.note.utf8.count <= 4096,
                  UUID(uuidString:ask.id)?.uuidString == ask.id, ask.eid.isEmpty || (ask.cellular && SimChip.fine(ask.eid)),
                  !retired(ask.id,from:person.id), !book.asks.contains(where:{ $0.id == ask.id }),
                  person.trusted || mesh.calm(person.id) else { return }
            book.asks.removeAll { $0.person == person.id && $0.ask.key == ask.key && $0.ask.station == ask.station }
            guard book.asks.count < 60 else { return }
            mesh.note(person)
            book.asks.append(.init(ask:ask,person:person.id,name:person.title,at:Date())); onNews(one.card.name,meshText("%@ wants to join.",person.title),ask.id)
        case .answer(let id,let yes,let card):
            guard sound(card), let pending = book.pending?[card.id], pending.id == id, pending.owner == person.id,
                  card.by == nil || card.by == person.id, book.asked[card.id] == .waiting else { return }
            book.pending?[card.id] = nil
            book.asked[card.id] = yes ? .yes : .no; onNews(card.name,yes ? meshText("You have been let in.") : meshText("The owner has declined."),card.id)
            if yes, station(card.id) == nil { var card = card; card.by = person.id; var one = Station(card:card,role:.member); one.vouch = person.id; one.blue = found.values.first { $0.card?.id == card.id }?.id; book.stations.append(one) }
        case .invite(let invite):
            guard person.trusted || station(invite.card.id)?.vouch == person.id,
                  belongs(invite.card,to:person.id), station(invite.card.id)?.role != .owner,
                  !retired(invite.id,from:person.id), !book.passes.contains(where:{ $0.id == invite.id }),
                  book.passes.filter({ !$0.mine && $0.live }).count < 200, valid(invite) else { return }
            if case .sim(_,let text,let confirm,_) = invite.what, let code = SimCode(text) {
                let token = code.token(self)
                let now = Date()
                var tokens = (book.tokens ?? [:]).filter { $0.value > now }
                guard tokens[token] == nil else { return }
                let data = MeshCode.pack([code.text,confirm])
                vault.write(secret(invite.id),data)
                guard vault.read(secret(invite.id)) == data else { return }
                tokens[token] = now + 400 * 86_400
                book.tokens = tokens
            }
            mesh.note(person); book.passes.append(.init(invite:sealed(invite),person:person.id,name:person.title,mine:false)); step(invite.id,.received,seen:true); onNews(invite.card.name,meshText("%@ has sent you an invitation.",person.title),invite.id)
        case .step(let id,let step,let seen):
            guard let pass = book.passes.first(where:{ $0.id == id }), pass.mine, pass.person == person.id, pass.accepts(step,seen:seen) else { return }
            change(id) { $0.marks[step.rawValue] = .init(at:Date(),seen:seen) }
            onStep(id,step)
        case .revoke(let id):
            guard UUID(uuidString:id)?.uuidString == id else { return }
            if let pass = book.passes.first(where:{ $0.id == id }) {
                guard !pass.mine, pass.person == person.id, pass.revoked == nil else { return }
                change(id) { $0.revoked = Date() }; vault.write(secret(id),nil)
            } else if person.trusted || book.stations.contains(where:{ $0.vouch == person.id }) {
                // Offline messages may arrive out of order.
                retire(id,from:person.id)
            }
        }
    }
    private func belongs(_ card:StationCard,to owner:MeshPersonID) -> Bool {
        guard card.by == nil || card.by == owner else { return false }
        let expected = station(card.id)?.vouch ?? book.pending?[card.id]?.owner ?? told[card.id]?.by
        return expected == nil || expected == owner
    }
    /// Something that the person should hear about when they are not looking: a title, the words, and what it is about.
    @ObservationIgnored var onNews:(String,String,String)->Void = { _,_,_ in }
    @ObservationIgnored var onStep:(String,StationStep)->Void = { _,_ in }
    private func sound(_ card:StationCard) -> Bool { card.key.count == 65 && card.name.utf8.count <= 64 && card.owner.utf8.count <= 64 && (try? P256.Signing.PublicKey(x963Representation:card.key)) != nil }
}
