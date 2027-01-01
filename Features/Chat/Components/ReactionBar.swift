import UIKit
import ImageIO

/// Reactions above a lifted message. Timing and geometry follow Telegram's bar:
/// it grows out of its tail, its emoji spring in by distance from that tail,
/// a held emoji swells over half a second, and a chosen one arcs to its badge.
final class ReactionBar: UIView {
    static let height: CGFloat = 46, gap: CGFloat = 15
    private static let item: CGFloat = 36, spacing: CGFloat = 8, inset: CGFloat = 6, hold = 0.5
    private let container = UIVisualEffectView()
    private let capsule = UIVisualEffectView(effect:glassMaterial())
    private let large = UIVisualEffectView(effect:glassMaterial())
    private let small = UIVisualEffectView(effect:glassMaterial())
    private(set) var buttons: [ReactionButton] = []
    private let marks: UIView
    private let selected: Int?
    private let choose: (Int,Bool) -> Void
    private var highlighted: Int?
    private var tail: CGFloat = 23
    private var tailTrailing = false
    private var holding: Timer?
    private var sample: (point:CGPoint,time:CFTimeInterval)?
    private var fired = false, settled = true

    init(selected:String?,choose:@escaping (Int,Bool) -> Void) {
        self.choose = choose
        self.selected = selected.flatMap(LocalTurn.reactions.firstIndex(of:))
        marks = UIView()
        super.init(frame:.zero)
        if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
            // One container lets the tail drops melt into the capsule.
            let group = UIGlassContainerEffect()
            group.spacing = 6
            container.effect = group
        }
        addSubview(container)
        for glass in [small,large,capsule] {
            container.contentView.addSubview(glass)
            glass.clipsToBounds = true
            glass.layer.cornerCurve = .continuous
            if #available(iOS 26,*) { glass.cornerConfiguration = .capsule() }
            glass.contentView.backgroundColor = TideTheme.button.color.withAlphaComponent(glass.effect == nil ? 1 : 0.5)
        }
        marks.backgroundColor = TideTheme.controlAccent.color.withAlphaComponent(0.26)
        marks.isHidden = self.selected == nil
        marks.isUserInteractionEnabled = false
        addSubview(marks)
        for (index,emoji) in LocalTurn.reactions.enumerated() {
            let button = ReactionButton(index:index,emoji:emoji)
            button.accessibilityIdentifier = "react-\(index)"
            if index == self.selected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in self?.choose(index,false) },for:.touchUpInside)
            buttons.append(button)
            addSubview(button)
        }
        let press = UILongPressGestureRecognizer(target:self,action:#selector(handle(_:)))
        press.minimumPressDuration = 0
        addGestureRecognizer(press)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
    }
    required init?(coder:NSCoder) { fatalError() }

    private var count: CGFloat { CGFloat(buttons.count) }
    private var fullWidth: CGFloat { count*Self.item+(count-1)*Self.spacing+2*Self.inset }

    func place(above bubble:CGRect,in area:CGRect) {
        guard highlighted == nil, settled else { return }
        let size = CGSize(width:fullWidth,height:Self.height)
        tailTrailing = bubble.midX < area.midX
        // Reach past the corner of the bubble that faces the screen centre.
        let wanted = tailTrailing ? bubble.maxX-size.width+22 : bubble.minX-26
        let x = min(area.maxX-size.width,max(area.minX,wanted))
        frame = CGRect(x:x,y:bubble.minY-Self.gap-size.height,width:size.width,height:size.height)
        let point = tailTrailing ? min(frame.maxX-23,bubble.maxX-4) : max(frame.minX+23,bubble.minX+4)
        tail = min(size.width-23,max(23,point-frame.minX))
        arrange(nil)
    }

    private func drops() -> (CGRect,CGRect) {
        let big = CGRect(x:tail-8,y:Self.height-8,width:16,height:16)
        let little = CGRect(x:tailTrailing ? big.maxX-3 : big.minX-5,y:big.maxY+2,width:8,height:8)
        return (big,little)
    }

    /// Slots for the current highlight: one grows by half, the rest share what
    /// remains, and the total width never changes.
    private func slots(_ focus:Int?) -> [CGRect] {
        let picked = floor(Self.item*1.5)
        let total = count*Self.item+(count-1)*Self.spacing
        let rest = floor((total-picked-(count-1)*Self.spacing)/(count-1))
        var x = Self.inset
        return buttons.indices.map { index in
            let side = focus == nil ? Self.item : index == focus ? picked : rest
            var slot = CGRect(x:x,y:(Self.height-side)/2,width:side,height:side)
            if index == focus {
                // The preview is twice as large and stands on the bar's floor.
                let full = Self.item*2
                slot = CGRect(x:slot.midX-full/2,y:(Self.height-Self.item)/2+Self.item+2-full,width:full,height:full)
            }
            x += side+Self.spacing
            return slot
        }
    }

    private func arrange(_ focus:Int?) {
        container.frame = bounds
        let floorHeight = focus == nil ? Self.height : floor(Self.height*0.9)
        capsule.frame = CGRect(x:0,y:Self.height-floorHeight,width:bounds.width,height:floorHeight)
        let (big,little) = drops()
        large.frame = big
        small.frame = little
        if #unavailable(iOS 26) {
            for glass in [capsule,large,small] { glass.layer.cornerRadius = glass.bounds.height/2 }
        }
        for (button,slot) in zip(buttons,slots(focus)) {
            button.bounds.size = CGSize(width:Self.item,height:Self.item)
            button.center = CGPoint(x:slot.midX,y:slot.midY)
            let chosen = button.index == selected && button.index != focus
            let scale = slot.width/Self.item*(chosen ? 0.8 : 1)
            button.transform = CGAffineTransform(scaleX:scale,y:scale)
        }
        if let selected {
            let slot = slots(focus)[selected]
            marks.bounds.size = CGSize(width:Self.item+2,height:Self.item+2)
            marks.layer.cornerRadius = (Self.item+2)/2
            marks.center = CGPoint(x:slot.midX,y:slot.midY)
            marks.alpha = focus == selected ? 0 : 1
            let scale = min(1,slot.width/Self.item)
            marks.transform = CGAffineTransform(scaleX:scale,y:scale)
        }
    }

    // Telegram's damping of 88 and 104 at stiffness 900 and mass 5.
    private static let bounce: CGFloat = 0.656, growth: CGFloat = 0.775

    func animateIn() {
        settled = false
        let final = capsule.frame
        let start = CGRect(x:min(max(0,tail-final.height/2),final.width-final.height),y:0,width:final.height,height:final.height)
        for drop in [large,small] {
            drop.transform = CGAffineTransform(scaleX:0.01,y:0.01)
            UIView.animate(withDuration:0.4,delay:0,usingSpringWithDamping:Self.bounce,initialSpringVelocity:0,options:[.allowUserInteraction]) {
                drop.transform = .identity
            }
        }
        capsule.frame = start
        capsule.transform = CGAffineTransform(scaleX:0.01,y:0.01)
        UIView.animate(withDuration:0.2,delay:0.06,options:[.curveEaseInOut,.allowUserInteraction]) { self.capsule.transform = .identity }
        UIView.animate(withDuration:0.5,delay:0.07,usingSpringWithDamping:Self.growth,initialSpringVelocity:0,options:[.allowUserInteraction]) {
            self.capsule.bounds.size = final.size
            self.capsule.center = CGPoint(x:final.midX,y:final.midY)
        } completion: { _ in self.settled = true }
        for button in buttons {
            let rest = button.transform
            let delay = 0.07+abs(button.center.x-tail)/max(1,bounds.width)*0.3
            button.transform = rest.scaledBy(x:0.01,y:0.01)
            button.reaction.play(after:delay)
            UIView.animate(withDuration:0.4,delay:delay,usingSpringWithDamping:Self.bounce,initialSpringVelocity:0,options:[.allowUserInteraction]) {
                button.transform = rest
            }
        }
        if selected != nil {
            marks.alpha = 0
            UIView.animate(withDuration:0.2,delay:0.2,options:[.allowUserInteraction]) { self.marks.alpha = 1 }
        }
    }

    func animateOut() {
        holding?.invalidate()
        isUserInteractionEnabled = false
        UIView.animate(withDuration:0.2,delay:0,options:[.beginFromCurrentState]) { self.alpha = 0 }
    }

    private func index(at point:CGPoint,reach:CGFloat) -> Int? {
        guard bounds.insetBy(dx:-6,dy:-reach).contains(point) else { return nil }
        return buttons.indices.min { abs(buttons[$0].center.x-point.x) < abs(buttons[$1].center.x-point.x) }
    }

    private func highlight(_ next:Int?,duration:Double = 0.18,curve:UIView.AnimationOptions = .curveEaseInOut,tick:Bool = true) {
        guard next != highlighted else { return }
        highlighted = next
        if let next {
            if tick { TouchFeedback.shared.play(.detent) }
            bringSubviewToFront(buttons[next])
            buttons[next].reaction.play()
        }
        let reduce = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration:reduce ? 0 : duration,delay:0,options:[curve,.beginFromCurrentState,.allowUserInteraction]) {
            self.arrange(reduce ? nil : next)
            for button in self.buttons { button.alpha = reduce && next != nil && button.index != next ? 0.5 : 1 }
        }
    }

    /// A finger that came from the message, or from the command list.
    func trackOutside(_ point:CGPoint,live:Bool,ended:Bool) {
        guard !fired else { return }
        let next = index(at:point,reach:highlighted == nil ? 6 : 26)
        if ended {
            if let next, next == highlighted { fired = true; choose(next,false) } else { highlight(nil) }
        } else { highlight(live ? next : nil) }
    }

    @objc private func handle(_ gesture:UILongPressGestureRecognizer) {
        let point = gesture.location(in:self)
        guard !fired else { return }
        switch gesture.state {
        case .began:
            guard let next = index(at:point,reach:8) else { return }
            highlight(next,duration:Self.hold,curve:.curveLinear)
            // Holding still for the whole swell sends the large version.
            holding = .scheduledTimer(withTimeInterval:Self.hold,repeats:false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.fired else { return }
                    self.fired = true
                    self.choose(next,true)
                }
            }
        case .changed:
            let next = index(at:point,reach:26)
            if next != highlighted { holding?.invalidate(); highlight(next) }
        case .ended:
            holding?.invalidate()
            if let next = index(at:point,reach:26), next == highlighted { fired = true; choose(next,false) }
            else { highlight(nil,duration:0.3) }
        default:
            holding?.invalidate()
            highlight(nil,duration:0.3)
        }
    }

    @objc private func hover(_ gesture:UIHoverGestureRecognizer) {
        guard holding?.isValid != true, !fired else { return }
        let live = gesture.state == .began || gesture.state == .changed
        highlight(live ? index(at:gesture.location(in:self),reach:4) : nil,tick:false)
    }

    /// Lifts the chosen emoji out of the bar so it outlives the overlay.
    func extract(_ index:Int,into canvas:UIView,large:Bool) -> ReactionFlight {
        let button = buttons[index]
        let layer = button.layer.presentation() ?? button.layer
        let frame = convert(layer.frame,to:canvas)
        let flight = ReactionFlight(index:index,large:large)
        flight.frame = frame
        canvas.addSubview(flight)
        button.isHidden = true
        return flight
    }
}

