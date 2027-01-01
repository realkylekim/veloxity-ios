import CoreGraphics
import Foundation

/// What changed in a picture, as a few pieces. A blinking cursor and a clock in the opposite corner stay two small pieces
/// and do not become everything between them.
struct ScreenDamage:Equatable,Sendable {
    static let most = 8
    private(set) var parts:[CGRect] = []
    /// Everything, however large the picture is by then.
    private(set) var whole = false
    var isEmpty:Bool { parts.isEmpty && !whole }
    static var all:Self { var one = Self(); one.whole = true; return one }

    mutating func add(_ area:CGRect) {
        guard !whole, !area.isNull, !area.isEmpty else { return }
        guard !area.isInfinite else { self = .all; return }
        var new = area.integral
        // A piece that costs little more together with another one becomes one with it. What grew may now touch others.
        while let at = parts.firstIndex(where:{ Self.better($0,new) }) { new = new.union(parts.remove(at:at)) }
        parts.append(new)
        if parts.count > Self.most { join() }
    }
    mutating func add(_ other:Self) { if other.whole { self = .all } else { for part in other.parts { add(part) } } }
    /// The pieces inside a picture of this size.
    func inside(_ size:CGSize) -> [CGRect] {
        let bounds = CGRect(origin:.zero,size:size)
        guard !bounds.isEmpty else { return [] }
        return whole ? [bounds] : parts.map { $0.intersection(bounds) }.filter { !$0.isNull && !$0.isEmpty }
    }
    private static func area(_ one:CGRect) -> CGFloat { one.width * one.height }
    /// Each piece costs a call of its own, worth about 4096 pixels.
    private static func better(_ a:CGRect,_ b:CGRect) -> Bool { area(a.union(b)) <= area(a) + area(b) + 4096 }
    private mutating func join() {
        var best = (0,1,CGFloat.infinity)
        for a in parts.indices { for b in parts.indices where b > a {
            let more = Self.area(parts[a].union(parts[b])) - Self.area(parts[a]) - Self.area(parts[b])
            if more < best.2 { best = (a,b,more) }
        } }
        let two = parts.remove(at:best.1), one = parts.remove(at:best.0)
        add(one.union(two))
    }
}
