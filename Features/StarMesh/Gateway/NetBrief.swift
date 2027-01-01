import Foundation

/// What the app hands to the tunnel. The tunnel is a process of its own and goes on when iOS closes the app, so it needs
/// everything at the beginning. It holds secrets shared with people, and rests where keys rest.
struct NetBrief:Codable,Sendable {
    static let name = "tunnel brief", part = "tunnel"
    var label:String, sight:MeshPolicy.Sight, wish:NetWish
    var trust:[MeshPersonID:Bool], known:[MeshPersonID:Data], blocked:Set<MeshPersonID>
    var bluetooth:Bool
    static func read(_ vault:any MeshVault = MeshKeychain()) -> NetBrief? { vault.read(name).flatMap { MeshCode.open(NetBrief.self,$0) } }
    func write(_ vault:any MeshVault = MeshKeychain()) { vault.write(Self.name,MeshCode.pack(self)) }
}
enum NetMessage { static let report = Data([1]), again = Data([2]) }
