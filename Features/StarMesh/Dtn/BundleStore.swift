import Foundation

/// How a letter travels when nobody can hand it over now.
struct MeshPost:Codable,Sendable,Equatable {
    enum Class:Int,Codable,Sendable,CaseIterable { case bulk, normal, urgent
        /// Devices that may carry a copy. The more, the sooner it arrives, and the more others give for it.
        var copies:Int { switch self { case .bulk: 6; case .normal: 12; case .urgent: 32 } }
    }
    var sort = Class.normal
    /// Seconds after which nobody carries it any more.
    var life = Self.usual
    static let usual = 3 * 86_400, longest = 7 * 86_400, choices = [6 * 3600,86_400,3 * 86_400,7 * 86_400]
}
/// The words about a bundle that this network adds: its class, how many copies the carrier may still give away, and the lock
/// that only the one who can read the letter is able to open.
struct BundleMark:Codable,Sendable { var sort:Int, copies:Int, lock:Data }
/// Says that a letter has arrived. Whoever carries a copy checks the key against the lock and lets go of it.
struct BundleKey:Codable,Sendable,Equatable { let id:Data, key:Data }
/// What two devices tell each other first when they meet.
struct BundleList:Codable,Sendable { var have:Data, gone:[BundleKey] }

extension Bundle7 {
    static let room = "~starmesh"
    /// The bundle of a letter. Its sender stands in the address and its number in the service.
    init(_ packet:MeshPacket,_ post:MeshPost,lock:Data) {
        let now = UInt64(max(0,(Date().timeIntervalSince1970 - 946_684_800) * 1000))
        self.init(to:.dtn(packet.to.isEmpty ? Self.room : packet.to,packet.to.isEmpty ? "room" : "letter"),from:.dtn(packet.from,packet.id),made:now,life:UInt64(min(post.life,MeshPost.longest)) * 1000,payload:packet.body)
        age = 0; hops = (30,0); mark = BundleMark(sort:post.sort.rawValue,copies:post.sort.copies,lock:lock)
    }
    var mark:BundleMark? { get { extra(Kind.star).flatMap { MeshCode.open(BundleMark.self,$0) } } set { set(Kind.star,newValue.map { MeshCode.pack($0) } ?? Data()) } }
    /// The letter inside, for the one it is meant for.
    var packet:MeshPacket? {
        guard let from = from.parts, let to = to.parts else { return nil }
        return MeshPacket(id:from.1,from:from.0,to:to.0 == Self.room ? "" : to.0,hops:1,born:Int(Date().timeIntervalSince1970) - Int(age / 1000),waits:false,body:payload)
    }
}

/// Letters that this device keeps and carries, its own and those of others. The letters rest in files; only what is written on
/// the outside is in memory.
struct BundleStore:Sendable {
    struct Item:Codable,Sendable {
        /// The letter it is or is a piece of, and this piece.
        let id:Data, key:Data
        let name:String, from:MeshAddress, to:MeshAddress
        let sort:Int, lock:Data, life:Double, bytes:Int, offset:UInt64, total:UInt64
        /// Its age when it came here, and when that was.
        let age:Double, came:Date
        var copies:Int, mine:Bool
        /// The neighbour who brought it.
        let by:MeshAddress
        /// How many devices have taken a copy from here.
        var given = 0
        /// The clock may be set back; then it only seems younger until it is set right.
        var old:Double { age + max(0,Date().timeIntervalSince(came)) }
        var left:Double { life - old }
    }
    let folder:URL?
    private(set) var all:[Data:Item] = [:]
    private var inside:[Data:Data] = [:]
    private(set) var bytes = 0, mine = 0
    /// Letters that have arrived somewhere, with the proof and until when it matters.
    private(set) var gone:[Data:(key:Data,until:Date)] = [:]
    /// Letters of others that this device carried and that then arrived.
    private(set) var helped = 0
    private struct Book:Codable { var items:[Item], gone:[BundleKey], until:[Date], helped:Int }
    static let piece = 48_000

