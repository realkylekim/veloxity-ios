import CryptoKit
import Foundation
import Observation

/// One station while there is a line to it. Every number here was said by the station or measured on the line.
@MainActor @Observable final class StationLive:Identifiable {
    /// What moved between two looks at the station, and how long an answer took.
    struct Sample:Sendable, Identifiable { let at:Date, into:Double, out:Double, delay:Double, rssi:Int?; var id:Date { at } }
    struct Work:Sendable, Equatable { enum What:Sendable { case firmware, file, fetch }; let what:What, name:String; var done:Double, rate:Double }
    let card:StationCard, line:StationLine, reach:StationReach
    nonisolated var id:String { card.id }
    private(set) var info:StationInfo
    private(set) var role:StationRole
    private(set) var waits:Bool
    private(set) var status:StationStatus?
    private(set) var config:StationConfig?
    private(set) var slots:StationSlots?
    private(set) var people:[StationPerson] = []
    private(set) var askers:[StationAsker] = []
    private(set) var files:[StationFile] = []
    private(set) var samples:[Sample] = []
    private(set) var rssi:Int?
    private(set) var work:Work?
    private(set) var filed = false
    /// Letters that this device took from the station or left there since the line is open.
    private(set) var left = 0
    private(set) var brought = 0
    /// Bytes that moved over this line, for the light on it.
    private(set) var pulse = 0
    @ObservationIgnored private var before:(Date,StationStatus)?
    @ObservationIgnored private var mailing = false
    @ObservationIgnored private var refused:Set<Data> = []

    init(_ line:StationLine,_ card:StationCard,_ info:StationInfo,_ role:StationRole,_ waits:Bool) { self.line = line; self.card = card; self.info = info; self.role = role; self.waits = waits; reach = line.pipe.reach }

    func look() async throws { info = StationInfo(try await line.call(.info)); role = info.role; if role != .guest { waits = false } }
    func claimed() { role = .owner }
    func asked() { waits = true }
    /// How the station is now.
    func measure() async throws {
        rssi = await line.pipe.signal()
        guard role != .guest else { try await look(); pulse = await line.moved; return }
        let new = StationStatus(try await line.call(.status)), now = Date(), delay = await line.delay
        if let old = before, new.up >= old.1.up, new.into >= old.1.into, new.out >= old.1.out { let t = max(0.2,now.timeIntervalSince(old.0)); samples.append(.init(at:now,into:Double(new.into - old.1.into) / t,out:Double(new.out - old.1.out) / t,delay:delay,rssi:rssi)); if samples.count > 90 { samples.removeFirst() } }
        before = (now,new); status = new; pulse = await line.moved
    }
    func readPeople() async throws {
        var all:[StationPerson] = [], from = 0
        while true {
            let back = try await line.call(.people,.init(from)), some = back[1].rows(5).map { StationPerson(id:$0[0].blob,key:$0[1].blob,role:.init(rawValue:$0[2].int) ?? .member,name:$0[3].string,since:Double($0[4].int)) }
            if from == 0 { askers = back[2].rows(4).map { StationAsker(id:$0[0].blob,name:$0[1].string,note:$0[2].string,ago:Double($0[3].int)) } }
            all += some; from += some.count
            if some.isEmpty || from >= back[0].int { break }
        }
        people = all
    }
    enum Change:Int { case admit = 1, remove, owner, member }
    func change(_ id:Data,_ what:Change) async throws { try await line.call(.person,.bytes(id),.init(what.rawValue)); try await readPeople() }
    /// Someone who asked through StarMesh.
    func admit(_ key:Data,_ name:String) async throws { do { try await line.call(.person,.bytes(Data(SHA256.hash(data:key)).prefix(8)),.init(5),.bytes(key),.text(StationLine.short(name,32))) } catch StationFault.said(.have) {}; try await readPeople() }
    func readConfig() async throws { config = StationConfig(try await line.call(.config)) }
    func configure(_ new:StationConfig) async throws {
        guard let old = config, new != old else { return }
        try await line.call(.configure,new.changes(from:old)); try await readConfig(); try await look()
    }

    // MARK: The library

