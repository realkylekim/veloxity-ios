import UIKit

extension UIScrollView {
    /// Embedded tabs share the soft edges of chat. Plain detail pages keep
    /// an unobscured lower edge and a soft header.
    func tidePageEdges(_ page:Bool = true, floatingFooter:Bool = false, hardHeader:Bool = false) {
        guard #available(iOS 26,*) else { return }
        let detail = page && !floatingFooter
        let preferred:UIScrollEdgeEffect.Style = hardHeader ? .hard : .soft
        if topEdgeEffect.style != preferred { topEdgeEffect.style = preferred }
        if bottomEdgeEffect.isHidden != detail { bottomEdgeEffect.isHidden = detail }
    }

    /// Let UIKit recompute the edge from the overlapping controls on every
    /// layout pass, including interactive keyboard transitions.
    func tideEdges(top:[UIView],bottom:[UIView]) {
        guard #available(iOS 26,*) else { return }
        topEdgeEffect.style = .soft
        bottomEdgeEffect.style = .soft
        for (edge,controls) in [(UIRectEdge.top,top),(.bottom,bottom)] {
            for control in controls {
                if control.interactions.contains(where:{ ($0 as? UIScrollEdgeElementContainerInteraction)?.scrollView === self }) { continue }
                let interaction = UIScrollEdgeElementContainerInteraction()
                interaction.scrollView = self
                interaction.edge = edge
                control.addInteraction(interaction)
            }
        }
    }
}

/// Blurs content behind a floating footer, from the top of its input to the
/// bottom of the screen. It adds no colour of its own: the page shows through
/// at its original brightness, only softer.
final class FooterFade: UIVisualEffectView {
    /// Distance above the input over which the blur begins.
    static let lead: CGFloat = 20
    private let reveal = FalloffView()

    init() {
        super.init(effect:UIBlurEffect(style:.regular))
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        reveal.show(.black,[(0,0),(0.10,0.3),(0.24,0.82),(0.4,1),(1,1)])
        mask = reveal
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:FooterFade,_:UITraitCollection) in view.setNeedsLayout() }
        NotificationCenter.default.addObserver(self,selector:#selector(clearTint),name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    /// Place the blur directly above `content`, reaching up to `input`.
    func install(over content:UIView, from input:NSLayoutYAxisAnchor, across width:UIView? = nil) {
        let width = width ?? content
        guard let host = content.superview else { return }
        translatesAutoresizingMaskIntoConstraints = false
        host.insertSubview(self,aboveSubview:content)
        let start = topAnchor.constraint(equalTo:input,constant:-Self.lead)
        start.priority = .init(999)
        NSLayoutConstraint.activate([
            start,
            leadingAnchor.constraint(equalTo:width.leadingAnchor),
            trailingAnchor.constraint(equalTo:width.trailingAnchor),
            bottomAnchor.constraint(equalTo:content.bottomAnchor)
        ])
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        clearTint()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        reveal.frame = bounds
        clearTint()
    }

    /// A system material is a blur, a brightness curve and a grey fill. Keep
    /// the blur. Reduce Transparency gets a plain page-coloured footer.
    @objc private func clearTint() {
        let opaque = UIAccessibility.isReduceTransparencyEnabled
        contentView.backgroundColor = opaque ? TideTheme.paper.color : .clear
        for layer in subviews where layer !== contentView {
            if let filters = layer.layer.filters, !filters.isEmpty {
                let blur = filters.filter { String(describing:$0).localizedCaseInsensitiveContains("blur") }
                if !blur.isEmpty, blur.count != filters.count { layer.layer.filters = blur }
                layer.backgroundColor = .clear
            } else { layer.isHidden = !opaque }
        }
    }
}

private final class FalloffView: UIView {
    override class var layerClass:AnyClass { CAGradientLayer.self }
    func show(_ color:UIColor,_ stops:[(CGFloat,CGFloat)]) {
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = stops.map { color.withAlphaComponent($0.1).cgColor }
        gradient.locations = stops.map { NSNumber(value:Double($0.0)) }
    }
}

/// The blink and head turns use re-lit 3D poses. Core Animation can replay
/// them independently of scrolling. Keep the large version out of the tab bar.
final class DotPortrait:UIImageView {
    private var profile: BotProfile?
    private var diameter:CGFloat = 0
    func display(_ next:BotProfile, size:CGFloat) {
        guard profile != next || diameter != size else { return }
        profile = next
        diameter = size
        image = next.avatar(size:size)
        animatePortrait()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if window != nil {
            for event in [UIAccessibility.reduceMotionStatusDidChangeNotification, UIApplication.didBecomeActiveNotification, UIApplication.didEnterBackgroundNotification,Notification.Name.NSProcessInfoPowerStateDidChange] {
                NotificationCenter.default.addObserver(self,selector:#selector(animatePortrait),name:event,object:nil)
            }
        }
        animatePortrait()
    }
    @objc private func animatePortrait() {
        for key in ["turn","float"] { layer.removeAnimation(forKey:key) }
        guard let profile, window != nil, !UIAccessibility.isReduceMotionEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, UIApplication.shared.applicationState != .background else { return }
        let bob = CAKeyframeAnimation(keyPath:"transform.translation.y")
        bob.values = [0,-min(5,diameter*0.045),0,diameter*0.014,0]
        bob.timingFunctions = Array(repeating:CAMediaTimingFunction(name:.easeInEaseOut),count:4)
        bob.duration = 3.4
        bob.repeatCount = .infinity
        layer.add(bob,forKey:"float")
        guard profile.character == .cloud, let resting = image?.cgImage else { return }
        let poses = (1...12).map { profile.avatar(size:min(170,diameter), pose:$0).cgImage ?? resting }
        let frames = [0,1,2,3,4,5,4,3,2,1,0,10,11,12,11,10,0,6,7,8,9,8,7,6,0,10,11,12,11,10,0,0]
        let times:[Double] = [0,0.11,0.12,0.13,0.14,0.15,0.24,0.25,0.26,0.27,0.28,0.39,0.395,0.40,0.408,0.413,0.418,0.59,0.60,0.61,0.62,0.70,0.71,0.72,0.73,0.86,0.865,0.87,0.878,0.883,0.888,1]
        let turn = CAKeyframeAnimation(keyPath:"contents")
        turn.values = frames.map { $0 == 0 ? resting : poses[$0-1] }
        turn.keyTimes = times.map { NSNumber(value:$0) }
        turn.calculationMode = .discrete
        turn.duration = 6.8
        turn.repeatCount = .infinity
        layer.add(turn,forKey:"turn")
    }
}

final class ToolViewport:UIScrollView {
    // A deliberate drag must take over even when it starts on a highlighted tile.
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in: view)
    }
}

