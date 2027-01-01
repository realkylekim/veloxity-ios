import UIKit

/// How a window stands on the stage: where its middle is, how small it is, and how far it is turned away.
struct StagePose:Equatable {
    /// The middle on the field, and how far the middle of its whole group lies from there. The group turns as one piece.
    var x:CGFloat, y:CGFloat, share:CGFloat = 1, tilt:CGFloat = 0, pivot:CGFloat = 0, depth:CGFloat = 0, alpha:CGFloat = 1
    static let most:CGFloat = 0.42, eye:CGFloat = 340
    var flat:StagePose { StagePose(x:x,y:y,share:share,alpha:alpha) }
    /// Turned around the middle of the group and seen from in front. What lies further back in it is a little smaller, so that
    /// a group has a depth of its own. All of it ends up in one plane again, or windows would cut through each other.
    var transform:CATransform3D {
        guard abs(tilt) > 0.0005 || share != 1 else { return CATransform3DIdentity }
        var one = CATransform3DMakeScale(share,share,1)
        guard abs(tilt) > 0.0005 else { return one }
        var eye = CATransform3DIdentity; eye.m34 = -1 / Self.eye
        one = CATransform3DConcat(one,CATransform3DMakeTranslation(-pivot,0,-depth * abs(tilt) / Self.most))
        one = CATransform3DConcat(one,CATransform3DMakeRotation(tilt,0,1,0)); one = CATransform3DConcat(one,eye)
        one = CATransform3DConcat(one,CATransform3DMakeTranslation(pivot,0,0))
        one.m13 = 0; one.m23 = 0; one.m33 = 1; one.m43 = 0
        return one
    }
}

/// Moves windows between the room and the side of the stage. Each has springs of its own that keep their speed, so whatever is
/// under way can be turned round, and a finger can take it over. One clock drives all of them, and it stops when they rest.
@MainActor final class StageEngine:NSObject {
    struct Feel { var stiff:CGFloat, damp:CGFloat
        static let travel = Feel(stiff:190,damp:0.88), hand = Feel(stiff:900,damp:0.96), light = Feel(stiff:340,damp:0.86)
    }
    private struct Spring {
        var at:CGFloat, speed:CGFloat = 0
        mutating func step(_ to:CGFloat,_ time:CGFloat,_ feel:Feel,_ fine:CGFloat) -> Bool {
            let drag = 2 * feel.damp * sqrt(feel.stiff); var left = time
            while left > 0 { let dt = min(left,1 / 240); speed += ((to - at) * feel.stiff - speed * drag) * dt; at += speed * dt; left -= dt }
            guard abs(to - at) < fine, abs(speed) < fine * 12 else { return true }
            at = to; speed = 0; return false
        }
    }
    private struct Body { var springs:[Spring], to:StagePose, feel:Feel, moves = true, apply:(StagePose)->Void, done:(()->Void)?
        var now:StagePose { StagePose(x:springs[0].at,y:springs[1].at,share:max(0.01,springs[2].at),tilt:springs[3].at,pivot:springs[4].at,depth:springs[5].at,alpha:min(1,max(0,springs[6].at))) }
    }
    private static let fine:[CGFloat] = [0.15,0.15,0.0006,0.001,0.3,0.3,0.004]
    private var bodies:[String:Body] = [:], clock:CADisplayLink?, last = 0.0
    /// While all windows are shown at once somebody else moves them.
    var paused = false { didSet { if paused { stop() } } }
    var moved:(()->Void)?, rested:(()->Void)?
    var runs:Bool { clock != nil }

