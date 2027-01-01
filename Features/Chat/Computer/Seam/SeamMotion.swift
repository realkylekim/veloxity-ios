import CoreGraphics

extension SeamPlan {
    /// A guide runs through the moving edge or centre, in field coordinates.
    struct Line:Equatable,Sendable {
        let vertical:Bool, at:CGFloat
    }

    /// Keep one per drag. Each sample is the unsnapped frame under the finger.
    struct Pull {
        var plan:SeamPlan
        private var across:CGFloat?, down:CGFloat?
        init(_ plan:SeamPlan) { self.plan = plan }

        /// Start resisting at the room edge, without jerking a partly hidden window back on touch down.
        func rubber(_ frame:CGRect,from start:CGRect? = nil) -> CGRect {
            func bend(_ value:CGFloat,_ low:CGFloat,_ high:CGFloat,_ length:CGFloat) -> CGFloat {
                let edge = min(max(low,value),max(low,high)), distance = value - edge
                return edge + distance * 0.55 / (1 + abs(distance) * 0.55 / max(1,min(96,length * 0.22)))
            }
            let room = plan.room, bounds = start.map { room.union($0) } ?? room
            let x = bend(frame.minX,bounds.minX,bounds.maxX - frame.width,room.width)
            let y = bend(frame.minY,bounds.minY,bounds.maxY - frame.height,room.height)
            return CGRect(origin:CGPoint(x:x,y:y),size:frame.size)
        }

        /// A guide survives three extra points of travel, only while its source still exists.
        mutating func magnet(_ frame:CGRect,_ others:[CGRect],reach:CGFloat = 9) -> (frame:CGRect,lines:[Line]) {
            let room = plan.room, gap = SeamPlan.gap
            func align(_ vertical:Bool,_ held:CGFloat?) -> (origin:CGFloat?,line:Line?) {
                let origin = vertical ? frame.minX : frame.minY, length = vertical ? frame.width : frame.height
                var best:CGFloat?, line:Line?, distance = CGFloat.infinity
                func tryLine(_ edge:CGFloat,_ offset:CGFloat) {
                    let target = edge - offset, delta = abs(target - origin)
                    let same = held == target
                    guard delta <= reach + (same ? min(3,reach / 3) : 0) else { return }
                    if best == nil || same || (best != held && delta < distance) {
                        best = target; distance = delta; line = Line(vertical:vertical,at:edge)
                    }
                }
                func guides(_ other:CGRect,beside:Bool) {
                    let near = vertical ? other.minX : other.minY, far = vertical ? other.maxX : other.maxY
                    tryLine(near,0); tryLine(far,length); tryLine((near + far) / 2,length / 2)
                    if beside { tryLine(near - gap,length); tryLine(far + gap,0) }
                }
                guides(room,beside:false)
                for other in others where !other.isEmpty && other.intersects(room) { guides(other,beside:true) }
                return (best,line)
            }
            let x = align(true,across), y = align(false,down)
            across = x.origin; down = y.origin
            let at = CGPoint(x:across ?? frame.minX,y:down ?? frame.minY)
            return (CGRect(origin:at,size:frame.size),[x.line,y.line].compactMap { $0 })
        }
    }

    /// A single sample has no previous guide to favour.
    func magnet(_ frame:CGRect,_ others:[CGRect],reach:CGFloat = 9) -> (frame:CGRect,lines:[Line]) {
        var pull = Pull(self)
        return pull.magnet(frame,others,reach:reach)
    }

    /// Sum the travel at 0.994 per millisecond. Cap the vector so diagonal throws travel no farther.
    private func projected(_ frame:CGRect,_ velocity:CGPoint) -> CGRect {
        let rate:CGFloat = 0.994, speed = hypot(velocity.x,velocity.y)
        guard speed.isFinite, speed > 0 else { return frame }
        let limit = min(360,max(room.width,room.height) * 0.45)
        let time = min(rate / (1000 * (1 - rate)),limit / speed)
        return frame.offsetBy(dx:velocity.x * time,dy:velocity.y * time)
    }

    func land(_ frame:CGRect,_ velocity:CGPoint,_ others:[CGRect] = [],rtl:Bool = false) -> CGRect {
        keep(magnet(projected(frame,velocity),others).frame,rtl:rtl)
    }

    /// A deliberate throw must reach that edge. A diagonal flick should just coast.
    func throwSpot(_ frame:CGRect,_ velocity:CGPoint) -> Spot? {
        let to = projected(frame,velocity), speed:CGFloat = 1200
        if abs(velocity.x) >= max(speed,abs(velocity.y) * 1.2), fold == nil || !stacks {
            if velocity.x < 0, to.minX <= room.minX { return .left }
            if velocity.x > 0, to.maxX >= room.maxX { return .right }
        }
        if abs(velocity.y) >= max(speed,abs(velocity.x) * 1.2), fold == nil || stacks {
            if velocity.y < 0, to.minY <= room.minY { return .top }
            if velocity.y > 0, to.maxY >= room.maxY { return .bottom }
        }
        return nil
    }

    /// Change the target in flight without replacing any of the four dock springs.
    struct Spring {
        private var x:DockSpring, y:DockSpring, w:DockSpring, h:DockSpring
        init(_ frame:CGRect,velocity:CGPoint = .zero) {
            x = DockSpring(frame.minX); y = DockSpring(frame.minY)
            w = DockSpring(frame.width); h = DockSpring(frame.height)
            x.v = velocity.x; y.v = velocity.y
        }
        var frame:CGRect { CGRect(x:x.x,y:y.x,width:w.x,height:h.x) }
        var velocity:CGPoint { CGPoint(x:x.v,y:y.v) }
        var sizeVelocity:CGSize { CGSize(width:w.v,height:h.v) }
        var target:CGRect {
            get { CGRect(x:x.to,y:y.to,width:w.to,height:h.to) }
            set { x.to = newValue.minX; y.to = newValue.minY; w.to = newValue.width; h.to = newValue.height }
        }
        /// Seconds since the last tick. A long suspension should finish the move immediately.
        @discardableResult mutating func step(_ seconds:Double) -> Bool {
            if seconds >= 1 { snap(); return false }
            let dt = seconds.isFinite ? max(0,CGFloat(seconds)) : 0
            let left = x.step(dt,625,1), top = y.step(dt,625,1), wide = w.step(dt,625,1), tall = h.step(dt,625,1)
            return left || top || wide || tall
        }
        mutating func snap() { x.snap(); y.snap(); w.snap(); h.snap() }
    }
}
