import UIKit

/// One ghost for incognito chats: an outline on the button, solid in the page.
@MainActor enum GhostMark {
    // Artwork on a 24-point grid. Rounded joins soften the hem.
    private static func body() -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to:.init(x:4.6,y:20.3))
        path.addLine(to:.init(x:4.6,y:10.9))
        path.addArc(withCenter:.init(x:12,y:10.9),radius:7.4,startAngle:.pi,endAngle:0,clockwise:true)
        path.addLine(to:.init(x:19.4,y:20.3))
        path.addLine(to:.init(x:16.9,y:18.7))
        path.addLine(to:.init(x:14.45,y:20.3))
        path.addLine(to:.init(x:12,y:18.7))
        path.addLine(to:.init(x:9.55,y:20.3))
        path.addLine(to:.init(x:7.1,y:18.7))
        path.close()
        path.lineJoinStyle = .round
        return path
    }
    private static func eyes(_ radius:CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        for x in [9.3,14.7] as [CGFloat] {
            path.append(UIBezierPath(arcCenter:.init(x:x,y:11.4),radius:radius,startAngle:0,endAngle:.pi * 2,clockwise:true))
        }
        return path
    }
    static let outline = image(24) { _ in
        let ghost = body()
        ghost.lineWidth = 1.5
        ghost.stroke()
        eyes(1.05).fill()
    }
    static func solid(_ side:CGFloat) -> UIImage {
        image(side) { context in
            let ghost = body()
            ghost.lineWidth = 1.7
            ghost.fill()
            ghost.stroke()
            context.setBlendMode(.clear)
            eyes(1.3).fill()
        }
    }
    private static func image(_ side:CGFloat,_ draw:(CGContext)->Void) -> UIImage {
        UIGraphicsImageRenderer(size:.init(width:side,height:side)).image { renderer in
            renderer.cgContext.scaleBy(x:side / 24,y:side / 24)
            draw(renderer.cgContext)
        }.withRenderingMode(.alwaysTemplate)
    }

    /// One value on a spring. Damping below one overshoots and comes back.
    struct Spring {
        var value:CGFloat, target:CGFloat, response:CGFloat, damping:CGFloat
        var velocity:CGFloat = 0
        mutating func step(_ dt:CGFloat) {
            let rate = 2 * CGFloat.pi / response
            velocity += (rate * rate * (target - value) - 2 * damping * rate * velocity) * dt
            value += velocity * dt
        }
        func settled(_ slack:CGFloat) -> Bool { abs(target - value) < slack && abs(velocity) < slack * 12 }
    }
    /// A soft body: longer along its path and thinner across it, its hem trailing.
    static func pose(velocity:CGVector,scale:CGFloat,hem:CGFloat,squash:CGFloat = 0) -> CGAffineTransform {
        let speed = hypot(velocity.dx,velocity.dy)
        let long = 1 + min(0.34,speed / 5200) + squash
        let angle = speed < 1 ? CGFloat.pi / 2 : atan2(velocity.dy,velocity.dx)
        return CGAffineTransform(a:1,b:0,c:hem,d:1,tx:0,ty:0)
            .concatenating(CGAffineTransform(rotationAngle:-angle))
            .concatenating(CGAffineTransform(scaleX:long * scale,y:scale / long))
            .concatenating(CGAffineTransform(rotationAngle:angle))
    }

    /// A poke. It squashes where it stands and jiggles back into shape.
    static func jiggle(_ ghost:UIView,from pull:CGPoint = .zero) {
        ghost.transform = .identity
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        var x = Spring(value:pull.x,target:0,response:0.30,damping:0.30)
        var y = Spring(value:pull.y,target:0,response:0.27,damping:0.32)
        var squash = Spring(value:pull == .zero ? -0.24 : 0,target:0,response:0.26,damping:0.24)
        var hem = Spring(value:0,target:0,response:0.24,damping:0.28)
        var poses:[NSValue] = []
        for frame in 0..<264 {
            if frame % 2 == 0 {
                let shape = pose(velocity:CGVector(dx:x.velocity,dy:y.velocity),scale:1,hem:hem.value,squash:squash.value)
                poses.append(NSValue(caTransform3D:CATransform3DMakeAffineTransform(shape.concatenating(.init(translationX:x.value,y:y.value)))))
            }
            x.step(1 / 240); y.step(1 / 240); squash.step(1 / 240)
            hem.target = max(-0.6,min(0.6,x.velocity / 900))
            hem.step(1 / 240)
        }
        poses.append(NSValue(caTransform3D:CATransform3DIdentity))
        let body = CAKeyframeAnimation(keyPath:"transform")
        body.values = poses
        body.duration = 1.1
        ghost.layer.add(body,forKey:"jiggle")
    }
}

/// The ghost on its way between the button and the page. Four springs move it one
/// frame at a time, so it can be sent back from wherever it is without a jump.
@MainActor final class GhostFlight {
    private let flyer:UIImageView
    private let small:CGFloat
    private var x, y, scale, hem:GhostMark.Spring
    private var link:CADisplayLink?
    private var last:CFTimeInterval = 0
    private var landed:(()->Void)?
    private(set) var homeward = false