    init(_ folder:URL?) {
        self.folder = folder
        guard let folder else { return }
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        let book = (try? Data(contentsOf:folder.appending(path:"book"))).flatMap { MeshCode.open(Book.self,$0) }
        for one in book?.items ?? [] where one.left > 0 && FileManager.default.fileExists(atPath:place(one.key)!.path) { all[one.key] = one; count(one,1) }
        for (one,until) in zip(book?.gone ?? [],book?.until ?? []) where until > Date() { gone[one.id] = (one.key,until) }
        helped = book?.helped ?? 0
        let names = Set(all.keys.map(\.hex) + ["book"])
        for file in (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? [] where !names.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at:file) }
    }
    private func place(_ key:Data) -> URL? { folder?.appending(path:key.hex) }
    private mutating func count(_ one:Item,_ way:Int) { if one.mine { mine += one.bytes * way } else { bytes += one.bytes * way } }
    func save() {
        guard let folder else { return }
        let gone = gone.sorted { $0.value.until > $1.value.until }.prefix(4000)
        try? MeshCode.pack(Book(items:Array(all.values),gone:gone.map { BundleKey(id:$0.key,key:$0.value.key) },until:gone.map(\.value.until),helped:helped)).write(to:folder.appending(path:"book"),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    static func id(_ bundle:Bundle7) -> Data? { bundle.from.parts.map { MeshCode.hash(Data("starmesh bundle".utf8),Data($0.0.utf8),Data($0.1.utf8)).prefix(8) }.map { Data($0) } }
    private static func key(_ id:Data,_ bundle:Bundle7) -> Data { bundle.total == 0 ? id : Data(MeshCode.hash(id,Data("\(bundle.offset) \(bundle.payload.count) \(bundle.total)".utf8)).prefix(8)) }

    /// Keeps a bundle. Nil when it is known already, too old, or there is no room for it.
    mutating func keep(_ bundle:Bundle7,mine own:Bool,by:MeshAddress,within limit:Int) -> Item? {
        guard let id = Self.id(bundle), let from = bundle.from.parts, let to = bundle.to.parts, let mark = bundle.mark, MeshPost.Class(rawValue:mark.sort) != nil, mark.lock.count == 32, (1...64).contains(mark.copies),
              bundle.life <= UInt64(MeshPost.longest) * 1000, bundle.age < bundle.life, from.0.count <= 64, from.1.count <= 64, to.0.count <= 64 else { return nil }
        // A proof that does not fit was made up by someone.
        if let done = gone[id] { if MeshCode.hash(done.key) == mark.lock { return nil }; gone[id] = nil }
        let key = Self.key(id,bundle); guard all[key] == nil else { return nil }
        let data = bundle.data, room = to.0 == Bundle7.room
        let one = Item(id:id,key:key,name:from.1,from:from.0,to:room ? "" : to.0,sort:mark.sort,lock:mark.lock,life:Double(bundle.life) / 1000,bytes:data.count,offset:bundle.offset,total:bundle.total,age:Double(bundle.age) / 1000,came:Date(),copies:mark.copies,mine:own,by:by)
        if !own {
            guard data.count <= limit / 4 else { return nil }
            // Nobody fills this device alone, and the words for everyone stay a small part of it.
            let same = all.values.filter { !$0.mine && $0.by == by }.reduce(0) { $0 + $1.bytes }, loud = all.values.filter { $0.to.isEmpty }.reduce(0) { $0 + $1.bytes }
            guard same + data.count <= limit / 2, !room || (loud + data.count <= min(4_000_000,limit / 8) && data.count <= 32_000) else { return nil }
        }
        while (own ? mine : bytes) + data.count > limit {
            guard let worst = all.values.filter({ $0.mine == own }).min(by:Self.less), own || !Self.less(one,worst) else { return nil }
            drop(worst.id)
        }
        if let place = place(key) { guard (try? data.write(to:place,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])) != nil else { return nil } } else { inside[key] = data }
        all[key] = one; count(one,1); return one
    }
    /// What matters less: the lower class, then the one with less time left.
    private static func less(_ a:Item,_ b:Item) -> Bool { a.sort != b.sort ? a.sort < b.sort : a.left < b.left }
    /// The order at a meeting that may end at any moment: urgent first, then small, then what runs out first.
    static func first(_ a:Item,_ b:Item) -> Bool { a.sort != b.sort ? a.sort > b.sort : (a.bytes > 100_000) != (b.bytes > 100_000) ? a.bytes < b.bytes : a.left < b.left }
    /// Reads a bundle as it goes on from here: older by the time it lay here, and with the copies the next one may give.
    func read(_ key:Data,copies:Int,last:MeshAddress) -> Data? {
        guard let one = all[key], one.left > 0, let data = inside[key] ?? place(key).flatMap({ try? Data(contentsOf:$0) }), var bundle = try? Bundle7(data), let mark = bundle.mark else { return nil }
        bundle.age = UInt64(one.old * 1000); bundle.last = .dtn(last,""); bundle.mark = BundleMark(sort:mark.sort,copies:max(1,copies),lock:mark.lock)
        if let hops = bundle.hops { guard hops.done < hops.limit else { return nil }; bundle.hops = (hops.limit,hops.done + 1) }
        return bundle.data
    }
    mutating func gave(_ key:Data,_ copies:Int) { guard all[key] != nil else { return }; all[key]!.given += 1; if !all[key]!.to.isEmpty { all[key]!.copies = max(1,all[key]!.copies - copies) } }
    /// All pieces of one letter, once they are there.
    func whole(_ id:Data) -> Bundle7? { Bundle7.join(all.values.filter { $0.id == id }.compactMap { one in (inside[one.key] ?? place(one.key).flatMap { try? Data(contentsOf:$0) }).flatMap { try? Bundle7($0) } }) }
    mutating func drop(_ id:Data) { for one in all.values where one.id == id { all[one.key] = nil; inside[one.key] = nil; count(one,-1); if let place = place(one.key) { try? FileManager.default.removeItem(at:place) } } }
    /// True when this was news.
    mutating func settle(_ one:BundleKey) -> Bool {
        guard one.id.count == 8, one.key.count == 16, gone[one.id] == nil else { return false }
        if let had = all.values.first(where:{ $0.id == one.id }) { guard MeshCode.hash(one.key) == had.lock else { return false }; if !had.mine, !had.to.isEmpty { helped += 1 }; drop(one.id) }
        if gone.count > 5000 { for old in gone.sorted(by:{ $0.value.until < $1.value.until }).prefix(1000) { gone[old.key] = nil } }
        gone[one.id] = (one.key,Date() + Double(MeshPost.longest)); return true
    }
    mutating func sweep(within limit:Int) {
        for one in Array(all.values) where one.left <= 0 { drop(one.id) }
        for (id,one) in gone where one.until < Date() { gone[id] = nil }
        while bytes > limit, let worst = all.values.filter({ !$0.mine }).min(by:Self.less) { drop(worst.id) }
    }
    func list(_ most:Int) -> BundleList {
        BundleList(have:all.values.sorted(by:Self.first).prefix(most).reduce(into:Data()) { $0 += $1.key },gone:gone.sorted { $0.value.until > $1.value.until }.prefix(most / 4).map { BundleKey(id:$0.key,key:$0.value.key) })
    }
}
