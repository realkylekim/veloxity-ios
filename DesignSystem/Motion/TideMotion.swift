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

    /// The one way into a page and back out of it: the page comes in from the
    /// trailing side, the one beneath it gives way, and a pull from the
    /// leading edge returns.
    static let depth:CGFloat = 0.25
    static func shade(_ traits:UITraitCollection) -> CGFloat { traits.userInterfaceStyle == .dark ? 0.46 : 0.14 }
    static func spring(_ velocity:CGFloat = 0) -> UISpringTimingParameters {
        UISpringTimingParameters(dampingRatio:1,initialVelocity:CGVector(dx:velocity,dy:0))
    }
    static func duration(_ distance:CGFloat = 1) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? TideTheme.reducedTransition : 0.28 + 0.2 * abs(distance)
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PageTransition(entering:true)
    }
    fileprivate(set) weak var interaction: UIPercentDrivenInteractiveTransition?
    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        interaction
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PageTransition(entering:false)
    }
}

/// A page that may be showing something deeper than its first level. The pull
/// back belongs to that level until it is closed.
@MainActor protocol PageLevels:UIViewController {
    var holdsReturn:Bool { get }
    /// The page left without its own back button.
    func returned()
}

extension UIViewController {
    /// Makes this controller a page that is entered and left like every other.
    func asPage() -> Self {
        modalPresentationStyle = .fullScreen
        transitioningDelegate = TideMotion.shared
        return self
    }
    /// Nothing inside this page still has a level of its own to go back from.
    var canReturn:Bool {
        if presentedViewController != nil { return false }
        if let levels = self as? PageLevels, levels.holdsReturn { return false }
        if let stack = self as? UINavigationController, stack.viewControllers.count > 1 { return false }
        return children.allSatisfy { $0.viewIfLoaded?.window == nil || $0.canReturn }
    }
}

/// A pull that starts at the leading edge. It takes no touch from anywhere else.
final class PageReturnPan:UIPanGestureRecognizer,UIGestureRecognizerDelegate {
    static let edge:CGFloat = 32
    private weak var page:UIViewController?
    private let drive:((PageReturnPan)->Void)?
    private let ready:()->Bool
    private var driver:UIPercentDrivenInteractiveTransition?

    /// Without `drive` the pull dismisses the presented page.
    init(_ page:UIViewController,ready:@escaping ()->Bool = { true },drive:((PageReturnPan)->Void)? = nil) {
        self.page = page
        self.ready = ready
        self.drive = drive
        super.init(target:nil,action:nil)
        addTarget(self,action:#selector(pulled))
        delegate = self
        maximumNumberOfTouches = 1
    }
    static func attach(to page:UIViewController) {
        guard page.view.gestureRecognizers?.contains(where:{ $0 is PageReturnPan }) != true else { return }
        page.view.addGestureRecognizer(PageReturnPan(page,ready:{ [weak page] in
            page?.presentingViewController != nil && page?.transitioningDelegate === TideMotion.shared && page?.isBeingDismissed == false
        }))
    }
    private var forward:CGFloat { view?.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }

    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        guard let view, let page, ready(), page.canReturn else { return false }
        let x = touch.location(in:view).x
        guard (forward > 0 ? x : view.bounds.width - x) <= Self.edge else { return false }
        var hit = touch.view
        while let node = hit, node !== view {
            if node is UISlider || node is UISwitch { return false }
            hit = node.superview
        }
        return true
    }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        let speed = velocity(in:view)
        return speed.x * forward > abs(speed.y) * 1.25
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer || other is UISwipeGestureRecognizer
    }
    @objc private func pulled() {
        if let drive { drive(self); return }
        guard let page else { return }
        let width = max(1,page.view.bounds.width)
        let progress = min(1,max(0,translation(in:page.view.window).x * forward / width))
        switch state {
        case .began:
            page.view.endEditing(true)
            let driver = UIPercentDrivenInteractiveTransition()
            self.driver = driver
            TideMotion.shared.interaction = driver
            page.dismiss(animated:true) { [weak page] in
                if let page, page.presentingViewController == nil { (page as? PageLevels)?.returned() }
            }
            TideMotion.shared.interaction = nil
        case .changed: driver?.update(progress)
        case .ended,.cancelled,.failed:
            let speed = velocity(in:page.view.window).x * forward
            let finish = state == .ended && TidePageStack.completes(progress,speed:speed,width:width)
            if finish { TouchFeedback.shared.play(.retract,velocity:speed,distance:(1 - progress) * width) }
            driver?.completionCurve = .easeOut
            if finish { driver?.finish() } else { driver?.cancel() }
            driver = nil
        default: break
        }
    }
}

