import SwiftUI

/// What lies below gets blurrier towards one edge. Only sharpness changes: nothing is tinted, dimmed or washed out,
/// so there is no grey veil and no line where it begins.
final class SoftBlurView:UIView {
    var edge:Edge { didSet { if edge != oldValue { setNeedsLayout() } } }
    /// Each step blurs what the ones before it have left, a little stronger and a little nearer to the edge.
    private static let steps:[(strength:CGFloat,from:CGFloat,to:CGFloat)] = [(0.035,0,0.3),(0.06,0.18,0.5),(0.11,0.36,0.7),(0.2,0.54,0.92)]
    private var panes:[UIVisualEffectView] = [], fades:[CAGradientLayer] = [], runs:[UIViewPropertyAnimator] = []
    private let plain = CAGradientLayer()
    private var watch:[NSObjectProtocol] = []
    init(edge:Edge) {
        self.edge = edge
        super.init(frame:.zero)
        isUserInteractionEnabled = false; accessibilityElementsHidden = true; backgroundColor = .clear
        for _ in Self.steps {
            let pane = UIVisualEffectView(effect:nil), veil = UIView(), fade = CAGradientLayer()
            fade.colors = [UIColor.black.withAlphaComponent(0).cgColor,UIColor.black.withAlphaComponent(0.5).cgColor,UIColor.black.cgColor]
            veil.layer.addSublayer(fade); pane.mask = veil; addSubview(pane); panes.append(pane); fades.append(fade)
        }
        layer.addSublayer(plain); plain.isHidden = true
        // The system ends every animation that is held still when the app goes away.
        watch = [UIApplication.willEnterForegroundNotification,UIAccessibility.reduceTransparencyStatusDidChangeNotification].map { name in
            NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in self?.wake() }
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:Self,_:UITraitCollection) in view.wake() }
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { for run in runs { run.stopAnimation(true) }; watch.forEach(NotificationCenter.default.removeObserver) }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { rest() } else { wake() } }
    private func rest() { for run in runs { run.stopAnimation(true) }; runs = []; for pane in panes { pane.effect = nil } }
    private func wake() {
        rest()
        guard window != nil else { return }
        let less = UIAccessibility.isReduceTransparencyEnabled
        plain.isHidden = !less; for pane in panes { pane.isHidden = less }
        if less {
            let paper = UIColor(SheetKit.paper).resolvedColor(with:traitCollection)
            plain.colors = [paper.withAlphaComponent(0).cgColor,paper.cgColor]; return
        }
        for (pane,step) in zip(panes,Self.steps) {
            let run = UIViewPropertyAnimator(duration:1,curve:.linear) { pane.effect = UIBlurEffect(style:.regular) }
            run.pausesOnCompletion = true; run.fractionComplete = step.strength; runs.append(run)
        }
        clear()
    }
    /// The effect brings a tint of its own above the blur. Without it only the blur is left.
    private func clear() { for pane in panes { for (i,part) in pane.subviews.enumerated() where i > 0 && part !== pane.contentView { part.alpha = 0 } } }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let line:(CGPoint,CGPoint) = switch edge {
        case .top: (CGPoint(x:0.5,y:1),CGPoint(x:0.5,y:0))
        case .bottom: (CGPoint(x:0.5,y:0),CGPoint(x:0.5,y:1))
        case .leading: (CGPoint(x:1,y:0.5),CGPoint(x:0,y:0.5))
        case .trailing: (CGPoint(x:0,y:0.5),CGPoint(x:1,y:0.5))
        }
        for (i,pane) in panes.enumerated() {
            pane.frame = bounds; pane.mask?.frame = bounds; let fade = fades[i], step = Self.steps[i]
            fade.frame = bounds; fade.startPoint = line.0; fade.endPoint = line.1
            fade.locations = [step.from,(step.from + step.to) / 2,step.to].map { NSNumber(value:$0) }
        }
        plain.frame = bounds; plain.startPoint = line.0; plain.endPoint = line.1
        CATransaction.commit(); clear()
    }
}

/// The same for SwiftUI. `leading` and `trailing` follow the direction of writing.
struct SoftBlur:UIViewRepresentable {
    var edge = Edge.bottom
    @Environment(\.layoutDirection) private var way
    private var side:Edge { way == .rightToLeft ? edge == .leading ? .trailing : edge == .trailing ? .leading : edge : edge }
    func makeUIView(context:Context) -> SoftBlurView { SoftBlurView(edge:side) }
    func updateUIView(_ view:SoftBlurView,context:Context) { view.edge = side }
}
