import CryptoKit
import Foundation

enum StationRole:Int,Codable,Sendable { case guest, member, owner }
/// What a station can lend, each with a switch of its own.
struct StationServices:OptionSet,Codable,Sendable,Hashable {
    let rawValue:Int
    static let wifi = Self(rawValue:1), bluetooth = Self(rawValue:2), air = Self(rawValue:4), mail = Self(rawValue:8), shelf = Self(rawValue:16), web = Self(rawValue:32), guestMail = Self(rawValue:64), memberShelf = Self(rawValue:128), ownBuilds = Self(rawValue:256)
}
/// What stands for a station: the key it was born with. Its name can be anything.
struct StationCard:Codable,Hashable,Sendable,Identifiable {
    let key:Data
    var name:String, owner:String
    /// The owner in StarMesh, when they told of it there themselves.
    var by:MeshPersonID?
    var id:String { Self.id(key) }
    static func id(_ key:Data) -> String { Data(SHA256.hash(data:key)).prefix(8).hex }
    /// Sixteen groups that two people can compare. The code on the board begins with the first two.
    var print:String { let all = Data(SHA256.hash(data:key)).prefix(16).hex.uppercased(); return stride(from:0,to:32,by:4).map { let a = all.index(all.startIndex,offsetBy:$0); return String(all[a..<all.index(a,offsetBy:4)]) }.joined(separator:" ") }
}
struct StationInfo:Sendable,Equatable {
    let id:Data, name:String, owner:String, claimed:Bool, chip:String, model:String, version:String, build:Int, up:Double, services:StationServices, radios:StationServices, places:Int, role:StationRole, open:Bool
    init(_ v:StationValue) { id = v[1].blob; name = v[2].string; owner = v[3].string; claimed = v[4].on; chip = v[5].string; model = v[6].string; version = v[7].string; build = v[8].int; up = Double(v[9].int); services = .init(rawValue:v[10].int); radios = .init(rawValue:v[11].int); places = v[12].int; role = .init(rawValue:v[13].int) ?? .guest; open = v[14].on }
}
struct StationStatus:Sendable,Equatable {
    struct Client:Sendable,Equatable,Identifiable { let id:String, rssi:Int, reach:StationReach, seconds:Int }
    struct Near:Sendable,Equatable,Identifiable { let id:String, name:String, rssi:Int, ago:Int, letters:Int, near:[(id:String,rssi:Int)]
        static func == (a:Near,b:Near) -> Bool { a.id == b.id && a.name == b.name && a.rssi == b.rssi && a.ago == b.ago && a.letters == b.letters && a.near.map(\.id) == b.near.map(\.id) } }
    /// Volts, a share of the battery and whether a cable feeds it. Nil on a board that cannot measure this.
    struct Power:Sendable,Equatable { let volts:Double, part:Int, cable:Bool }
    let up:Double, heap:Int, total:Int64, used:Int64, letters:Int, letterBytes:Int64, files:Int, fileBytes:Int64, into:Int64, out:Int64, warmth:Double?, power:Power?, woke:String, delivered:Int, relayed:Int, clients:[Client], near:[Near]
    init(_ v:StationValue) {
        up = Double(v[0].int); heap = v[1].int; total = Int64(v[3].int); used = Int64(v[4].int); letters = v[5].int; letterBytes = Int64(v[6].int); files = v[7].int; fileBytes = Int64(v[8].int); into = Int64(v[9].int); out = Int64(v[10].int)
        warmth = v[11] == .none ? nil : Double(v[11].int) / 10; power = v[12] == .none ? nil : .init(volts:Double(v[12][0].int) / 1000,part:v[12][1].int,cable:v[12][2].on); woke = v[13].string; delivered = v[14].int; relayed = v[15].int
        clients = v[16].rows(4).enumerated().map { at,c in .init(id:c[0].blob.isEmpty ? "\(at)" : c[0].blob.hex,rssi:c[1].int,reach:c[2].int == 1 ? .wifi : .bluetooth,seconds:c[3].int) }
        near = v[17].rows(6).map { n in .init(id:n[0].blob.hex,name:n[1].string,rssi:n[2].int,ago:n[3].int,letters:n[4].int,near:n[5].rows(2).map { ($0[0].blob.hex,$0[1].int) }) }
    }
}
struct StationConfig:Sendable,Equatable {
    var name:String, owner:String, ssid:String, pass:String, land:String, channel:Int, places:Int, mailPart:Int, services:StationServices, fleet:Data
    let turn:Int
    init(_ v:StationValue) { name = v[1].string; owner = v[2].string; ssid = v[3].string; pass = v[4].string; land = v[5].string; channel = v[6].int; places = v[7].int; mailPart = v[8].int; services = .init(rawValue:v[9].int); turn = v[10].int; fleet = v[11].blob }
    /// Only what is different goes over the line.
    func changes(from old:StationConfig) -> StationValue {
        var out:[StationValue] = []
        func add(_ key:Int,_ value:StationValue,_ same:Bool) { if !same { out += [.init(key),value] } }
        add(1,.text(name),name == old.name); add(2,.text(owner),owner == old.owner); add(3,.text(ssid),ssid == old.ssid); add(4,.text(pass),pass == old.pass); add(5,.text(land),land == old.land)
        add(6,.init(channel),channel == old.channel); add(7,.init(places),places == old.places); add(8,.init(mailPart),mailPart == old.mailPart); add(9,.init(services.rawValue),services == old.services); add(10,.bytes(fleet),fleet == old.fleet)
        return .list(out)
    }
    var fault:String? {
        if name.isEmpty || name.utf8.count > 32 { return meshText("The name needs 1 to 32 characters.") }
        if ssid.isEmpty || ssid.utf8.count > 32 { return meshText("The name of the network needs 1 to 32 characters.") }
        if pass.utf8.count < 8 || pass.utf8.count > 63 { return meshText("The password needs 8 to 63 characters.") }
        if services.isDisjoint(with:[.wifi,.bluetooth]) { return meshText("Leave Wi-Fi or Bluetooth on, or nobody can reach the station any more.") }
        return nil
    }
}
struct StationPerson:Sendable,Equatable,Identifiable { let id:Data, key:Data, role:StationRole, name:String, since:Double }
struct StationAsker:Sendable,Equatable,Identifiable { let id:Data, name:String, note:String, ago:Double }
struct StationFile:Sendable,Equatable,Identifiable { let id:Data, name:String, title:String, kind:String, size:Int64, sha:Data, flags:Int, mine:Bool; var open:Bool { flags & 1 != 0 }; var shared:Bool { flags & 2 != 0 } }
struct StationSlots:Sendable,Equatable { let running:String, build:Int, trial:Bool, other:String?, back:Bool, signs:Bool
    init(_ v:StationValue) { running = v[0].string; build = v[1].int; trial = v[2].on; other = v[3] == .none ? nil : v[3].string; back = v[4].on; signs = v[5].on } }