private final class PageTransition: NSObject, UIViewControllerAnimatedTransitioning {
    let entering: Bool
    private var animator: UIViewPropertyAnimator?
    init(entering: Bool) { self.entering = entering }

    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { TideMotion.duration() }
    func animateTransition(using context: UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: context).startAnimation()
    }
    func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let animator { return animator }
        let container = context.containerView
        let to = context.view(forKey:.to), from = context.view(forKey:.from)
        guard let page = entering ? to : from, let owner = context.viewController(forKey:entering ? .to : .from) else {
            let fallback = UIViewPropertyAnimator(duration: 0, curve: .linear) {}
            fallback.addCompletion { _ in context.completeTransition(!context.transitionWasCancelled) }
            return fallback
        }
        let under = entering ? from : to
        if let to, let next = context.viewController(forKey:.to) {
            // Whatever held this page before, the frame below has to decide its size.
            to.translatesAutoresizingMaskIntoConstraints = true
            to.frame = context.finalFrame(for:next)
            if entering { container.addSubview(to) } else if let from { container.insertSubview(to,belowSubview:from) }
        }
        let reduced = UIAccessibility.isReduceMotionEnabled
        let forward:CGFloat = container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let away = reduced ? CGAffineTransform.identity : CGAffineTransform(translationX:forward * container.bounds.width,y:0)
        // Only a page that fills the screen gives way. A card stays where it is.
        let yields = !reduced && under?.frame == container.bounds
        let aside = yields ? CGAffineTransform(translationX:-forward * container.bounds.width * TideMotion.depth,y:0) : .identity
        let shade = UIView(frame:container.bounds)
        shade.backgroundColor = .black
        shade.isUserInteractionEnabled = false
        container.insertSubview(shade,belowSubview:page)
        let dim = reduced ? 0 : TideMotion.shade(container.traitCollection)
        // The moving page keeps the shape of the screen it came from.
        let curved = !reduced && container.traitCollection.userInterfaceIdiom == .phone
        let clipped = page.clipsToBounds, radius = page.layer.cornerRadius, curve = page.layer.cornerCurve
        if curved {
            page.clipsToBounds = true
            page.layer.cornerCurve = .continuous
            page.layer.cornerRadius = 40
        }
        func place(open:Bool) {
            page.transform = open ? .identity : away
            page.alpha = open || !reduced ? 1 : 0
            under?.transform = open ? aside : .identity
            shade.alpha = open ? dim : 0
        }
        place(open:!entering)
        let animator = UIViewPropertyAnimator(duration:transitionDuration(using:context),timingParameters:TideMotion.spring())
        animator.addAnimations { place(open:self.entering) }
        animator.addCompletion { _ in
            let completed = !context.transitionWasCancelled
            shade.removeFromSuperview()
            under?.transform = .identity
            page.transform = .identity
            page.alpha = 1
            if curved {
                page.clipsToBounds = clipped
                page.layer.cornerRadius = radius
                page.layer.cornerCurve = curve
            }
            if self.entering, completed { PageReturnPan.attach(to:owner) }
            context.completeTransition(completed)
        }
        self.animator = animator
        return animator
    }
    func animationEnded(_ transitionCompleted: Bool) { animator = nil }
}

