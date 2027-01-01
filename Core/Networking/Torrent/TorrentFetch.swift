import CryptoKit
import Foundation

/// Gets one file of a torrent. It only takes: nothing is served to others. Each piece is written after its checksum is right.
actor TorrentFetch {
    enum Phase:Equatable,Sendable { case searching, choosing, running, checking, done }
    struct State:Equatable,Sendable { var phase = Phase.searching, peers = 0, known = 0, done:Int64 = 0, total:Int64 = 0, rate = 0.0 }
    let magnet:Magnet, folder:URL
    private let me = Data("-VX0100-".utf8) + Data((0..<12).map { _ in UInt8.random(in:48...57) })
    /// Tests run on this device alone.
    private let home:Bool
    private var info:TorrentInfo?, chosen:Int?
    private var state = State()
    private var known:Set<TorrentPeer> = [], waiting:[TorrentPeer] = [], tries:[TorrentPeer:Int] = [:], live:Set<TorrentPeer> = [], barred:Set<TorrentPeer> = []
    private var has:[TorrentPeer:Set<Int>] = [:], common:[Int:Int] = [:]
    private var got:Set<Int> = [], taken:[Int:Int] = [:], file:FileHandle?
    private var marks:[(ContinuousClock.Instant,Int64)] = []
    private var told:ContinuousClock.Instant?
    private let tell:@Sendable (State,TorrentInfo?) -> Void
    init(_ magnet:Magnet,folder:URL,chosen:Int? = nil,home:Bool = false,tell:@escaping @Sendable (State,TorrentInfo?) -> Void) { self.magnet = magnet; self.folder = folder; self.chosen = chosen; self.home = home; self.tell = tell }

    private var part:URL { folder.appending(path:"part") }
    private var bits:URL { folder.appending(path:"bits") }
    private var about:URL { folder.appending(path:"info") }
    private var wanted:Range<Int> { info.flatMap { info in chosen.map { info.pieces(info.files[$0]) } } ?? 0..<0 }
    private func report(_ now:Bool = false) {
        let clock = ContinuousClock.now
        guard now || told.map({ clock - $0 > .milliseconds(250) }) ?? true else { return }
        told = clock; marks.removeAll { clock - $0.0 > .seconds(6) }
        let seconds = marks.first.map { max(1,(clock - $0.0) / .seconds(1)) } ?? 1
        state.rate = Double(marks.reduce(0) { $0 + $1.1 }) / seconds; state.peers = live.count; state.known = known.count; tell(state,info)
    }
    func choose(_ index:Int) { guard let info, info.files.indices.contains(index) else { return }; chosen = index }

    /// Ends with the finished file and the SHA-256 of it.
    func run() async throws -> (url:URL,name:String,digest:String) {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        if let raw = magnet.info ?? (try? Data(contentsOf:about)) { try learn(raw) }
        meet(magnet.peers.compactMap(TorrentPeer.init))
        return try await withThrowingTaskGroup(of:Void.self) { group in
                group.addTask { await self.search() }
                group.addTask { await self.hire() }
                defer { group.cancelAll(); try? file?.close(); file = nil }
                let began = ContinuousClock.now
                while info == nil { try await Task.sleep(for:.milliseconds(100)); report(); if ContinuousClock.now - began > .seconds(home ? 20 : 180) { throw TorrentFault.noPeers } }
                let info = info!
                if chosen == nil, info.files.count == 1 || info.models.count == 1 { chosen = info.models.first ?? 0 }
                if chosen == nil { guard !info.models.isEmpty else { throw TorrentFault.noModel }; state.phase = .choosing; report(true); while chosen == nil { try await Task.sleep(for:.milliseconds(100)) } }
                try prepare(); state.phase = .running; report(true)
                while true {
                    while got.count < wanted.count { try await Task.sleep(for:.milliseconds(120)); report() }
                    state.phase = .checking; report(true)
                    let (digest,bad) = try await Self.check(part,info,info.files[chosen!])
                    if bad.isEmpty { state.phase = .done; state.done = state.total; report(true); return (part,info.files[chosen!].name,digest) }
                    // The storage lost something since it was written. Only that is asked for again.
                    got.subtract(bad); save(); count(); state.phase = .running
                }
            }
    }
    /// The description, whose own checksum is the link.
    private func learn(_ raw:Data) throws {
        guard info == nil else { return }
        guard Data(Insecure.SHA1.hash(data:raw)) == magnet.hash else { throw TorrentFault.broken }
        info = try TorrentInfo(raw); try? raw.write(to:about,options:.atomic); report(true)
    }
    private func prepare() throws {
        guard let info, let chosen else { return }
        let one = info.files[chosen], free = (try? URL.homeDirectory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        let kept = (try? part.resourceValues(forKeys:[.fileSizeKey]).fileSize) == Int(one.length)
        if !kept { guard free > one.length + 256_000_000 else { throw TorrentFault.space }; FileManager.default.createFile(atPath:part.path,contents:nil) }
        let handle = try FileHandle(forUpdating:part); if !kept { try handle.truncate(atOffset:UInt64(one.length)) }
        file = handle
        if kept, let data = try? Data(contentsOf:bits), let list = try? JSONDecoder().decode([Int].self,from:data) { got = Set(list.filter(wanted.contains)) }
        state.total = one.length; count()
    }
    private func save() { try? file?.synchronize(); try? JSONEncoder().encode(got.sorted()).write(to:bits,options:.atomic) }
    private func overlap(_ piece:Int) -> (from:Int,at:Int64,count:Int)? {
        guard let info, let chosen else { return nil }
        let one = info.files[chosen], start = Int64(piece) * Int64(info.size), low = max(start,one.start), high = min(start + Int64(info.length(piece)),one.start + one.length)
        return high > low ? (Int(low - start),low - one.start,Int(high - low)) : nil
    }
    private func count() { state.done = got.reduce(0) { $0 + Int64(overlap($1)?.count ?? 0) } }
    private static func check(_ url:URL,_ info:TorrentInfo,_ one:TorrentInfo.File) async throws -> (String,Set<Int>) {
        try await Task.detached(priority:.utility) {
            let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
            var whole = SHA256(), bad:Set<Int> = []
            for piece in info.pieces(one) {
                try Task.checkCancellation()
                let start = Int64(piece) * Int64(info.size), low = max(start,one.start), many = Int(min(start + Int64(info.length(piece)),one.start + one.length) - low)
                let data = try autoreleasepool { try handle.read(upToCount:many) } ?? Data()
                whole.update(data:data)
                // Pieces shared with a neighbouring file were checked when they came. Only whole ones can be checked again.
                if data.count != many || many == info.length(piece) && Data(Insecure.SHA1.hash(data:data)) != info.sum(piece) { bad.insert(piece) }
            }
            return (whole.finalize().map { String(format:"%02x",$0) }.joined(),bad)
        }.value
    }

    // MARK: Others

    private func meet(_ peers:[TorrentPeer]) {
        for peer in peers where known.count < 600 && (home || peer.open) && known.insert(peer).inserted { waiting.append(peer) }
    }
    private func search() async {
        while !Task.isCancelled {
            let hash = magnet.hash, me = me, left = info.map { $0.total - state.done } ?? 1 << 30
            await withTaskGroup(of:Void.self) { group in
                for one in Set(magnet.trackers) { group.addTask { if let found = try? await TorrentFinder.tracker(one,hash,me,left:left) { await self.meet(found) } } }
                if !home { group.addTask { await TorrentFinder.directory(hash) { await self.meet($0) } } }
            }
            try? await Task.sleep(for:.seconds(home ? 2 : live.isEmpty ? 45 : 300))
        }
    }
    private func hire() async {
        await withTaskGroup(of:Void.self) { group in
            while !Task.isCancelled {
                while live.count < 24, !waiting.isEmpty { let peer = waiting.removeFirst(); live.insert(peer); group.addTask { await self.talk(peer) } }
                for talk in talks.values { await order(talk) }
                try? await Task.sleep(for:.milliseconds(200))
            }
            group.cancelAll()
        }
    }
    private func leave(_ peer:TorrentPeer,_ work:[Int]) {
        live.remove(peer); for piece in work { release(piece) }
        for piece in has.removeValue(forKey:peer) ?? [] { common[piece,default:1] -= 1 }
        let tried = tries[peer,default:0] + 1; tries[peer] = tried
        if tried < 6, !barred.contains(peer), !Task.isCancelled { Task { try? await Task.sleep(for:.seconds(Double(tried * tried) * (home ? 0.2 : 4))); back(peer) } }
    }
    private func back(_ peer:TorrentPeer) { if !live.contains(peer), !waiting.contains(peer) { waiting.append(peer) } }
    private func release(_ piece:Int) { if let many = taken[piece] { taken[piece] = many > 1 ? many - 1 : nil } }
    private func note(_ peer:TorrentPeer,_ pieces:[Int]) { for piece in pieces where has[peer,default:[]].insert(piece).inserted { common[piece,default:0] += 1 } }
    /// The rarest piece this one can give. When everything is under way, what is left is asked for twice.
    private func next(_ peer:TorrentPeer,not mine:Set<Int>) -> Int? {
        guard file != nil, let info else { return nil }
        let room = max(4,Int(100 << 20) / info.size), can = has[peer,default:[]].filter { wanted.contains($0) && !got.contains($0) && !mine.contains($0) }
        let new = can.filter { taken[$0] == nil }
        let piece = new.isEmpty ? can.filter { taken[$0,default:0] < 3 }.randomElement() : taken.count < room ? new.min { (common[$0,default:0],$0) < (common[$1,default:0],$1) } : nil
        if let piece { taken[piece,default:0] += 1 }
        return piece
    }
    private func keep(_ piece:Int,_ data:Data,_ peer:TorrentPeer) throws -> Bool {
        release(piece); guard let info, let file else { return true }
        guard Data(Insecure.SHA1.hash(data:data)) == info.sum(piece) else { barred.insert(peer); return false }
        guard !got.contains(piece), let place = overlap(piece) else { return true }
        try file.seek(toOffset:UInt64(place.at)); try file.write(contentsOf:data.dropFirst(place.from).prefix(place.count))
        got.insert(piece); state.done += Int64(place.count); marks.append((.now,Int64(place.count)))
        if got.count % 8 == 0 || got.count == wanted.count { save() }
        report(); return true
    }

    private struct Work { var data:Data, asked = 0, left:Int, seen:Set<Int> = [] }
    /// Everything about one of the others, touched only in here.
    private final class Talk {
        let peer:TorrentPeer, line:TorrentLine
        var held = Data(), all = false, singles:[Int] = [], choked = true, flying = 0, work:[Int:Work] = [:], order:[Int] = [], plan:[Int:Data] = [:], size = 0
        init(_ peer:TorrentPeer) { self.peer = peer; line = TorrentLine(peer) }
    }
    private var talks:[TorrentPeer:Talk] = [:]
    private static let block = 16_384
    private static func word(_ n:Int) -> Data { withUnsafeBytes(of:UInt32(n).bigEndian) { Data($0) } }
    private static func number(_ data:Data,_ at:Int) -> Int { data.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
    private static func parcel(_ id:UInt8,_ body:Data = Data()) -> Data { word(body.count + 1) + [id] + body }

    /// Asks for as much as can be on its way at once.
    private func order(_ talk:Talk) async {
        guard let info else { return }
        // What it has can only be counted once the description is here.
        if has[talk.peer] == nil {
            let held = talk.held; has[talk.peer] = []
            note(talk.peer,talk.all ? Array(0..<info.count) : (0..<min(info.count,held.count * 8)).filter { held[$0 / 8] >> (7 - $0 % 8) & 1 == 1 } + talk.singles.filter { (0..<info.count).contains($0) }); talk.held = Data(); talk.singles = []
        }
        guard file != nil, !talk.choked else { return }
        var ask = Data()
        while talk.flying < 24 {
            if let at = talk.order.first(where:{ (talk.work[$0]?.asked ?? .max) < info.length($0) }) {
                let from = talk.work[at]!.asked, many = min(Self.block,info.length(at) - from)
                ask += Self.parcel(6,Self.word(at) + Self.word(from) + Self.word(many)); talk.work[at]!.asked += many; talk.flying += 1
            } else if talk.work.count < 3, let new = next(talk.peer,not:Set(talk.work.keys)) { talk.work[new] = Work(data:Data(count:info.length(new)),left:info.length(new)); talk.order.append(new) } else { break }
        }
        if !ask.isEmpty { do { try await talk.line.send(ask) } catch { talk.line.close() } }
    }
    /// One conversation, from the greeting to the end.
    private func talk(_ peer:TorrentPeer) async {
        let talk = Talk(peer), line = talk.line
        talks[peer] = talk
        defer { line.close(); talks[peer] = nil; leave(peer,Array(talk.work.keys)) }
        do {
            try await line.open(7)
            var hello = Data([19]) + Data("BitTorrent protocol".utf8); hello += Data([0,0,0,0,0,0x10,0,0]) + magnet.hash + me
            try await line.send(hello)
            let answer = try await line.read(68,10)
            guard answer.prefix(20) == hello.prefix(20), answer.dropFirst(28).prefix(20) == magnet.hash, answer.dropFirst(48).prefix(20) != me else { barred.insert(peer); return }
            if answer[25] & 0x10 != 0 { try await line.send(Self.parcel(20,Data([0]) + Bencode.dict([Data("m".utf8):.dict([Data("ut_metadata".utf8):.int(3)])]).written)) }
            try await line.send(Self.parcel(2))
            while !Task.isCancelled {
                let long = Self.number(try await line.read(4,talk.work.isEmpty ? 130 : 40),0)
                guard long > 0 else { continue }
                guard long <= 4 << 20 else { barred.insert(peer); return }
                let message = try await line.read(long,40), body = Data(message.dropFirst())
                switch message[message.startIndex] {
                case 0: talk.choked = true; for piece in talk.work.keys { release(piece) }; talk.work = [:]; talk.order = []; talk.flying = 0
                case 1: talk.choked = false; await order(talk)
                case 4 where body.count == 4: let piece = Self.number(body,0); if let info, has[peer] != nil { if piece < info.count { note(peer,[piece]) } } else if talk.singles.count < 100_000 { talk.singles.append(piece) }
                case 5: if let info, has[peer] != nil { note(peer,(0..<min(info.count,body.count * 8)).filter { body[$0 / 8] >> (7 - $0 % 8) & 1 == 1 }) } else { talk.held = body }
                case 14: talk.all = true; if let info, has[peer] != nil { note(peer,Array(0..<info.count)) }
                case 7 where body.count > 8:
                    let piece = Self.number(body,0), from = Self.number(body,4), data = body.dropFirst(8); talk.flying = max(0,talk.flying - 1)
                    guard var one = talk.work[piece], from % Self.block == 0, from < one.data.count, data.count == min(Self.block,one.data.count - from), one.seen.insert(from).inserted else { continue }
                    talk.work[piece] = nil; one.data.replaceSubrange(from..<from + data.count,with:data); one.left -= data.count
                    if one.left == 0 { talk.order.removeAll { $0 == piece }; if try !keep(piece,one.data,peer) { return } } else { talk.work[piece] = one }
                    if talk.flying < 16 { await order(talk) }
                case 20 where body.count > 1:
                    let kind = body[0], rest = Data(body.dropFirst())
                    guard let (value,end) = Bencode.read(rest) else { continue }
                    if kind == 0 {
                        guard info == nil, talk.size == 0, let id = value["m"]?["ut_metadata"]?.int, (1...255).contains(id), let many = value["metadata_size"]?.int, many > 0, many <= 16 << 20 else { continue }
                        talk.size = Int(many)
                        for i in 0..<(talk.size + Self.block - 1) / Self.block { try await line.send(Self.parcel(20,Data([UInt8(id)]) + Bencode.dict([Data("msg_type".utf8):.int(0),Data("piece".utf8):.int(Int64(i))]).written)) }
                    } else if kind == 3, info == nil, value["msg_type"]?.int == 1, let i = value["piece"]?.int, talk.size > 0, i >= 0, i < Int64((talk.size + Self.block - 1) / Self.block) {
                        talk.plan[Int(i)] = Data(rest.dropFirst(end))
                        if talk.plan.count == (talk.size + Self.block - 1) / Self.block { let raw = talk.plan.sorted { $0.key < $1.key }.reduce(Data()) { $0 + $1.value }; talk.plan = [:]; do { try learn(raw) } catch { barred.insert(peer); return } }
                    }
                default: break
                }
            }
        } catch {}
    }
}
