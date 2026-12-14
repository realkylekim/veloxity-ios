import UIKit

/// Short movements for navigation. UIKit owns keyboard, menu and sheet interactions.
final class TideMotion: NSObject, UIViewControllerTransitioningDelegate {
    static let shared = TideMotion()

    static func crossfade(_ views: [UIView]) {
        for view in views {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = UIAccessibility.isReduceMotionEnabled ? TideTheme.reducedTransition : TideTheme.transition
            fade.timingFunction = CAMediaTimingFunction(controlPoints:0.23,1,0.32,1)
            view.layer.add(fade, forKey: "contentTransition")
        }
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PageTransition(entering: true, history: presented is HistoryController)
    }
    weak var interaction: UIPercentDrivenInteractiveTransition?
    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        interaction
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PageTransition(entering: false, history: dismissed is HistoryController)
    }
}

private final class PageTransition: NSObject, UIViewControllerAnimatedTransitioning {
    let entering: Bool
    private var animator: UIViewPropertyAnimator?
    let history: Bool
    init(entering: Bool, history: Bool) { self.entering = entering; self.history = history }

    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? TideTheme.reducedTransition : TideTheme.transition
    }
    func animateTransition(using context: UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: context).startAnimation()
    }
    func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let animator { return animator }
        let container = context.containerView
        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to),
              let next = context.viewController(forKey: .to) else {
            let fallback = UIViewPropertyAnimator(duration: 0, curve: .linear) {}
            fallback.addCompletion { _ in context.completeTransition(!context.transitionWasCancelled) }
            return fallback
        }
        to.frame = context.finalFrame(for: next)
        let leading: CGFloat = container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? 1 : -1
        // A pushed tool owns an opaque page. Moving that page as a whole
        // prevents the two navigation titles dissolving through one another.
        let room = context.viewController(forKey:entering ? .to : .from) as? NativeWorkspace
        let push = !UIAccessibility.isReduceMotionEnabled && room?.temporary == false
        let offset: CGAffineTransform
        if push { offset = CGAffineTransform(translationX:-leading * container.bounds.width,y:0) }
        else if UIAccessibility.isReduceMotionEnabled { offset = .identity }
        else { offset = CGAffineTransform(translationX:history ? leading * container.bounds.width * 0.30 : 0,y:history ? 0 : 14) }
        if entering {
            container.addSubview(to)
            to.alpha = push ? 1 : 0
            to.transform = offset
        } else {
            container.insertSubview(to, belowSubview: from)
        }
        let moving = entering ? to : from
        let animator = UIViewPropertyAnimator(duration: transitionDuration(using: context), controlPoint1: CGPoint(x: 0.22, y: 0.68),
                                              controlPoint2: CGPoint(x: 0.24, y: 1)) {
            moving.alpha = self.entering || push ? 1 : 0
            moving.transform = self.entering ? .identity : offset
        }
        animator.addCompletion { _ in
            let completed = !context.transitionWasCancelled
            context.completeTransition(completed)
            moving.alpha = 1
            moving.transform = .identity
        }
        self.animator = animator
        return animator
    }
    func animationEnded(_ transitionCompleted: Bool) { animator = nil }
}

