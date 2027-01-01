import Foundation

/// Everything two people's devices say to each other. It travels closed; only the last device can read it.
enum MeshWord:Codable,Sendable {
    /// Half of a secret, so that both can recognize each other later without showing a name to everyone.
    case greet(half:Data,answer:Bool)
    case note(MeshNote)
    case got([String]), read([String])
    case circle(MeshCircle), left(String)
    case share(MeshShareWord)
    case mind(MeshMindWord)
    case chain(ChainWord)
    case station(StationWord)
    case touch(MeshTouchWord)
}
/// Two phones that are held together. Each first gives the sum of a number and the number only later, so that nobody in
/// between can choose one that fits.
enum MeshTouchWord:Codable,Sendable { case here(token:Data,sum:Data), number(Data), gone }
struct MeshLetter:Codable,Sendable { let box:Data; let word:MeshWord }

struct MeshPerson:Codable,Identifiable,Equatable,Sendable {
    enum Trust:String,Codable,Sendable { case stranger, known, verified, blocked }
    let id:MeshPersonID, key:Data
    /// What they call themselves, and what they are called here.
    var name:String, nick = ""
    var trust = Trust.stranger
    var address:MeshAddress = "", box = Data()
    var mine = Data(), theirs = Data(), seen:Date?
    var title:String { !nick.isEmpty ? nick : name.isEmpty ? String(id.prefix(8)) : name }
    var trusted:Bool { trust == .known || trust == .verified }
    /// Shared by the two of us. Nil until both halves are there.
    var secret:Data? { guard !mine.isEmpty, !theirs.isEmpty else { return nil }; let both = [mine,theirs].sorted { $0.lexicographicallyPrecedes($1) }; return MeshCode.hash(both[0],both[1]) }
}
struct MeshDot:Codable,Identifiable,Equatable,Hashable,Sendable { let id:String, name:String, owner:MeshPersonID }
struct MeshCircle:Codable,Identifiable,Equatable,Sendable {
    struct Member:Codable,Equatable,Sendable { var card:MeshCard, address:MeshAddress, box:Data }
    let id:String, owner:MeshPersonID
    var name:String, turn = 1, members:[Member], dots:[MeshDot] = []
    static let most = 32
    func has(_ person:MeshPersonID) -> Bool { members.contains { $0.card.id == person } }
}
struct MeshPiece:Codable,Equatable,Sendable {
    enum Kind:String,Codable,Sendable { case photo, voice, file }
    let kind:Kind, name:String, bytes:Int64
    var seconds = 0.0
    /// Small ones travel inside the message, so they can wait on the way like words do.
    var data:Data?
    /// Large ones are fetched in pieces from whoever in the conversation has them.
    var parcel:MeshParcel?
    static let inside = 380_000
}
struct MeshNote:Codable,Identifiable,Equatable,Sendable {
    let id:String
    /// Empty between two people.
    let circle:String
    let at:Date
    var text = "", reply:String?, piece:MeshPiece?, dot:MeshDot?
    /// Seconds after which it is no longer worth delivering, when its writer has said so.
    var life:Int?
    static let most = 8000
}

struct MeshEntry:Codable,Identifiable,Equatable,Sendable {
    enum State:String,Codable,Sendable { case waiting, sent }
    var note:MeshNote
    /// Nil when it was written here.
    var author:MeshPersonID?
    var name = "", state = State.waiting
    var delivered:Set<MeshPersonID> = [], read:Set<MeshPersonID> = [], tries = 0
    /// To be carried before other things, by more devices.
    var urgent:Bool?
    /// Its time was over before it arrived.
    var late:Bool { author == nil && delivered.isEmpty && note.life.map { Date().timeIntervalSince(note.at) > Double($0) } == true }
    /// The file, once it is on this device.
    var file:String?
    var seen = false
    /// Who has fetched the file that was too large to travel inside.
    var fetched:Set<MeshPersonID>?
    var id:String { note.id }
}
struct MeshChat:Codable,Identifiable,Equatable,Sendable {
    /// The other person or the group.
    let id:String
    var circle:MeshCircle?
    var entries:[MeshEntry] = []
    /// From someone who is not known here yet.
    var request = false
    var gone = false
    var unread:Int { entries.count { $0.author != nil && !$0.seen } }
    var last:Date { entries.last?.note.at ?? .distantPast }
}

/// Conversations and people, on this device only.
final class MeshArchive:@unchecked Sendable {
    let home:URL
    private let queue = DispatchQueue(label:"starmesh.archive",qos:.utility)
    var files:URL { home.appending(path:"Files") }
    init(_ home:URL) {
        self.home = home
        for folder in [home,home.appending(path:"Chats"),files] { try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication]) }
        var place = home, keep = URLResourceValues(); keep.isExcludedFromBackup = true; try? place.setResourceValues(keep)
    }
    private func save(_ data:Data,_ url:URL) { queue.async { try? data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) } }
    func people() -> [MeshPerson] { (try? Data(contentsOf:home.appending(path:"people"))).flatMap { MeshCode.open([MeshPerson].self,$0) } ?? [] }
    func keep(_ people:[MeshPerson]) { save(MeshCode.pack(people),home.appending(path:"people")) }
    func chats() -> [MeshChat] { ((try? FileManager.default.contentsOfDirectory(at:home.appending(path:"Chats"),includingPropertiesForKeys:nil)) ?? []).compactMap { (try? Data(contentsOf:$0)).flatMap { MeshCode.open(MeshChat.self,$0) } } }
    func keep(_ chat:MeshChat) { save(MeshCode.pack(chat),place(chat.id)) }
    func drop(_ chat:MeshChat) { let urls = [place(chat.id)] + chat.entries.compactMap { $0.file.map { files.appending(path:$0) } }; queue.async { urls.forEach { try? FileManager.default.removeItem(at:$0) } } }
    private func place(_ id:String) -> URL { home.appending(path:"Chats").appending(path:MeshCode.hash(Data(id.utf8)).hex) }
    /// Names from elsewhere never become paths.
    func store(_ data:Data,_ note:String,_ name:String) throws -> String {
        let file = Self.name(note,name)
        try data.write(to:files.appending(path:file),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]); return file
    }
    static func name(_ note:String,_ name:String) -> String {
        let end = (name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(8).lowercased()
        return String(MeshCode.hash(Data(note.utf8)).hex.prefix(24)) + (end.isEmpty ? "" : "." + end)
    }
    func flush() { queue.sync {} }
}
extension MeshSettings {
    func allows(_ who:People,_ person:MeshPerson?) -> Bool {
        if person?.trust == .blocked { return false }
        return switch who { case .everyone: true; case .known: person?.trusted == true; case .verified: person?.trust == .verified; case .nobody: false }
    }
}