/// A chosen emoji on its way from the bar to the message.
final class ReactionFlight: UIView {
    private let icon: ReactionIcon
    private let large: Bool

    init(index:Int,large:Bool) {
        icon = ReactionIcon(index)
        self.large = large
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        icon.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        addSubview(icon)
    }
    required init?(coder:NSCoder) { fatalError() }

    /// The rise and fall of a thrown object, sampled the way Telegram samples it.
    static func arc(from start:CGPoint,to end:CGPoint,elevation:CGFloat = 30) -> [CGPoint] {
        let steps = 10
        let middle = CGPoint(x:(start.x+end.x)/2,y:start.y-elevation)
        let denominator = (start.x-middle.x)*(start.x-end.x)*(middle.x-end.x)
        return (0..<steps).map { step in
            let k = CGFloat(step)/CGFloat(steps-1)
            let x = start.x+(end.x-start.x)*k
            // Nearly vertical throws have no parabola in x. Curve in time instead.
            guard abs(denominator) > 400 else {
                let lift = 4*k*(1-k)*elevation
                return CGPoint(x:x,y:start.y+(end.y-start.y)*k-lift)
            }
            let a = (end.x*(middle.y-start.y)+middle.x*(start.y-end.y)+start.x*(end.y-middle.y))/denominator
            let b = (start.x*start.x*(middle.y-end.y)+end.x*end.x*(start.y-middle.y)+middle.x*middle.x*(end.y-start.y))/denominator
            let c = start.y-a*start.x*start.x-b*start.x
            return CGPoint(x:x,y:a*x*x+b*x+c)
        }
    }