    private static func list(_ one:StagePose) -> [CGFloat] { [one.x,one.y,one.share,one.tilt,one.pivot,one.depth,one.alpha] }
    func pose(_ id:String) -> StagePose? { bodies[id]?.now }
    func goal(_ id:String) -> StagePose? { bodies[id]?.to }
    /// `from` only counts for something that is not here yet.
    func go(_ id:String,from:@autoclosure ()->StagePose,to:StagePose,_ feel:Feel = .travel,speed:CGPoint? = nil,still:Bool = false,apply:@escaping (StagePose)->Void,done:(()->Void)? = nil) {
        var one = bodies[id] ?? Body(springs:Self.list(from()).map { Spring(at:$0) },to:to,feel:feel,apply:apply,done:done)
        one.to = to; one.feel = feel; one.apply = apply; one.done = done; one.moves = true
        if let speed { one.springs[0].speed = speed.x; one.springs[1].speed = speed.y }
        if still { one.springs = Self.list(to).map { Spring(at:$0) }; one.moves = false; bodies[id] = one; apply(to); done?(); moved?(); return }
        bodies[id] = one; run()
    }
    func drop(_ id:String) { bodies[id] = nil; if bodies.isEmpty { stop() } }
    func clear() { bodies = [:]; stop() }
    private func run() {
        guard clock == nil, !paused else { return }
        let made = CADisplayLink(target:Beat(self),selector:#selector(Beat.tick(_:))); made.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120)
        last = 0; made.add(to:.main,forMode:.common); clock = made; StageMeter.shared.begin()
    }
    private func stop() { guard let clock else { return }; clock.invalidate(); self.clock = nil; StageMeter.shared.end() }
    fileprivate func tick(_ link:CADisplayLink) {
        let time = last == 0 ? link.duration : min(0.05,link.targetTimestamp - last); last = link.targetTimestamp
        let began = CACurrentMediaTime(); var alive = false, ended:[()->Void] = []
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for id in Array(bodies.keys) {
            guard var one = bodies[id], one.moves else { continue }
            let to = Self.list(one.to); var more = false
            for n in to.indices { more = one.springs[n].step(to[n],time,one.feel,Self.fine[n]) || more }
            one.moves = more; if !more, let done = one.done { ended.append(done); one.done = nil }
            bodies[id] = one; one.apply(one.now); alive = alive || more
        }
        moved?()
        CATransaction.commit()
        for one in ended { one() }
        StageMeter.shared.frame(link,CACurrentMediaTime() - began)
        if !alive, !bodies.values.contains(where:\.moves) { stop(); rested?() }
    }
    /// A clock holds on to whoever it calls, so it calls this instead.
    private final class Beat:NSObject { weak var engine:StageEngine?; init(_ engine:StageEngine) { self.engine = engine }; @objc func tick(_ link:CADisplayLink) { if let engine { MainActor.assumeIsolated { engine.tick(link) } } else { link.invalidate() } } }
}

/// How evenly the stage moves. Only counted in builds for development, and only while something moves.
@MainActor final class StageMeter {
    static let shared = StageMeter()
    /// A line for whoever measures. Nothing in the app that people get.
    static func note(_ text:@autoclosure ()->String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DOT_METER"] != nil { NSLog("stage %@",text()) }
        #endif
    }
    private(set) var frames = 0, late = 0, longest = 0.0, work = 0.0, most = 0.0
    private var last = 0.0
    func begin() { frames = 0; late = 0; longest = 0; work = 0; most = 0; last = 0 }
    func frame(_ link:CADisplayLink,_ spent:Double) {
        #if DEBUG
        frames += 1; work += spent; most = max(most,spent)
        if last > 0 { let gap = link.timestamp - last; longest = max(longest,gap); if gap > link.duration * 1.5 { late += 1 } }
        last = link.timestamp
        #endif
    }
    func end() {
        #if DEBUG
        guard frames > 5, ProcessInfo.processInfo.environment["DOT_METER"] != nil else { return }
        NSLog("stage %d frames, %d late, longest %.1f ms, our work %.2f ms on average and %.2f ms at most",frames,late,longest * 1000,work / Double(frames) * 1000,most * 1000)
        #endif
    }
}