/// A short confirmation emerging from the safe top edge. Use the active view
/// rather than a global window so resizes and concurrent scenes stay isolated.
final class TideNotice:UIVisualEffectView {
    private var expiry:Task<Void,Never>?
    static func show(_ title:String,symbol:String,in host:UIView) {
        host.subviews.compactMap { $0 as? TideNotice }.forEach { $0.expiry?.cancel(); $0.removeFromSuperview() }
        let notice = TideNotice(effect:glassMaterial())
        notice.isUserInteractionEnabled = false
        notice.accessibilityIdentifier = "actionNotice"
        notice.clipsToBounds = true
        notice.layer.cornerRadius = 22
        if UIAccessibility.isReduceTransparencyEnabled { notice.backgroundColor = TideTheme.button.color }
        let icon = UIImageView(image:UIImage(systemName:symbol))
        icon.tintColor = .systemGreen; icon.contentMode = .scaleAspectFit
        let message = label(title,.aside)
        message.font = .preferredFont(forTextStyle:.subheadline)
        let row = UIStackView(arrangedSubviews:[icon,message])
        row.spacing = 8; row.alignment = .center
        host.install(notice); notice.contentView.install(row)
        let safe = host.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            notice.topAnchor.constraint(equalTo:safe.topAnchor,constant:6),
            notice.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,constant:-32),
            notice.heightAnchor.constraint(greaterThanOrEqualToConstant:44),
            row.leadingAnchor.constraint(equalTo:notice.leadingAnchor,constant:16),
            row.trailingAnchor.constraint(equalTo:notice.trailingAnchor,constant:-16),
            row.topAnchor.constraint(greaterThanOrEqualTo:notice.topAnchor,constant:9),
            row.centerYAnchor.constraint(equalTo:notice.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant:22)
        ])
        host.layoutIfNeeded()
        let motion = !UIAccessibility.isReduceMotionEnabled
        let collapsed = motion ? CGAffineTransform(translationX:0,y:-min(30,safe.layoutFrame.minY)).scaledBy(x:0.7,y:0.6) : .identity
        notice.transform = collapsed; notice.alpha = 0
        UIView.animate(withDuration:motion ? 0.34 : 0.12,delay:0,usingSpringWithDamping:0.85,initialSpringVelocity:0,
                       options:[.allowUserInteraction,.beginFromCurrentState]) { notice.transform = .identity; notice.alpha = 1 }
        notice.expiry = Task { [weak notice] in
            try? await Task.sleep(for:.seconds(1.35))
            guard let notice, !Task.isCancelled else { return }
            UIView.animate(withDuration:0.17,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseOut]) {
                notice.transform = collapsed; notice.alpha = 0
            } completion: { _ in notice.removeFromSuperview() }
        }
    }
}

/// Slide only the content above the tab lens. The outgoing surface is a
/// short-lived UIKit snapshot, so the old editor and grid can be reused.
@MainActor final class TabMotion {
    private weak var bridge:UIView?
    private var moving:[UIView] = []
    private static let key = "workspace.tabTravel"

    static func travel(from:Int,to:Int,width:CGFloat,rtl:Bool,reduced:Bool) -> CGFloat {
        guard !reduced, from != to else { return 0 }
        let distance = min(width * 0.32, 160)
        return (to > from) != rtl ? distance : -distance
    }

    func cancel() {
        bridge?.removeFromSuperview()
        for item in moving { item.layer.removeAnimation(forKey:Self.key) }
        moving.removeAll()
    }