    func fly(to badge:ReactionIcon) {
        guard let canvas = superview else { return }
        icon.frame = bounds
        let holder = badge.superview
        holder?.transform = CGAffineTransform(scaleX:0.01,y:0.01)
        badge.alpha = 0
        func target() -> CGPoint? { badge.window == nil ? nil : holder.map { canvas.convert($0.center,from:$0.superview) } }
        guard let end = target() else { holder?.transform = .identity; badge.alpha = 1; removeFromSuperview(); return }
        let landed = badge.bounds.width > 0 ? badge.bounds.width : 24
        // Keep a large reaction fully on screen beside the edge it lands on.
        var big = end
        if large { big.x = min(canvas.bounds.width-66,max(66,end.x)) }
        let destination = large ? big : end
        let duration = 0.2
        icon.play()
        let move = CAKeyframeAnimation(keyPath:"position")
        move.values = Self.arc(from:center,to:destination).map { NSValue(cgPoint:$0) }
        move.duration = duration
        move.calculationMode = .linear
        layer.add(move,forKey:"flight")
        center = destination
        UIView.animate(withDuration:duration,delay:0,options:[.curveLinear]) {
            let side = self.large ? 120 : landed
            self.bounds.size = CGSize(width:side,height:side)
        }
        UIView.animate(withDuration:0.2,delay:0.15,options:[.curveEaseOut]) { holder?.transform = .identity }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in
            guard let self, self.superview != nil else { return }
            ReactionBurst.play(icon.index,at:destination,in:canvas,large:large)
        }
        func land() {
            TouchFeedback.shared.play(.reaction)
            badge.alpha = 1
            badge.play()
            removeFromSuperview()
        }
        guard large else {
            DispatchQueue.main.asyncAfter(deadline:.now()+duration) { land() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+duration) { TouchFeedback.shared.play(.reaction) }
        // Hold the large emoji through one play, then pour it into the badge.
        DispatchQueue.main.asyncAfter(deadline:.now()+1.7) { [weak self] in
            guard let self, self.superview != nil else { badge.alpha = 1; return }
            let home = target() ?? destination
            UIView.animate(withDuration:0.16,delay:0,options:[.curveEaseInOut]) {
                self.center = home
                self.bounds.size = CGSize(width:landed,height:landed)
            } completion: { _ in
                ReactionBurst.play(self.icon.index,at:home,in:canvas,large:false)
                land()
            }
        }
    }
}