    func readFiles() async throws {
        var all:[StationFile] = [], from = 0
        while true {
            let back = try await line.call(.shelfList,.init(from))
            all += back[2].rows(8).map { StationFile(id:$0[0].blob,name:$0[1].string,title:$0[2].string,kind:$0[3].string,size:Int64($0[4].int),sha:$0[5].blob,flags:$0[6].int,mine:$0[7].on) }
            let next = back[1].int; if next <= from || next >= back[0].int { break }; from = next
        }
        files = all.sorted { ($0.title.isEmpty ? $0.name : $0.title).localizedStandardCompare($1.title.isEmpty ? $1.name : $1.title) == .orderedAscending }; filed = true
    }
    /// A name that a small file system can hold; the title keeps the words as they were.
    static func plain(_ name:String) -> String { let ok = name.map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "_" }, all = String(ok), end = (all as NSString).pathExtension.prefix(8); return all.utf8.count <= 48 ? all : String(all.prefix(38)) + (end.isEmpty ? "" : "." + end) }
    func put(_ url:URL,open:Bool,shared:Bool) async throws {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try await Task.detached { try Data(contentsOf:url,options:.mappedIfSafe) }.value; guard !data.isEmpty else { throw StationFault.said(.bad) }
        let sha = Data(SHA256.hash(data:data)), id = sha.prefix(8), title = StationLine.short(url.deletingPathExtension().lastPathComponent,96)
        try await run(.file,title,data.count) { at in
            let part = StationValue.bytes(Data(data[at..<min(data.count,at + StationLine.piece - 400)]))
            let head:[StationValue] = [.bytes(id),.init(data.count),.init(at),part]
            try await self.line.call(.shelfPut,at == 0 ? head + [.text(Self.plain(url.lastPathComponent)),.text(title),.text(url.pathExtension.lowercased().prefix(16).description),.bytes(sha),.init((open ? 1 : 0) | (shared ? 2 : 0))] : head)
            return min(data.count,at + StationLine.piece - 400)
        }
        try await readFiles()
    }
    /// Brings a file here and checks that it is what the list says.
    func get(_ file:StationFile) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path:"Station-" + file.id.hex); try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let to = folder.appending(path:file.name.replacing("/",with:"_")); FileManager.default.createFile(atPath:to.path,contents:nil); let out = try FileHandle(forWritingTo:to); defer { try? out.close() }
        var sum = SHA256()
        try await run(.fetch,file.title.isEmpty ? file.name : file.title,Int(file.size)) { at in
            let part = try await self.line.call(.shelfGet,.bytes(file.id),.init(at))[1].blob; guard !part.isEmpty else { throw StationFault.said(.broken) }
            sum.update(data:part); try out.write(contentsOf:part); return at + part.count
        }
        guard Data(sum.finalize()) == file.sha else { try? FileManager.default.removeItem(at:to); throw StationFault.said(.broken) }
        return to
    }
    func drop(_ file:StationFile) async throws { try await line.call(.shelfDrop,.bytes(file.id)); try await readFiles() }
    func mark(_ file:StationFile,open:Bool,shared:Bool) async throws { try await line.call(.shelfFlag,.bytes(file.id),.init((open ? 1 : 0) | (shared ? 2 : 0))); try await readFiles() }

    private func run(_ what:Work.What,_ name:String,_ total:Int,_ step:(Int) async throws -> Int) async throws {
        guard work == nil else { throw StationFault.said(.busy) }
        work = Work(what:what,name:name,done:0,rate:0); defer { work = nil }
        var at = 0; let start = ContinuousClock.now
        while at < total { try Task.checkCancellation(); at = try await step(at); let t = (ContinuousClock.now - start) / .seconds(1); work?.done = Double(at) / Double(total); if t > 0.5 { work?.rate = Double(at) / t } }
    }

    // MARK: Firmware

    func readSlots() async throws { slots = StationSlots(try await line.call(.fwState)) }
    /// The station writes it into the place that is not in use, checks it as a whole, and only then starts it. When it does
    /// not come up, the board goes back to what it runs now.
    func install(_ firmware:StationFirmware) async throws {
        guard firmware.chip == info.chip else { throw StationFault.said(.unable) }
        try await line.call(.fwBegin,.bytes(firmware.manifest),firmware.sign.map { .bytes($0) } ?? .none)
        try await run(.firmware,firmware.version,firmware.app.count) { at in
            let end = min(firmware.app.count,at + StationLine.piece); try await self.line.call(.fwData,.init(at),.bytes(Data(firmware.app[at..<end]))); return end
        }
        try await line.call(.fwEnd)
    }
    func goBack() async throws { try await line.call(.fwBack) }
    func restart() async throws { try await line.call(.restart) }
    func erase() async throws { try await line.call(.reset,.text("erase")) }
    func blink() async throws { try await line.call(.blink) }
    func backup() async throws -> Data { try await line.call(.backup).data }
    func restore(_ data:Data) async throws { try await line.call(.restore,.bytes(data)); try await readConfig(); try await look() }
    func clock() async throws { try await line.call(.clock,.init(Int(Date().timeIntervalSince1970 * 1000))) }

    // MARK: Letters

    /// Leaves letters here that wait for someone, and takes along what lies here for this device and for those it meets.
    /// Neither the station nor this device can read those of others.
    func mail(_ node:MeshNode) async throws {
        guard !mailing, role != .guest || info.services.contains(.guestMail), info.services.contains(.mail) else { return }
        mailing = true; defer { mailing = false }
        struct Lies { let key:Data, id:Data, to:Data, sort:Int, bytes:Int }
        var here:[Lies] = [], from = 0
        while true {
            let back = try await line.call(.mailList,.init(from)), some = back[1].rows(6)
            here += some.map { Lies(key:$0[0].blob,id:$0[1].blob,to:$0[2].blob,sort:$0[3].int,bytes:$0[4].int) }; from += some.count
            if some.isEmpty || from >= back[0].int { break }
        }
        // What the station knows to have arrived, and what is known here.
        await node.settle(try await line.call(.mailKeys).rows(2).map { BundleKey(id:$0[0].blob,key:$0[1].blob) })
        var wants:[(Lies,MeshNode.Want)] = []; for one in here { let want = await node.wants(one.key,one.id,one.to); if want != .no { wants.append((one,want)) } }
        var room = 6_000_000
        for (one,want) in wants.sorted(by:{ ($0.1.rawValue,$0.0.sort,$1.0.bytes) > ($1.1.rawValue,$1.0.sort,$0.0.bytes) }) {
            if want == .carry { guard room > one.bytes else { continue }; room -= one.bytes }
            var data = Data(), lain = 0.0
            do { repeat { let back = try await line.call(.mailGet,.bytes(one.key),.init(data.count)); lain = Double(back[1].int); guard !back[2].blob.isEmpty else { break }; data += back[2].blob } while data.count < one.bytes } catch StationFault.said { continue }
            guard data.count == one.bytes else { continue }
            await node.bring(data,lain:lain,station:"station " + id); brought += 1
        }
        let proofs = await node.proofs(Set(here.map(\.id)))
        for at in stride(from:0,to:proofs.count,by:100) { try await line.call(.mailGone,.list(proofs[at..<min(proofs.count,at + 100)].flatMap { [.bytes($0.id),.bytes($0.key)] })) }
        let there = Set(here.map(\.key))
        for one in await node.loads() where !there.contains(one.key) && !refused.contains(one.key) {
            guard let (data,copies) = await node.load(one.key) else { continue }
            do {
                var at = 0
                while at < data.count {
                    let end = min(data.count,at + StationLine.piece), head:[StationValue] = [.bytes(one.key),.init(data.count),.init(at),.bytes(Data(data[at..<end]))]
                    try await line.call(.mailPut,at == 0 ? head + [.bytes(one.id),.bytes(one.to),.init(one.sort),.init(one.life),.bytes(one.lock)] : head); at = end
                }
                await node.took(one.key,copies); left += 1
            } catch StationFault.said(let why) { refused.insert(one.key); if why == .have { refused.remove(one.key); await node.took(one.key,copies) } else if why == .denied || why == .unable { return } }
        }
        if refused.count > 500 { refused = [] }
    }
}
