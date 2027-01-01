import UIKit

/// A navigation column that slides in beside a page. Both views stay in place
/// for the life of the container, so opening and closing it is one movement.
class SlidingColumns:UIViewController {
    let column:UIViewController
    private(set) var page:UIViewController?
    /// There is room for a column here. Without it the page fills the view.
    private(set) var available = false
    private(set) var isOpen = false
    var changed:((Bool)->Void)?
    private var settle:UIViewPropertyAnimator?

    init(column:UIViewController) {
        self.column = column
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    override var childForStatusBarStyle:UIViewController? { page }
    override var childForHomeIndicatorAutoHidden:UIViewController? { page }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        view.clipsToBounds = true
    }
    /// Another container may borrow either controller while a device is folded.
    func adopt(_ next:UIViewController) {
        page = next
        for child in [next,column] where child.parent !== self {
            child.willMove(toParent:nil)
            child.viewIfLoaded?.removeFromSuperview()
            child.removeFromParent()
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = true
            view.addSubview(child.view)
            child.didMove(toParent:self)
        }
        view.bringSubviewToFront(column.view)
        arrange()
    }
    func columnWidth(in width:CGFloat) -> CGFloat { 320 }

    func set(open:Bool,available:Bool,animated:Bool = false) {
        let open = open && available
        guard open != isOpen || available != self.available else { return }
        let moves = open != isOpen
        self.available = available
        isOpen = open
        guard isViewLoaded else { return }
        if open { column.view.isHidden = false }
        settle?.stopAnimation(true)
        settle = nil
        guard animated, moves, view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            changed?(open)
            arrange()
            column.view.isHidden = !open
            return
        }
        // Lay the page out once at its new width, then let one critically
        // damped spring carry every frame there together.
        view.layoutIfNeeded()
        let motion = UIViewPropertyAnimator(duration:0.42,timingParameters:
            UISpringTimingParameters(mass:1,stiffness:340,damping:37,initialVelocity:.zero))
        motion.addAnimations {
            self.changed?(open)
            self.arrange()
            self.page?.view.setNeedsLayout()
            self.page?.view.layoutIfNeeded()
        }
        motion.addCompletion { [weak self] position in
            guard let self, position == .end else { return }
            settle = nil
            column.view.isHidden = !isOpen
        }
        settle = motion
        motion.startAnimation()
    }
    private func arrange() {
        guard let page, page.parent === self else { return }
        let size = view.bounds.size
        let width = columnWidth(in:size.width).rounded()
        let sign:CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let shown = isOpen ? width : 0
        let near = CGRect(x:shown - width,y:0,width:width,height:size.height)
        let rest = CGRect(x:shown,y:0,width:size.width - shown,height:size.height)
        func place(_ rect:CGRect) -> CGRect {
            sign > 0 ? rect : CGRect(x:size.width - rect.maxX,y:0,width:rect.width,height:rect.height)
        }
        // A page that is on its way out or in is moved by its transform. Its frame would count that movement
        // twice, so only the size and the centre are set here.
        func seat(_ view:UIView,_ rect:CGRect) {
            if view.bounds.size != rect.size { view.bounds.size = rect.size }
            let middle = CGPoint(x:rect.midX,y:rect.midY)
            if view.center != middle { view.center = middle }
        }
        if column.parent === self { seat(column.view,place(near)) }
        seat(page.view,place(rest))
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if settle == nil { arrange() }
    }
}
