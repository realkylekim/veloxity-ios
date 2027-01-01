import SwiftUI
import UIKit

/// How one gets from page to page here. A page opened with a button grows out of that button and goes back into it; the
/// planet underneath flies along. A finger at the edge can lead the way back.
@MainActor final class MeshJourney:NSObject,UINavigationControllerDelegate {
    weak var sky:MeshSky?
    var scene:(UIViewController)->MeshSky.Scene = { _ in .gone }
    private var spots = NSMapTable<UIViewController,NSValue>.weakToStrongObjects()
    private var driver:UIPercentDrivenInteractiveTransition?, way:(from:MeshSky.Scene,to:MeshSky.Scene)?
    func spot(_ box:CGRect?,for page:UIViewController) { spots.setObject(box.map { NSValue(cgRect:$0) },forKey:page) }

    func navigationController(_ stack:UINavigationController,animationControllerFor act:UINavigationController.Operation,from:UIViewController,to:UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        way = (scene(from),scene(to))
        return MeshPassage(entering:act == .push,spot:spots.object(forKey:act == .push ? to : from)?.cgRectValue)
    }
    func navigationController(_ stack:UINavigationController,interactionControllerFor animation:any UIViewControllerAnimatedTransitioning) -> (any UIViewControllerInteractiveTransitioning)? { driver }
    func navigationController(_ stack:UINavigationController,willShow page:UIViewController,animated:Bool) { if driver == nil { sky?.fly(scene(page)) } }

    func begin() { driver = UIPercentDrivenInteractiveTransition() }
    func move(_ part:CGFloat) { driver?.update(part); if let way { sky?.lead(way.from,way.to,part) } }
    func end(_ done:Bool,_ after:@escaping ()->Void) {
        guard let driver else { return }
        driver.completionCurve = .easeOut
        if let way { sky?.fly(done ? way.to : way.from) }
        if done { TouchFeedback.shared.play(.retract); driver.finish() } else { driver.cancel() }
        self.driver = nil; way = nil; DispatchQueue.main.async(execute:after)
    }
}
private final class MeshPassage:NSObject,UIViewControllerAnimatedTransitioning {
    private let entering:Bool, spot:CGRect?
    private var made:UIViewPropertyAnimator?
    init(entering:Bool,spot:CGRect?) { self.entering = entering; self.spot = spot }
    func transitionDuration(using context:(any UIViewControllerContextTransitioning)?) -> TimeInterval { UIAccessibility.isReduceMotionEnabled ? 0.22 : spot == nil ? 0.42 : 0.62 }
    func animateTransition(using context:any UIViewControllerContextTransitioning) { interruptibleAnimator(using:context).startAnimation() }
    func animationEnded(_ done:Bool) { made = nil }
    func interruptibleAnimator(using context:any UIViewControllerContextTransitioning) -> any UIViewImplicitlyAnimating {
        if let made { return made }
        let box = context.containerView, still = UIAccessibility.isReduceMotionEnabled
        let animator = UIViewPropertyAnimator(duration:transitionDuration(using:context),dampingRatio:still ? 1 : 0.88); made = animator
        guard let from = context.view(forKey:.from), let to = context.view(forKey:.to), let next = context.viewController(forKey:.to) else { animator.addAnimations {}; animator.addCompletion { _ in context.completeTransition(!context.transitionWasCancelled) }; return animator }
        to.frame = context.finalFrame(for:next)
        if entering { box.addSubview(to) } else { box.insertSubview(to,belowSubview:from) }
        let page = entering ? to : from, under = entering ? from : to, size = page.bounds.size, ahead:CGFloat = box.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        var place:(Bool)->Void, clear:()->Void = {}
        if still { place = { open in page.alpha = open ? 1 : 0; under.alpha = open ? 0 : 1 } }
        else if let spot {
            // The page is as small as its button, cut to the same shape, and stands right on it.
            let part = max(0.12,spot.width / size.width), shape = UIView(); shape.backgroundColor = .black; shape.layer.cornerCurve = .continuous
            // The dock already has one continuous glass surface. A second
            // material at the source would refract the returning label.
            page.mask = shape
            // A split pane has a square inner edge. Finish at the actual
            // page silhouette before removing the transition mask.
            let round = page.layer.cornerRadius
            place = { open in
                page.bounds.size = size; shape.frame = open ? CGRect(origin:.zero,size:size) : CGRect(x:0,y:(size.height - spot.height / part) / 2,width:size.width,height:spot.height / part)
                shape.layer.cornerRadius = open ? round : min(spot.width,spot.height) / 2 / part
                page.transform = open ? .identity : CGAffineTransform(translationX:spot.midX - size.width / 2,y:spot.midY - size.height / 2).scaledBy(x:part,y:part)
                page.alpha = open ? 1 : 0
                // What stood around the button is left behind as one goes in.
                under.transform = open ? CGAffineTransform(translationX:(size.width / 2 - spot.midX) * 0.22,y:(size.height / 2 - spot.midY) * 0.22).scaledBy(x:1.22,y:1.22) : .identity
                under.alpha = open ? 0 : 1
            }
            clear = { page.mask = nil }
        } else { place = { open in page.alpha = open ? 1 : 0; page.transform = open ? .identity : CGAffineTransform(translationX:56 * ahead,y:0); under.alpha = open ? 0 : 1; under.transform = open ? CGAffineTransform(translationX:-34 * ahead,y:0) : .identity } }
        UIView.performWithoutAnimation { place(!entering) }
        let entering = entering
        animator.addAnimations { place(entering) }
        animator.addCompletion { _ in
            clear(); for one in [page,under] { one.transform = .identity; one.alpha = 1 }
            context.completeTransition(!context.transitionWasCancelled)
        }
        return animator
    }
}
