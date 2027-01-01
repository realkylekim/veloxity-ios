import UIKit

/// Carries a window on after a finger let go of it, with the speed the finger had. A finger can take it again at any moment.
@MainActor final class SeamGlide:NSObject {
    private var spring:SeamPlan.Spring?, clock:CADisplayLink?, last = 0.0, move:((CGRect)->Void)?, done:(()->Void)?
    private(set) var id:UInt32 = 0
    var runs:Bool { clock != nil }
    func go(_ id:UInt32,from:CGRect,to:CGRect,_ velocity:CGPoint,move:@escaping (CGRect)->Void,done:@escaping ()->Void) {
        stop(); self.id = id; var next = SeamPlan.Spring(from,velocity:velocity); next.target = to; spring = next; self.move = move; self.done = done; last = CACurrentMediaTime()
        let clock = CADisplayLink(target:self,selector:#selector(tick(_:))); clock.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120); clock.add(to:.main,forMode:.common); self.clock = clock
    }
    @objc private func tick(_ clock:CADisplayLink) {
        guard var spring else { stop(); return }
        let more = spring.step(clock.targetTimestamp - last); last = clock.targetTimestamp; self.spring = spring
        if more { move?(spring.frame) } else { move?(spring.target); let end = done; stop(); end?() }
    }
    func stop() { clock?.invalidate(); clock = nil; spring = nil; move = nil; done = nil }
}

/// The lines a window holds on to while it is moved: the middle of the room, and the edges of the others.
final class SeamGuides:UIView {
    private var lines:[CALayer] = [], now:[SeamPlan.Line] = []
    init() { super.init(frame:.zero); isUserInteractionEnabled = false; isAccessibilityElement = false }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ next:[SeamPlan.Line]) {
        guard next != now else { return }
        if next.contains(where:{ !now.contains($0) }) { TouchFeedback.shared.play(.traitTick) }
        now = next; for one in lines { one.removeFromSuperlayer() }
        lines = next.map { line in let one = CALayer(); one.backgroundColor = TideTheme.controlAccent.color.withAlphaComponent(0.75).cgColor; one.frame = line.vertical ? CGRect(x:line.at - 0.5,y:0,width:1,height:bounds.height) : CGRect(x:0,y:line.at - 0.5,width:bounds.width,height:1); layer.addSublayer(one); return one }
    }
}