/// Small copies of the emoji thrown around the place it landed.
enum ReactionBurst {
    @MainActor static func play(_ index:Int,at point:CGPoint,in canvas:UIView,large:Bool) {
        guard !UIAccessibility.isReduceMotionEnabled, let image = ReactionIcon.still(index)?.cgImage else { return }
        let stage = CALayer()
        canvas.layer.addSublayer(stage)
        let amount = large ? 14 : 7
        let longest = large ? 1.15 : 0.8
        CATransaction.begin()
        CATransaction.setCompletionBlock { stage.removeFromSuperlayer() }
        for piece in 0..<amount {
            let particle = CALayer()
            let side = CGFloat.random(in:large ? 22...40 : 11...17)
            particle.contents = image
            particle.contentsGravity = .resizeAspect
            particle.bounds.size = CGSize(width:side,height:side)
            particle.position = point
            particle.opacity = 0
            stage.addSublayer(particle)
            let angle = (CGFloat(piece)+CGFloat.random(in:-0.3...0.3))/CGFloat(amount)*2 * .pi - .pi/2
            let reach = CGFloat.random(in:large ? 80...150 : 24...44)
            let fall: CGFloat = large ? 46 : 15
            let peak = CGPoint(x:point.x+cos(angle)*reach,y:point.y+sin(angle)*reach)
            let path = UIBezierPath()
            path.move(to:point)
            path.addQuadCurve(to:CGPoint(x:peak.x+cos(angle)*reach*0.16,y:peak.y+fall),controlPoint:peak)
            let move = CAKeyframeAnimation(keyPath:"position")
            move.path = path.cgPath
            move.timingFunction = CAMediaTimingFunction(controlPoints:0.12,0.72,0.35,1)
            let scale = CAKeyframeAnimation(keyPath:"transform.scale")
            scale.values = [0.1,1.1,0.92,0.2]
            scale.keyTimes = [0,0.28,0.62,1]
            let fade = CAKeyframeAnimation(keyPath:"opacity")
            fade.values = [0,1,1,0]
            fade.keyTimes = [0,0.08,0.64,1]
            let turn = CABasicAnimation(keyPath:"transform.rotation")
            turn.fromValue = 0
            turn.toValue = CGFloat.random(in:-0.7...0.7)
            let group = CAAnimationGroup()
            group.animations = [move,scale,fade,turn]
            group.duration = Double.random(in:longest*0.78...longest)
            particle.add(group,forKey:"burst")
        }
        CATransaction.commit()
    }
}