    func begin(in host:UIView,above bar:UIView?,below header:UIView? = nil,rail:DuoActionRail? = nil,from:Int,to:Int) -> (([UIView])->Void)? {
        cancel()
        guard from != to, host.window != nil, !host.bounds.isEmpty else { return nil }
        let reduced = UIAccessibility.isReduceMotionEnabled
        let travel = Self.travel(from:from,to:to,width:host.bounds.width,
                                 rtl:host.effectiveUserInterfaceLayoutDirection == .rightToLeft,reduced:reduced)
        // The canvas extends under the fixed controls all the way to the
        // home indicator. Feather only the moving pixels out before the lens.
        let rect = host.bounds
        let limit = bar.flatMap { $0.isHidden ? nil : $0.convert($0.bounds,to:host).minY }
        func fadeMask() -> UIView {
            let mask = UIView(frame:rect)
            let gradient = CAGradientLayer()
            gradient.frame = mask.bounds
            // The outgoing snapshot includes the Duo side controls. Exclude
            // that column before translating, including their glass shadows.
            if let rail { gradient.frame.size.width = max(0,rail.centerX - TideTheme.hit/2 - DuoActionRail.spacing) }
            let ink = UIColor.black.cgColor
            let top = min(rect.height, max(0,header.map { $0.convert($0.bounds,to:host).maxY } ?? 0))
            let end = min(rect.height,max(top,limit ?? rect.height))
            let feather = min(20,(end-top)/3)
            let start = max(top+feather,end-min(96,rect.height*0.16))
            let clear = UIColor.clear.cgColor
            gradient.colors = [header == nil ? ink : clear,ink,ink,clear]
            gradient.locations = [top,top+feather,start,end].map { NSNumber(value:Double($0/rect.height)) }
            mask.layer.addSublayer(gradient)
            return mask
        }
        let surface = UIView(frame:rect)
        surface.isUserInteractionEnabled = false
        surface.accessibilityElementsHidden = true
        surface.clipsToBounds = true
        // Defocus only the outgoing page. A material backdrop also tints
        // the empty canvas and draws a seam at the edges of the mask.
        let old = UIView(frame:rect)
        old.mask = fadeMask()
        surface.addSubview(old)
        if let sharp = host.snapshotView(afterScreenUpdates:false) {
            sharp.frame = old.bounds
            old.addSubview(sharp)
        }
        let soft: UIView?
        if !reduced, !UIAccessibility.isReduceTransparencyEnabled,
           let snapshot = host.snapshotView(afterScreenUpdates:false) {
            let plane = UIView(frame:old.bounds)
            snapshot.frame = plane.bounds
            plane.addSubview(snapshot)
            plane.layer.shouldRasterize = true
            plane.layer.rasterizationScale = 0.36
            plane.layer.magnificationFilter = .linear
            plane.alpha = 0
            old.addSubview(plane)
            soft = plane
        } else { soft = nil }
        return { [weak self,weak host] targets in
            guard let self, let host else { return }
            self.bridge = surface
            host.addSubview(surface)
            let duration = reduced ? TideTheme.reducedTransition : TideTheme.transition
            if !reduced {
                let slide = CABasicAnimation(keyPath:"transform.translation.x")
                slide.isAdditive = true
                slide.fromValue = travel
                slide.toValue = 0
                slide.duration = duration
                slide.timingFunction = CAMediaTimingFunction(controlPoints:0.28,0.48,0.23,1)
                self.moving = targets.filter { !$0.isHidden }
                let reveal = CAKeyframeAnimation(keyPath:"opacity")
                reveal.values = [0,0,1]
                reveal.keyTimes = [0,0.16,1]
                reveal.duration = duration
                reveal.timingFunctions = [CAMediaTimingFunction(name:.linear),CAMediaTimingFunction(name:.easeOut)]
                let group = CAAnimationGroup()
                group.animations = [slide,reveal]
                group.duration = duration
                for item in self.moving { item.layer.add(group,forKey:Self.key) }
            }
            if let soft {
                UIView.animate(withDuration:duration*0.33,delay:0,options:[.curveEaseIn,.allowUserInteraction]) {
                    soft.alpha = 1
                }
            }
            UIView.animate(withDuration:duration*0.60,delay:0,options:[.curveEaseOut,.allowUserInteraction]) {
                old.transform = CGAffineTransform(translationX:-travel,y:0)
                old.alpha = 0
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+duration) { [weak self] in
                guard let self, self.bridge === surface else { return }
                self.cancel()
            }
        }
    }
}

/// For surfaces that reuse one controller for multiple destinations. Keep the
/// live child under the finger. Never mutate the route until a pop commits.
@MainActor final class TidePageStack {
    private var parents:[UIView?] = []
    private weak var page:UIView?
    private var backdrop:UIView?
    private var shade = UIView()
    private var animator:UIViewPropertyAnimator?
    private var progress:CGFloat = 0
    private var direction:CGFloat = 1
    private var width:CGFloat = 1
    private var reduced = false
    private(set) var interacting = false
    var hasParent:Bool { parents.last.flatMap { $0 } != nil }
    var busy:Bool { interacting || animator != nil }