/// A station that this device knows.
struct Station:Codable,Identifiable,Sendable,Equatable {
    var card:StationCard, role = StationRole.guest, added = Date(), seen:Date? = nil
    /// The owner lets devices nearby see that it exists.
    var shown = false
    /// Who in StarMesh said that this is their station.
    var vouch:MeshPersonID?
    var blue:UUID?, chip = "", version = ""
    var id:String { card.id }
}
enum StationTrust:Sendable { case mine, verified, vouched, known, new
    var text:String { switch self { case .mine: meshText("Yours"); case .verified: meshText("Its owner is someone you verified"); case .vouched: meshText("Its owner is someone you know"); case .known: meshText("Same key as before"); case .new: meshText("New to you") } }
}

// MARK: What is said about stations through StarMesh

/// Every one of these is a letter: closed for one person, and it waits on the way when they are not there.
enum StationWord:Codable,Sendable {
    case look, here([StationCard])
    case ask(StationAsk)
    case answer(id:String,yes:Bool,card:StationCard)
    case invite(StationInvite)
    /// How far the other side is, and whether their device saw it or they said so.
    case step(invite:String,StationStep,seen:Bool)
    case revoke(invite:String)
}
struct StationAsk:Codable,Sendable,Equatable,Identifiable { let id:String, station:String, key:Data, name:String, note:String; var cellular = false, eid = "" }
/// Every state stands for itself. Having the code is not being installed, and being installed is not being connected.
enum StationStep:Int,Codable,Sendable,CaseIterable { case received, opened, installed, active, registered, connected }
struct StationInvite:Codable,Sendable,Equatable,Identifiable {
    enum What:Codable,Sendable,Equatable { case profile(Data,name:String), sim(network:String,code:String,confirm:String,service:String) }
    let id:String, card:StationCard, what:What, made:Date, until:Date
    var sim:Bool { if case .sim = what { true } else { false } }
}
/// An invitation as it lies here, sent or received.
struct StationPass:Codable,Sendable,Equatable,Identifiable {
    struct Mark:Codable,Sendable,Equatable { let at:Date, seen:Bool }
    let invite:StationInvite
    /// The other person.
    let person:MeshPersonID, name:String
    let mine:Bool
    var marks:[Int:Mark] = [:], revoked:Date?
    /// A delivery receipt is automatic. Other updates are shared only by request.
    var shareUpdates:Bool?
    var id:String { invite.id }
    func accepts(_ step:StationStep,seen:Bool) -> Bool {
        guard live, invite.sim || (step != .active && step != .registered) else { return false }
        return marks[step.rawValue].map { !$0.seen && seen } ?? true
    }
    var live:Bool { revoked == nil && invite.until > Date() }
    var step:StationStep? { marks.keys.max().flatMap(StationStep.init) }
}

/// Firmware for one kind of chip, as the tool on the computer packs it. The app checks that it is whole and for the right
/// chip. Whether the signature is good is decided by the station, which holds the key for that.
struct StationFirmware:Sendable,Equatable {
    let manifest:Data, sign:Data?, app:Data, chip:String, version:String, build:Int
    init?(_ data:Data) {
        guard data.count < 24_000_000, let all = StationValue.read(data), all.all.count == 6, all[0].string == "SMFW1", let said = StationValue.read(all[1].blob), said.all.count == 6, said[0].int == 1 else { return nil }
        manifest = all[1].blob; sign = all[2] == .none ? nil : all[2].blob; app = all[3].blob; chip = said[1].string; version = said[2].string; build = said[3].int
        guard ["esp32","esp32s3","esp32c3","esp32c6","esp32s31"].contains(chip),
              (1...32).contains(version.utf8.count), version.rangeOfCharacter(from:.controlCharacters) == nil,
              (1...Int(UInt32.max)).contains(build), (1...0x1A0000).contains(app.count),
              said[4].int == app.count, Data(SHA256.hash(data:app)) == said[5].blob,
              (sign == nil && all[5] == .none) || (sign?.count == 64 && all[5].blob.count == 64)
        else { return nil }
    }
}