    init(size:CGFloat,at start:CGPoint,small starts:Bool,in host:UIView) {
        flyer = UIImageView(image:GhostMark.solid(size))
        flyer.tintColor = TideTheme.ghost.color
        flyer.isAccessibilityElement = false
        flyer.bounds = CGRect(x:0,y:0,width:size,height:size)
        flyer.center = start
        small = 24 / size
        x = .init(value:start.x,target:start.x,response:0.4,damping:0.7)
        y = .init(value:start.y,target:start.y,response:0.3,damping:0.7)
        scale = .init(value:starts ? 24 / size : 1,target:1,response:0.36,damping:0.6)
        hem = .init(value:0,target:0,response:0.24,damping:0.32)
        host.addSubview(flyer)
        pose()
    }
    /// A new destination keeps the speed. Turning back is firmer than setting out.
    func head(to end:CGPoint,home:Bool,landed:@escaping ()->Void) {
        homeward = home
        self.landed = landed
        x.target = end.x; y.target = end.y; scale.target = home ? small : 1
        x.response = home ? 0.30 : 0.40; x.damping = home ? 0.88 : 0.66
        y.response = home ? 0.34 : 0.30; y.damping = home ? 0.90 : 0.60
        scale.response = home ? 0.30 : 0.36; scale.damping = home ? 0.92 : 0.5
        guard link == nil else { return }
        last = 0
        let link = CADisplayLink(target:Ticker { [weak self] in self?.step($0) },selector:#selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120)
        link.add(to:.main,forMode:.common)
        self.link = link
    }
    func cancel() {
        link?.invalidate()
        link = nil
        landed = nil
        flyer.removeFromSuperview()
    }
    private func step(_ now:CADisplayLink) {
        let elapsed = last == 0 ? 1 / 120 : min(1 / 20,now.targetTimestamp - last)
        last = now.targetTimestamp
        let pieces = max(1,Int((elapsed * 480).rounded()))
        for _ in 0..<pieces {
            let dt = CGFloat(elapsed) / CGFloat(pieces)
            x.step(dt); y.step(dt); scale.step(dt)
            hem.target = max(-0.7,min(0.7,x.velocity / 1500))
            hem.step(dt)
        }
        pose()
        guard x.settled(0.3), y.settled(0.3), scale.settled(0.006), homeward || hem.settled(0.015) else { return }
        let done = landed
        cancel()
        done?()
    }
    private func pose() {
        flyer.center = CGPoint(x:x.value,y:y.value)
        flyer.transform = GhostMark.pose(velocity:CGVector(dx:x.velocity,dy:y.velocity),scale:max(0.1,scale.value),hem:hem.value)
    }
    private final class Ticker:NSObject {
        let act:(CADisplayLink)->Void
        init(_ act:@escaping (CADisplayLink)->Void) { self.act = act }
        @objc func tick(_ link:CADisplayLink) { act(link) }
    }
}

/// The opening page of an incognito chat.
final class IncognitoIntro:UIStackView {
    let ghost = UIImageView(image:GhostMark.solid(36))
    private var words:[UIView] = []
    init(_ title:String,_ detail:String,more:@escaping ()->Void) {
        super.init(frame:.zero)
        axis = .vertical
        alignment = .center
        spacing = 8
        ghost.tintColor = TideTheme.ghost.color
        ghost.isAccessibilityElement = false
        let heading = label(title,.list)
        heading.font = UIFontMetrics(forTextStyle:.headline).scaledFont(for:.face(ofSize:18,weight:.semibold))
        heading.textAlignment = .center
        heading.accessibilityTraits.insert(.header)
        let body = label(detail,.caption,color:TideTheme.reply)
        body.font = .face(forTextStyle:.callout)
        body.textAlignment = .center
        body.numberOfLines = 0
        body.widthAnchor.constraint(lessThanOrEqualToConstant:350).isActive = true
        let link = UIButton(type:.system)
        link.setAttributedTitle(NSAttributedString(string:L10n.string("Learn more",table:.common),attributes:[
            .font:UIFont.face(forTextStyle:.subheadline),.foregroundColor:TideTheme.secondary.color,
            .underlineStyle:NSUnderlineStyle.single.rawValue]),for:.normal)
        link.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit).isActive = true
        link.addAction(UIAction { _ in more() },for:.touchUpInside)
        words = [heading,body,link]
        ([ghost] + words).forEach(addArrangedSubview)
        setCustomSpacing(20,after:ghost)
        ghost.isUserInteractionEnabled = true
        ghost.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(poke)))
        ghost.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pull(_:))))
    }
    required init(coder:NSCoder) { fatalError() }
    @objc private func poke() {
        TouchFeedback.shared.play(.detent)
        GhostMark.jiggle(ghost)
    }
    /// It gives less the further it is pulled, and springs home when let go.
    @objc private func pull(_ pan:UIPanGestureRecognizer) {
        let move = pan.translation(in:self)
        let distance = max(1,hypot(move.x,move.y))
        let give = 70 * (1 - 1 / (distance / 90 + 1))
        let offset = CGPoint(x:move.x / distance * give,y:move.y / distance * give)
        switch pan.state {
        case .began, .changed:
            ghost.layer.removeAnimation(forKey:"jiggle")
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            ghost.transform = GhostMark.pose(velocity:CGVector(dx:offset.x * 22,dy:offset.y * 22),scale:1,hem:-offset.x / 240)
                .concatenating(CGAffineTransform(translationX:offset.x,y:offset.y))
        case .ended, .cancelled, .failed:
            TouchFeedback.shared.play(.retract)
            GhostMark.jiggle(ghost,from:offset)
        default: break
        }
    }
    /// The words wait for the ghost, so the eye follows a single movement.
    func revealWords() {
        if words.allSatisfy({ $0.alpha == 1 }) { words.forEach { $0.alpha = 0 } }
        UIView.animate(withDuration:0.24,delay:0.18,options:[.curveEaseOut,.allowUserInteraction,.beginFromCurrentState]) {
            self.words.forEach { $0.alpha = 1 }
        }
    }
}