    func reset() {
        cancel()
        parents.removeAll()
    }
    func cancel() {
        animator?.stopAnimation(true)
        animator = nil
        if let page {
            page.transform = .identity
            page.alpha = 1
        }
        backdrop?.removeFromSuperview()
        shade.removeFromSuperview()
        backdrop = nil
        page = nil
        interacting = false
    }
    private func mount(_ view:UIView) -> Bool {
        guard let container = view.superview, let parent = parents.last ?? nil,
              view.window != nil, view.bounds.width > 0 else { return false }
        page = view
        direction = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        width = view.bounds.width
        reduced = UIAccessibility.isReduceMotionEnabled
        let base = UIView(frame:view.frame)
        base.clipsToBounds = true
        base.backgroundColor = TideTheme.paper.color
        base.isUserInteractionEnabled = true
        base.accessibilityElementsHidden = true
        parent.transform = .identity
        parent.frame = base.bounds
        base.addSubview(parent)
        shade.frame = base.bounds
        shade.backgroundColor = .black
        base.addSubview(shade)
        let shadow = UIView(frame:CGRect(x:direction > 0 ? width : -width,y:0,width:width,height:view.bounds.height))
        shadow.layer.shadowPath = UIBezierPath(rect:shadow.bounds).cgPath
        shadow.layer.shadowOpacity = 0.18
        shadow.layer.shadowRadius = 10
        base.addSubview(shadow)
        container.insertSubview(base,belowSubview:view)
        backdrop = base
        return true
    }
    private func move(_ amount:CGFloat) {
        guard let page,let backdrop else { return }
        progress = min(1,max(0,amount))
        let remainder = 1-progress
        page.alpha = reduced ? remainder : 1
        page.transform = CGAffineTransform(translationX:reduced ? 0 : direction*width*progress,y:0)
        backdrop.subviews.first?.transform = CGAffineTransform(translationX:reduced ? 0 : -direction*width*0.25*remainder,y:0)
        backdrop.subviews.last?.transform = CGAffineTransform(translationX:-direction*width*remainder,y:0)
        backdrop.subviews.last?.alpha = reduced ? 0 : remainder
        shade.alpha = reduced ? 0 : 0.16*remainder
    }
    func push(_ view:UIView) {
        cancel()
        let snapshot = view.window == nil ? nil : view.snapshotView(afterScreenUpdates:false)
        parents.append(snapshot)
        if parents.count > 5 { parents[parents.count-6] = nil }
        guard mount(view) else { return }
        move(1)
        settle(commit:false,velocity:0,back:{})
    }
    func pop(_ view:UIView,back:@escaping ()->Void) {
        if interacting { return }
        cancel()
        guard mount(view) else {
            _ = parents.popLast()
            back()
            return
        }
        move(0)
        interacting = true
        settle(commit:true,velocity:0,back:back)
    }
    func drive(_ gesture:UIPanGestureRecognizer,in view:UIView,back:@escaping ()->Void) {
        guard let container = view.superview else { cancel(); return }
        if gesture.state == .began {
            guard !interacting else { return }
            cancel()
            guard mount(view) else { return }
            interacting = true
        }
        guard interacting, animator == nil else { return }
        guard width == view.bounds.width else { cancel(); return }
        let speed = gesture.velocity(in:container).x*direction
        move(gesture.translation(in:container).x*direction/width)
        switch gesture.state {
        case .ended,.cancelled,.failed:
            let finish = gesture.state == .ended && Self.completes(progress,speed:speed,width:width)
            settle(commit:finish,velocity:speed,back:back)
        default: break
        }
    }
    static func completes(_ fraction:CGFloat,speed:CGFloat,width:CGFloat) -> Bool {
        fraction > 0.025 && speed > -480 && fraction + speed*0.16/max(1,width) > 0.45
    }
    private func settle(commit:Bool,velocity:CGFloat,back:@escaping ()->Void) {
        let target:CGFloat = commit ? 1 : 0
        let delta = target-progress
        let initial = abs(delta) < 0.01 ? 0 : max(-2,min(6,velocity/(width*delta)))
        let spring = UISpringTimingParameters(dampingRatio:1,initialVelocity:CGVector(dx:initial,dy:0))
        let motion = UIViewPropertyAnimator(duration:reduced ? 0.14 : 0.22+0.15*abs(delta),timingParameters:spring)
        animator = motion
        motion.addAnimations { [weak self] in self?.move(target) }
        motion.addCompletion { [weak self] _ in
            guard let self else { return }
            self.animator = nil
            UIView.performWithoutAnimation {
                self.cancel()
                if commit {
                    _ = self.parents.popLast()
                    back()
                    TouchFeedback.shared.play(.retract,velocity:velocity,distance:abs(delta)*self.width)
                }
            }
        }
        motion.startAnimation()
    }
}