// Animated Noto Emoji by Google, CC BY 4.0. See Settings → Veloxity.
/// One animated emoji. The bar, the flight and the badge draw the same artwork.
final class ReactionIcon: UIImageView {
    let index: Int
    private var playback: Task<Void,Never>?
    private static let cache: NSCache<NSNumber,UIImage> = {
        let cache = NSCache<NSNumber,UIImage>()
        cache.totalCostLimit = 14 * 1024 * 1024
        return cache
    }()
    private static var stills: [Int:UIImage] = [:]

    init(_ index:Int) {
        self.index = index
        super.init(frame:.zero)
        contentMode = .scaleAspectFit
        isUserInteractionEnabled = false
        image = Self.still(index)
    }
    required init?(coder:NSCoder) { fatalError() }

    static func still(_ index:Int) -> UIImage? {
        if let ready = stills[index] { return ready }
        guard let bytes = NSDataAsset(name:"Reaction\(index)")?.data,
              let source = CGImageSourceCreateWithData(bytes as CFData,nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                  kCGImageSourceThumbnailMaxPixelSize:216] as CFDictionary) else { return nil }
        let image = UIImage(cgImage:frame)
        stills[index] = image
        return image
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { playback?.cancel(); stopAnimating() }
    }

    func play(after delay:Double = 0) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        playback?.cancel()
        playback = Task { [weak self,index] in
            let key = NSNumber(value:index)
            let start = CACurrentMediaTime()
            let animation: UIImage
            if let hit = Self.cache.object(forKey:key) { animation = hit }
            else {
                guard let bytes = NSDataAsset(name:"Reaction\(index)")?.data,
                      let decoded = await ReactionButton.decode(bytes) else { return }
                animation = decoded
                Self.cache.setObject(decoded,forKey:key,cost:(decoded.images?.count ?? 1)*108*108*4)
            }
            let wait = delay-(CACurrentMediaTime()-start)
            if wait > 0 { try? await Task.sleep(for:.seconds(wait)) }
            guard !Task.isCancelled, let self, window != nil, let frames = animation.images else { return }
            stopAnimating()
            animationImages = frames
            animationDuration = animation.duration
            animationRepeatCount = 1
            startAnimating()
        }
    }
}

// Decode a single pass at display resolution, never six full-size animations.
final class ReactionButton: UIButton {
    let index: Int
    let reaction: ReactionIcon

    init(index:Int,emoji:String) {
        self.index = index
        reaction = ReactionIcon(index)
        super.init(frame:.zero)
        accessibilityLabel = emoji
        clipsToBounds = false
        reaction.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        reaction.frame = bounds
        addSubview(reaction)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        reaction.frame = bounds.insetBy(dx:1,dy:1)
    }
    nonisolated static func decode(_ bytes:Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData,nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                       kCGImageSourceThumbnailMaxPixelSize:108,
                       kCGImageSourceShouldCacheImmediately:true] as CFDictionary
        var frames = [UIImage]()
        for i in 0..<CGImageSourceGetCount(source) {
            guard !Task.isCancelled, let frame = CGImageSourceCreateThumbnailAtIndex(source,i,options) else { return nil }
            frames.append(UIImage(cgImage:frame))
        }
        guard frames.count > 1 else { return nil }
        return UIImage.animatedImage(with:frames,duration:Double(frames.count)*0.03)
    }
}
