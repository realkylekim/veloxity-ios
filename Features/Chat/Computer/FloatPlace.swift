import UIKit

/// Where the small window was put: at which side, how far from the nearer end of it, and how wide.
/// Kept as a distance from an end, so it stays there when the keyboard comes or the device is turned.
struct FloatRest:Codable,Equatable {
    var right = true, low = true
    var away:CGFloat = 0
    /// Nothing until somebody chooses a size.
    var width:CGFloat?
    /// Pushed out over the side, with only its handle left.
    var stashed = false
    static func load(_ key:String = "computer.float.rest") -> FloatRest {
        var kept = UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(FloatRest.self,from:$0) } ?? FloatRest()
        kept.stashed = false
        return kept
    }
    func save(_ key:String = "computer.float.rest") { if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data,forKey:key) } }
}

/// The room a small window has, and where in it a throw ends.
struct FloatRoom:Equatable {
    var screen:CGRect, area:CGRect
    /// Height for one of width of the picture.
    var shape:CGFloat
    static let handle:CGFloat = 22, snap:CGFloat = 52

    private var unit:CGFloat { min(300,screen.width * 0.52) / max(1,(shape / 0.68).squareRoot()) }
    var most:CGFloat { max(60,min(area.width,area.height * 0.62 / shape,640)) }
    var least:CGFloat { min(most,shape > 1 ? 84 : 132) }
    var usual:CGFloat { min(most,max(least,unit)) }
    var large:CGFloat { min(most,unit * 1.6) }
    func width(_ wish:CGFloat?) -> CGFloat { min(most,max(least,wish ?? usual)) }
    func size(_ width:CGFloat) -> CGSize { CGSize(width:width,height:width * shape) }
    /// Gives way less and less beyond the smallest and the largest size.
    func stretch(_ width:CGFloat) -> CGFloat {
        width > most ? most + SpatialSpring1D.rubberBand(width - most,limit:90) : width < least ? least + SpatialSpring1D.rubberBand(width - least,limit:44) : width
    }
    /// The same at the top and at the bottom. The sides are open, that is where it can be put away.
    func give(_ y:CGFloat,_ height:CGFloat) -> CGFloat {
        let top = area.minY + height / 2, low = max(top,area.maxY - height / 2)
        return y < top ? top + SpatialSpring1D.rubberBand(y - top,limit:70) : y > low ? low + SpatialSpring1D.rubberBand(y - low,limit:70) : y
    }
    func frame(_ rest:FloatRest,avoiding others:[CGRect] = []) -> CGRect {
        let size = size(width(rest.width)), low = max(area.minY,area.maxY - size.height)
        let y = min(low,max(area.minY,rest.low ? low - rest.away : area.minY + rest.away))
        func at(_ right:Bool,_ y:CGFloat) -> CGRect { CGRect(origin:CGPoint(x:right ? area.maxX - size.width : area.minX,y:y),size:size) }
        let home = at(rest.right,y), full = others.map { $0.insetBy(dx:-10,dy:-10) }
        if !rest.stashed, full.contains(where:{ $0.intersects(home) }) {
            // The nearest free place at this side, then at the other.
            for right in [rest.right,!rest.right] {
                var ways:[CGFloat] = [y]
                for other in full { ways.append(other.minY - size.height); ways.append(other.maxY) }
                ways = ways.filter { $0 >= area.minY && $0 <= low }
                ways.sort { abs($0 - y) < abs($1 - y) }
                for way in ways {
                    let place = at(right,way)
                    if !full.contains(where:{ $0.insetBy(dx:0.5,dy:0.5).intersects(place) }) { return place }
                }
            }
        }
        guard rest.stashed else { return home }
        return home.offsetBy(dx:rest.right ? screen.maxX + 8 - home.minX : screen.minX - 8 - home.maxX,dy:0)
    }
    /// Whether a window let go here is meant to go out over the side. It has to be over the edge already, so a throw across the screen ends at the edge.
    func leaves(_ frame:CGRect,_ speed:CGFloat) -> Bool {
        let end = frame.offsetBy(dx:speed * 0.16,dy:0), share = frame.width * 0.38
        return frame.minX < screen.minX - 10 && end.minX < screen.minX - share || frame.maxX > screen.maxX + 10 && end.maxX > screen.maxX + share
    }
    func land(_ frame:CGRect,_ speed:CGPoint,_ before:FloatRest) -> FloatRest {
        var rest = before
        rest.stashed = leaves(frame,speed.x)
        let size = size(width(rest.width)), x = SpatialSpring1D.project(position:frame.midX,velocity:speed.x,decelerationRate:0.996), y = SpatialSpring1D.project(position:frame.midY,velocity:speed.y,decelerationRate:0.994)
        rest.right = rest.stashed ? frame.midX > screen.midX : x > screen.midX
        let low = max(area.minY,area.maxY - size.height), top = min(low,max(area.minY,y - size.height / 2))
        rest.low = top > (area.minY + low) / 2
        rest.away = rest.low ? low - top : top - area.minY
        // Close to a corner it goes all the way.
        if rest.away < Self.snap { rest.away = 0 }
        return rest
    }
}

