import CryptoKit
import Foundation

/// What two depots say to each other.
enum MeshShareWord:Codable,Sendable {
    case shelf
    case offers([MeshOffer])
    case outline(String)
    case parcel(MeshParcel)
    /// Which pieces the sender holds. With `asks`, the other side answers with its own.
    case have(String,Data,asks:Bool)
    case get(String,Int)
    case part(String,Int,at:Int,Data)
    case no(String,Int)
}

/// Takes parcels apart and puts them together, from as many devices at once as have them.
actor MeshDepot {
    struct Limits:Sendable,Equatable { var share = false; /** Bytes in a second for others. Zero is no limit. */ var pace = 0 }
    struct Progress:Sendable,Identifiable,Equatable {
        enum State:String,Sendable { case waiting, running, checking, paused, failed, done }
        let id:String, parcel:MeshParcel
        var state:State, done:Int64, rate:Double
        /// Bytes that came from each device in this session.
        var from:[MeshAddress:Int64], problem = "", reused:Int64 = 0, bad = 0
    }
    typealias Send = @Sendable (MeshShareWord,MeshAddress,Bool) async -> Bool
    private struct Held { var parcel:MeshParcel, urls:[URL], listed:Bool }
    private struct Asked { let from:MeshAddress; var at:ContinuousClock.Instant; let began:ContinuousClock.Instant; var next = 0 }
    private struct Source { var bits:MeshBits; var window = 2; var strikes = 0.0; var bytes:Int64 = 0 }
    private struct Fetch {
        var parcel:MeshParcel, bits:MeshBits, folder:URL
        var state = Progress.State.waiting, problem = ""
        var sources:[MeshAddress:Source] = [:], asked:[Int:Asked] = [:]
        var marks:[(ContinuousClock.Instant,Int64)] = [], got:Int64 = 0, reused:Int64 = 0, bad = 0, told = 0
        var hint:[MeshAddress]
        func file(_ index:Int) -> URL { folder.appending(path:"\(index).part") }
    }
    private let home:URL
    private let send:Send
    private let accept:@Sendable (MeshParcel,[URL]) async throws -> [URL]
    private var held:[String:Held] = [:], fetches:[String:Fetch] = [:]
    private var near:Set<MeshAddress> = [], limits = Limits(), pace = MeshPace(0)
    private var serving:[MeshAddress:[(String,Int)]] = [:], busy = false
    private var outlines:[String:[CheckedContinuation<MeshParcel?,Never>]] = [:]
    private var clock:Task<Void,Never>?
    nonisolated let changes:AsyncStream<[Progress]>
    private let tell:AsyncStream<[Progress]>.Continuation
    /// How many bytes of a file from a talk the others hold by now.
    nonisolated let gifts:AsyncStream<[String:[MeshAddress:Int64]]>
    private let given:AsyncStream<[String:[MeshAddress:Int64]]>.Continuation
    private var gave:[String:[MeshAddress:Int64]] = [:], gaveNew = false
    private func note(_ id:String,_ address:MeshAddress,_ bytes:Int64,more:Bool = false) {
        guard let one = held[id], !one.listed else { return }
        let old = gave[id]?[address] ?? 0
        // What is sent may still be lost on the way. Only the other device can say that it has everything.
        let now = more ? max(old,min(one.parcel.bytes - 1,old + bytes)) : max(old,bytes); if now != old || gave[id]?[address] == nil { gave[id,default:[:]][address] = now; gaveNew = true }
    }
    static let part = 48_000

    init(_ home:URL,send:@escaping Send,accept:@escaping @Sendable (MeshParcel,[URL]) async throws -> [URL]) {
        self.home = home; self.send = send; self.accept = accept
        (changes,tell) = AsyncStream.makeStream(bufferingPolicy:.bufferingNewest(1)); (gifts,given) = AsyncStream.makeStream(bufferingPolicy:.bufferingNewest(1))
        try? FileManager.default.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        var place = home, keep = URLResourceValues(); keep.isExcludedFromBackup = true; try? place.setResourceValues(keep)
        for folder in (try? FileManager.default.contentsOfDirectory(at:home,includingPropertiesForKeys:nil)) ?? [] {
            guard let data = try? Data(contentsOf:folder.appending(path:"parcel")), let parcel = MeshCode.open(MeshParcel.self,data), parcel.sound,
                  let bits = (try? Data(contentsOf:folder.appending(path:"bits"))).flatMap({ MeshBits($0,parcel.count) }) else { continue }
            fetches[parcel.id] = Fetch(parcel:parcel,bits:bits,folder:folder,state:FileManager.default.fileExists(atPath:folder.appending(path:"paused").path) ? .paused : .waiting,hint:[])
        }
    }
    func start() { clock?.cancel(); clock = Task { [weak self] in while !Task.isCancelled { await self?.tick(); try? await Task.sleep(for:.seconds(1)) } }; report() }
    /// Everything that has arrived is on disk already. Only the asking stops.
    func stop() { clock?.cancel(); clock = nil; for id in fetches.keys { fetches[id]!.asked = [:]; fetches[id]!.sources = [:]; if fetches[id]!.state == .running { fetches[id]!.state = .waiting }; keep(id) }; serving = [:]; near = []; report() }
    func set(_ new:Limits) { if new != limits { limits = new; pace = MeshPace(new.pace) } }
    /// The devices that can be reached and share.
    func set(near now:Set<MeshAddress>) {
        let new = now.subtracting(near); near = now
        for id in fetches.keys { for gone in fetches[id]!.sources.keys where !now.contains(gone) { fetches[id]!.sources[gone] = nil; fetches[id]!.asked = fetches[id]!.asked.filter { $0.value.from != gone } } }
        guard !new.isEmpty else { return }
        Task { for id in fetches.keys where [.running,.waiting].contains(fetches[id]!.state) { for one in new { await greet(id,one) } } }
    }

    // MARK: What this device has

    func offer(_ parcel:MeshParcel,_ urls:[URL],listed:Bool = true) { held[parcel.id] = Held(parcel:parcel,urls:urls,listed:listed) }
    func withdraw(_ id:String) { held[id] = nil }
    var shelf:[MeshOffer] { held.values.filter(\.listed).map { MeshOffer($0.parcel,part:1) } + fetches.values.filter { $0.bits.many > 0 && held[$0.parcel.id] == nil && $0.parcel.kind != .file }.map { MeshOffer($0.parcel,part:Double($0.bits.many) / Double(max(1,$0.bits.count))) } }
    func parcel(_ id:String) -> MeshParcel? { held[id]?.parcel ?? fetches[id]?.parcel }
    func files(_ id:String) -> [URL]? { held[id]?.urls }
    private func bits(_ id:String) -> MeshBits? { held[id].map { MeshBits($0.parcel.count,full:true) } ?? fetches[id]?.bits }

    // MARK: Getting something

    /// Asks one device for the list of pieces.
    func outline(_ id:String,from address:MeshAddress) async -> MeshParcel? {
        if let known = parcel(id) { return known }
        guard await send(.outline(id),address,false) else { return nil }
        return await withCheckedContinuation { next in
            outlines[id,default:[]].append(next)
            Task { try? await Task.sleep(for:.seconds(25)); self.answer(id,nil) }
        }
    }
    private func answer(_ id:String,_ parcel:MeshParcel?) { outlines.removeValue(forKey:id)?.forEach { $0.resume(returning:parcel) } }
    func fetch(_ parcel:MeshParcel,from hint:[MeshAddress] = []) throws {
        guard parcel.sound else { throw MeshFault.broken }
        guard held[parcel.id] == nil else { return }
        if fetches[parcel.id] != nil { resume(parcel.id); return }
        try open(parcel,bits:MeshBits(parcel.count),hint:hint)
        reuse(parcel.id)
        begin(parcel.id)
    }
    private func open(_ parcel:MeshParcel,bits:MeshBits,hint:[MeshAddress]) throws {
        let folder = home.appending(path:parcel.id)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let made = Fetch(parcel:parcel,bits:bits,folder:folder,hint:hint)
        for (index,file) in parcel.files.enumerated() where !FileManager.default.fileExists(atPath:made.file(index).path) {
            FileManager.default.createFile(atPath:made.file(index).path,contents:nil,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
            let handle = try FileHandle(forWritingTo:made.file(index)); try handle.truncate(atOffset:UInt64(file.bytes)); try handle.close()
        }
        try MeshCode.pack(parcel).write(to:folder.appending(path:"parcel"),options:.atomic)
        fetches[parcel.id] = made
        keep(parcel.id)
    }
    private func begin(_ id:String) {
        guard var one = fetches[id] else { return }
        one.state = one.bits.full ? .checking : .running; one.problem = ""; fetches[id] = one
        try? FileManager.default.removeItem(at:one.folder.appending(path:"paused"))
        report()
        if one.bits.full { Task { await finish(id) } } else { Task { for address in near.union(one.hint) { await greet(id,address) } } }
    }
    func pause(_ id:String) {
        guard fetches[id] != nil else { return }
        fetches[id]!.state = .paused; fetches[id]!.asked = [:]
        try? Data().write(to:fetches[id]!.folder.appending(path:"paused")); keep(id); report()
    }
    func resume(_ id:String) { if fetches[id] != nil { fetches[id]!.sources = [:]; begin(id) } }
    func cancel(_ id:String) { guard let one = fetches.removeValue(forKey:id) else { return }; try? FileManager.default.removeItem(at:one.folder); report() }
    /// Pieces that are on this device already, as part of something else, are copied instead of sent.
    private func reuse(_ id:String) {
        guard var one = fetches[id] else { return }
        var wanted:[Data:[Int]] = [:]
        for piece in 0..<one.parcel.count where !one.bits[piece] { wanted[one.parcel.place(piece)!.sum,default:[]].append(piece) }
        for other in held.values where other.parcel.size == one.parcel.size {
            for piece in 0..<other.parcel.count {
                guard let from = other.parcel.place(piece), let targets = wanted[from.sum], let data = Self.read(other.urls[from.file],from.at,from.length), Data(SHA256.hash(data:data)) == from.sum else { continue }
                for target in targets { let to = one.parcel.place(target)!; if Self.write(one.file(to.file),to.at,data) { one.bits[target] = true; one.reused += Int64(data.count) } }
                wanted[from.sum] = nil
            }
        }
        fetches[id] = one; keep(id)
    }
    private func greet(_ id:String,_ address:MeshAddress) async { if let one = fetches[id] { _ = await send(.have(id,one.bits.data,asks:true),address,false) } }
    private func keep(_ id:String) { if let one = fetches[id] { try? one.bits.data.write(to:one.folder.appending(path:"bits"),options:.atomic) } }

    /// Gives every device as much to do as it can take. The rarest pieces go first, so that they do not get lost.
    private func fill(_ id:String) async {
        guard let one = fetches[id], one.state == .running else { return }
        var many:[Int:Int] = [:]
        let open = (0..<one.bits.count).filter { !one.bits[$0] }
        for piece in open { many[piece] = one.sources.values.reduce(0) { $0 + ($1.bits[piece] ? 1 : 0) } }
        let last = open.count <= 4
        var orders:[(MeshAddress,Int)] = []
        for (address,source) in one.sources.sorted(by:{ $0.value.bytes > $1.value.bytes }) {
            var room = source.window - fetches[id]!.asked.values.count { $0.from == address }
            guard room > 0 else { continue }
            for piece in open.filter({ source.bits[$0] }).shuffled().sorted(by:{ many[$0]! < many[$1]! }) {
                guard room > 0 else { break }
                if let now = fetches[id]!.asked[piece] { // At the end nobody waits for one slow device.
                    guard last, now.from != address, now.at.duration(to:.now) > .seconds(4) else { continue }
                }
                fetches[id]!.asked[piece] = Asked(from:address,at:.now,began:.now)
                orders.append((address,piece)); room -= 1
            }
        }
        for (address,piece) in orders where !(await send(.get(id,piece),address,false)) { drop(id,address) }
    }
    private func drop(_ id:String,_ address:MeshAddress) { fetches[id]?.sources[address] = nil; if let asked = fetches[id]?.asked { fetches[id]!.asked = asked.filter { $0.value.from != address } } }
    private func strike(_ id:String,_ address:MeshAddress,_ weight:Double) {
        fetches[id]?.sources[address]?.strikes += weight; fetches[id]?.sources[address]?.window = 1
        if let source = fetches[id]?.sources[address], source.strikes >= 3 { drop(id,address) }
    }
    private func tick() async {
        for id in fetches.keys {
            guard let one = fetches[id] else { continue }
            if one.state == .waiting { begin(id); continue }
            guard one.state == .running else { continue }
            for (piece,asked) in one.asked where asked.at.duration(to:.now) > .seconds(20) { fetches[id]!.asked[piece] = nil; strike(id,asked.from,0.5) }
            if one.sources.isEmpty || Int.random(in:0..<12) == 0 { for address in near where one.sources[address] == nil { await greet(id,address) } }
            await fill(id)
        }
        report()
    }

    // MARK: Words from others

    func take(_ word:MeshShareWord,from address:MeshAddress,trusted:Bool) async {
        let open = limits.share && trusted
        switch word {
        case .shelf: _ = await send(.offers(open ? Array(shelf.prefix(200)) : []),address,false)
        case .offers: break
        case .outline(let id):
            // A file from a talk is found only by who knows its name.
            guard let parcel = parcel(id), open || held[id]?.listed == false else { return }
            _ = await send(.parcel(parcel),address,false)
        case .parcel(let parcel): if outlines[parcel.id] != nil, parcel.sound { answer(parcel.id,parcel) }
        case .have(let id,let data,let asks):
            if asks, let mine = bits(id), open || held[id]?.listed == false { _ = await send(.have(id,mine.data,asks:false),address,false) }
            if let mine = held[id], !mine.listed, let bits = MeshBits(data,mine.parcel.count) { note(id,address,bits.full ? mine.parcel.bytes : min(mine.parcel.bytes - 1,Int64(bits.many) * Int64(mine.parcel.size))) }
            guard let one = fetches[id], one.state == .running, let bits = MeshBits(data,one.parcel.count), bits.many > 0 else { return }
            if one.sources[address] == nil { fetches[id]!.sources[address] = Source(bits:bits) } else { fetches[id]!.sources[address]!.bits = bits }
            await fill(id)
        case .get(let id,let piece):
            guard open || held[id]?.listed == false, bits(id)?[piece] == true, (serving[address]?.count ?? 0) < 16 else { _ = await send(.no(id,piece),address,false); return }
            serving[address,default:[]].append((id,piece)); serve()
        case .no(let id,let piece): if fetches[id]?.asked[piece]?.from == address { fetches[id]!.asked[piece] = nil; fetches[id]!.sources[address]?.bits[piece] = false; strike(id,address,0.25) }
        case .part(let id,let piece,let at,let data): await take(id,piece,at,data,address)
        }
    }
    /// One device after the other gets a piece, so that nobody is kept waiting by who asked first.
    private func serve() {
        guard !busy else { return }
        busy = true
        Task {
            var order:[MeshAddress] = []
            while true {
                if order.isEmpty { order = serving.keys.sorted() }
                guard let address = order.popLast() else { break }
                guard var line = serving[address], !line.isEmpty else { serving[address] = nil; continue }
                let (id,piece) = line.removeFirst(); serving[address] = line.isEmpty ? nil : line
                let owner = held[id]
                guard let parcel = parcel(id), let place = parcel.place(piece), let url = owner?.urls[place.file] ?? fetches[id]?.file(place.file) else { continue }
                var at = 0
                while at < place.length {
                    let many = min(Self.part,place.length - at)
                    guard let data = Self.read(url,place.at + Int64(at),many) else { _ = await send(.no(id,piece),address,false); break }
                    let wait = pace.take(many); if wait > .zero { try? await Task.sleep(for:wait) }
                    guard await send(.part(id,piece,at:at,data),address,true) else { serving[address] = nil; break }
                    at += many; note(id,address,Int64(many),more:true)
                }
            }
            busy = false
            if !serving.isEmpty { serve() }
        }
    }
    private func take(_ id:String,_ piece:Int,_ at:Int,_ data:Data,_ address:MeshAddress) async {
        guard let one = fetches[id], var asked = one.asked[piece], asked.from == address, let place = one.parcel.place(piece), at == asked.next, at + data.count <= place.length, !data.isEmpty else { return }
        guard Self.write(one.file(place.file),place.at + Int64(at),data) else { fail(id,"storage"); return }
        asked.next += data.count; asked.at = .now
        fetches[id]!.asked[piece] = asked
        fetches[id]!.got += Int64(data.count); fetches[id]!.sources[address]?.bytes += Int64(data.count)
        guard asked.next == place.length else { return }
        fetches[id]!.asked[piece] = nil
        guard let whole = Self.read(one.file(place.file),place.at,place.length), Data(SHA256.hash(data:whole)) == place.sum else {
            // It is asked for again, from someone else if there is anyone.
            fetches[id]!.bad += 1; fetches[id]!.sources[address]?.bits[piece] = false
            strike(id,address,1.5); await fill(id)
            return
        }
        fetches[id]!.bits[piece] = true
        if let source = fetches[id]!.sources[address] { fetches[id]!.sources[address]!.window = asked.began.duration(to:.now) < .milliseconds(1500) ? min(8,source.window + 1) : max(1,source.window - (asked.began.duration(to:.now) > .seconds(8) ? 1 : 0)) }
        if fetches[id]!.bits.full { fetches[id]!.state = .checking; keep(id); report(); await finish(id); return }
        fetches[id]!.told += 1
        if fetches[id]!.told % 16 == 0 { // Others who want it can take these from here.
            keep(id)
            let now = fetches[id]!; for other in now.sources.keys { _ = await send(.have(id,now.bits.data,asks:false),other,false) }
        }
        await fill(id)
    }
    private func fail(_ id:String,_ problem:String) { fetches[id]?.state = .failed; fetches[id]?.problem = problem; fetches[id]?.asked = [:]; keep(id); report() }
    /// Each file is read once more as a whole before the app gets it.
    private func finish(_ id:String) async {
        guard let one = fetches[id] else { return }
        for (index,file) in one.parcel.files.enumerated() {
            let url = one.file(index)
            let fine = await Task.detached(priority:.utility) { (try? Self.sum(url)) == file.sum }.value
            guard fine else { await mend(id); return }
        }
        do {
            // Named as they will be known, so that the app sees the right kind of file.
            let ready = one.folder.appending(path:"ready"); try? FileManager.default.removeItem(at:ready); try FileManager.default.createDirectory(at:ready,withIntermediateDirectories:true)
            let urls = try one.parcel.files.enumerated().map { index,file in let to = ready.appending(path:file.name); try FileManager.default.moveItem(at:one.file(index),to:to); return to }
            do {
                let final = try await accept(one.parcel,urls)
                held[id] = Held(parcel:one.parcel,urls:final,listed:one.parcel.kind != .file)
                fetches[id]?.state = .done; report()
                let sources = Array(fetches[id]?.sources.keys ?? [:].keys)
                fetches[id] = nil; try? FileManager.default.removeItem(at:one.folder)
                for other in sources { _ = await send(.have(id,MeshBits(one.parcel.count,full:true).data,asks:false),other,false) }
            } catch {
                for (index,url) in urls.enumerated() where FileManager.default.fileExists(atPath:url.path) { try? FileManager.default.moveItem(at:url,to:one.file(index)) }
                throw error
            }
        } catch { fail(id,error.localizedDescription) }
    }
    /// Finds the pieces that are broken and gets only those again.
    private func mend(_ id:String) async {
        guard let one = fetches[id] else { return }
        let bits = await Task.detached(priority:.utility) { Self.check(one.parcel,one.parcel.files.indices.map(one.file)) }.value
        guard fetches[id] != nil else { return }
        fetches[id]!.bad += bits.count - bits.many; fetches[id]!.bits = bits; keep(id); begin(id)
    }
    /// Reads something that is installed, piece by piece. What is broken is fetched again from others.
    func repair(_ id:String) async throws -> Int {
        guard let one = held[id] else { return 0 }
        let bits = await Task.detached(priority:.utility) { Self.check(one.parcel,one.urls) }.value
        guard !bits.full else { return 0 }
        let folder = home.appending(path:id); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for (index,url) in one.urls.enumerated() { let to = folder.appending(path:"\(index).part"); try? FileManager.default.removeItem(at:to); try FileManager.default.copyItem(at:url,to:to)
            let handle = try FileHandle(forWritingTo:to); try handle.truncate(atOffset:UInt64(one.parcel.files[index].bytes)); try handle.close() }
        held[id] = nil
        try open(one.parcel,bits:bits,hint:[]); begin(id)
        return bits.count - bits.many
    }

    // MARK: Telling

    var progress:[Progress] {
        fetches.values.map { one in
            let done = (0..<one.bits.count).reduce(Int64(0)) { $0 + (one.bits[$1] ? Int64(one.parcel.place($1)!.length) : 0) } + one.asked.values.reduce(0) { $0 + Int64($1.next) }
            let rate = one.marks.first.map { mark in let past = mark.0.duration(to:.now); return Double(one.got - mark.1) / max(0.5,Double(past.components.seconds) + Double(past.components.attoseconds) / 1e18) } ?? 0
            return Progress(id:one.parcel.id,parcel:one.parcel,state:one.state,done:min(done,one.parcel.bytes),rate:one.state == .running ? rate : 0,from:one.sources.mapValues(\.bytes),problem:one.problem,reused:one.reused,bad:one.bad)
        }.sorted { $0.parcel.title < $1.parcel.title }
    }
    private func report() {
        for id in fetches.keys { fetches[id]!.marks.append((.now,fetches[id]!.got)); if fetches[id]!.marks.count > 6 { fetches[id]!.marks.removeFirst() } }
        tell.yield(progress); if gaveNew { gaveNew = false; given.yield(gave) }
    }

    // MARK: Files

    private static func read(_ url:URL,_ at:Int64,_ many:Int) -> Data? {
        guard let file = try? FileHandle(forReadingFrom:url) else { return nil }; defer { try? file.close() }
        try? file.seek(toOffset:UInt64(at))
        guard let data = try? file.read(upToCount:many), data.count == many else { return nil }
        return data
    }
    private static func write(_ url:URL,_ at:Int64,_ data:Data) -> Bool {
        guard let file = try? FileHandle(forWritingTo:url) else { return false }; defer { try? file.close() }
        do { try file.seek(toOffset:UInt64(at)); try file.write(contentsOf:data); return true } catch { return false }
    }
    private static func sum(_ url:URL) throws -> Data {
        let file = try FileHandle(forReadingFrom:url); defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking:{ guard let part = try file.read(upToCount:1 << 20), !part.isEmpty else { return false }; hash.update(data:part); return true }) {}
        return Data(hash.finalize())
    }
    private static func check(_ parcel:MeshParcel,_ urls:[URL]) -> MeshBits {
        var bits = MeshBits(parcel.count)
        for piece in 0..<parcel.count { autoreleasepool { if let place = parcel.place(piece), let data = read(urls[place.file],place.at,place.length), Data(SHA256.hash(data:data)) == place.sum { bits[piece] = true } } }
        return bits
    }
}