/// For surfaces that reuse one controller for multiple destinations. Keep the
/// live child under the finger. Never mutate the route until a pop commits.
///
/// Controls that belong to every level, such as the tab bar, are kept: they stay
/// where they are while the pages change under them.
@MainActor final class TidePageStack {
    private struct Level {
        let view:UIView
        let kept:[UIView]
    }
    private var parents:[Level?] = []
    private var kept:[UIView] = []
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
    /// Forgets the levels that were closed without their own way back.
    func trim(to depth:Int) {
        while parents.count > depth { parents.removeLast() }
    }
    func cancel() {
        animator?.stopAnimation(true)
        animator = nil
        if let page {
            page.transform = .identity
            page.alpha = 1
        }
        for control in kept { control.transform = .identity }
        kept = []
        backdrop?.removeFromSuperview()
        shade.removeFromSuperview()
        backdrop = nil
        page = nil
        interacting = false
    }
    private func mount(_ view:UIView) -> Bool {
        guard let container = view.superview, let level = parents.last ?? nil,
              view.window != nil, view.bounds.width > 0, level.view.bounds.size == view.bounds.size else { return false }
        let parent = level.view
        page = view
        direction = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        width = view.bounds.width
        reduced = UIAccessibility.isReduceMotionEnabled
        // A cross-fade shows both pages where they are, so nothing needs holding.
        kept = reduced ? [] : level.kept.filter { $0.isDescendant(of:view) }
        for patch in parent.subviews where patch is Patch { patch.isHidden = reduced }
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
        for control in kept { control.transform = CGAffineTransform(translationX:-direction*width*progress,y:0) }
        backdrop.subviews.first?.transform = CGAffineTransform(translationX:reduced ? 0 : -direction*width*TideMotion.depth*remainder,y:0)
        backdrop.subviews.last?.transform = CGAffineTransform(translationX:-direction*width*remainder,y:0)
        backdrop.subviews.last?.alpha = reduced ? 0 : remainder
        shade.alpha = reduced ? 0 : TideMotion.shade(page.traitCollection)*remainder
    }
    func push(_ view:UIView,keeping controls:[UIView] = []) {
        cancel()
        let snapshot = view.window == nil ? nil : view.snapshotView(afterScreenUpdates:false)
        let held = controls.filter { !$0.isHidden && $0.alpha > 0 && $0.isDescendant(of:view) }
        parents.append(snapshot.map { picture in
            // The picture has them too. Paint them out, or they would slide away under the real ones.
            for control in held { picture.addSubview(Patch(control.convert(control.bounds,to:view))) }
            return Level(view:picture,kept:held)
        })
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
            guard mount(view) else {
                // The page was resized since. There is nothing to slide over.
                if !parents.isEmpty { _ = parents.popLast(); back() }
                return
            }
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
    /// Bare paper with a soft edge.
    private final class Patch:UIView {
        init(_ area:CGRect) {
            super.init(frame:area.insetBy(dx:-2,dy:-2))
            backgroundColor = TideTheme.paper.color
            layer.cornerRadius = min(bounds.width,bounds.height)/2
            layer.shadowColor = TideTheme.paper.color.cgColor
            layer.shadowOffset = .zero
            layer.shadowOpacity = 1
            layer.shadowRadius = 5
        }
        required init?(coder:NSCoder) { fatalError() }
    }
    static func completes(_ fraction:CGFloat,speed:CGFloat,width:CGFloat) -> Bool {
        fraction > 0.025 && speed > -480 && fraction + speed*0.16/max(1,width) > 0.45
    }
    private func settle(commit:Bool,velocity:CGFloat,back:@escaping ()->Void) {
        let target:CGFloat = commit ? 1 : 0
        let delta = target-progress
        let initial = abs(delta) < 0.01 ? 0 : max(-2,min(6,velocity/(width*delta)))
        let motion = UIViewPropertyAnimator(duration:TideMotion.duration(delta),timingParameters:TideMotion.spring(initial))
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
