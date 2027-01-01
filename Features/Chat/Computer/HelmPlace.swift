import CoreGraphics
import Foundation

/// Where the control of a computer floats: at one side, at a height. It is the same place whatever it has grown into.
struct HelmPlace:Codable,Equatable {
    var right = true
    /// 0 at the top of the room, 1 at the bottom. It starts where a thumb is.
    var height:CGFloat = 0.82
    private static let key = "computer.helm"
    static func load() -> HelmPlace { UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(HelmPlace.self,from:$0) } ?? HelmPlace() }
    func save() { if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data,forKey:Self.key) } }

    /// It grows away from its side, and up or down from where it was held.
    func frame(_ size:CGSize,in room:CGRect,middle:Bool = false) -> CGRect {
        let size = CGSize(width:min(size.width,room.width),height:min(size.height,room.height))
        let at = room.minY + 26 + max(0,room.height - 52) * min(1,max(0,height))
        let y = min(room.maxY - size.height,max(room.minY,at - size.height / 2))
        return CGRect(x:middle ? room.midX - size.width / 2 : right ? room.maxX - size.width : room.minX,y:y,width:size.width,height:size.height)
    }
    /// Where it comes to rest when it is let go: carried on by its speed, and then to the nearer side.
    static func land(_ middle:CGPoint,_ speed:CGPoint,in room:CGRect) -> HelmPlace {
        func far(_ speed:CGFloat) -> CGFloat { speed * 0.18 }
        let x = middle.x + far(speed.x), y = middle.y + far(speed.y)
        return HelmPlace(right:x > room.midX,height:min(1,max(0,(y - room.minY - 26) / max(1,room.height - 52))))
    }
}