/// Everything about the shape of the panel that moves: its frame, and how much it is a small window, the whole screen, or put away.
struct PanelPose:Equatable {
    var frame:CGRect, small:CGFloat = 0, full:CGFloat = 0, away:CGFloat = 0
    func near(_ other:PanelPose) -> Bool {
        abs(frame.midX - other.frame.midX) < 0.5 && abs(frame.midY - other.frame.midY) < 0.5 && abs(frame.width - other.frame.width) < 0.5 && abs(frame.height - other.frame.height) < 0.5 && small == other.small && full == other.full && away == other.away
    }
}
/// Springs that can be caught, turned round and sent elsewhere at any moment, and keep the speed they have.
struct PanelMotion {
    private var parts:[SpatialSpring1D] = (0..<7).map { index in
        var part = SpatialSpring1D(value:0,target:0,stiffness:220,damping:24)
        if index < 4 { part.restEpsilon = 0.25; part.velocityEpsilon = 6 } else { part.restEpsilon = 0.003; part.velocityEpsilon = 0.05 }
        return part
    }
    private static func list(_ pose:PanelPose) -> [CGFloat] { [pose.frame.midX,pose.frame.midY,pose.frame.width,pose.frame.height,pose.small,pose.full,pose.away] }
    var pose:PanelPose {
        let v = parts.map(\.value), wide = max(1,v[2]), tall = max(1,v[3])
        return PanelPose(frame:CGRect(x:v[0] - wide / 2,y:v[1] - tall / 2,width:wide,height:tall),small:min(1,max(0,v[4])),full:min(1,max(0,v[5])),away:min(1,max(0,v[6])))
    }
    var settled:Bool { parts.allSatisfy(\.isSettled) }
    mutating func tune(response:CGFloat,ratio:CGFloat) {
        for index in parts.indices { let ratio = index < 4 ? ratio : 1; parts[index].stiffness = pow(2 * .pi / response,2); parts[index].damping = 4 * .pi * ratio / response }
    }
    mutating func aim(_ pose:PanelPose) { for (index,value) in Self.list(pose).enumerated() { parts[index].target = value } }
    mutating func snap(_ pose:PanelPose) { for (index,value) in Self.list(pose).enumerated() { parts[index].snap(to:value) } }
    /// Held by a hand: the frame does as it is told, the rest goes on.
    mutating func hold(_ frame:CGRect) { for (index,value) in Self.list(PanelPose(frame:frame)).prefix(4).enumerated() { parts[index].snap(to:value) } }
    mutating func push(_ speed:CGPoint,tall:CGFloat = 0) { parts[0].velocity = speed.x; parts[1].velocity = speed.y; parts[3].velocity = tall }
    mutating func step(_ time:CGFloat) { for index in parts.indices { parts[index].step(dt:time) } }
}
