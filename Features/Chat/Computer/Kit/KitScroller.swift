import UIKit

/// A thin bar beside something long. It comes with the first movement, goes when nothing moves, and grows when a finger or a
/// pointer takes it, to get anywhere in one pull.
@MainActor final class KitScroller:UIView {
    private let bar = UIView()
    private weak var view:UIScrollView?
    private var watch:[NSKeyValueObservation] = [], rest:DispatchWorkItem?, from:CGFloat?, near = false
    init(_ view:UIScrollView) {
        self.view = view; super.init(frame:.zero)
        view.showsVerticalScrollIndicator = false; bar.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.34); bar.alpha = 0; bar.isUserInteractionEnabled = false; addSubview(bar); isAccessibilityElement = false
        watch = [view.observe(\.contentOffset) { [weak self] _,_ in MainActor.assumeIsolated { self?.moved() } },view.observe(\.contentSize) { [weak self] _,_ in MainActor.assumeIsolated { self?.seat() } }]
        let pan = UIPanGestureRecognizer(target:self,action:#selector(pan(_:))); addGestureRecognizer(pan); view.panGestureRecognizer.require(toFail:pan)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
    }
    required init?(coder:NSCoder) { fatalError() }
    private var room:CGFloat { max(1,bounds.height - 12) }
    private var long:Bool { guard let view else { return false }; return view.contentSize.height > view.bounds.height * 1.05 && view.bounds.height > 60 }
    override func layoutSubviews() { super.layoutSubviews(); seat() }
    private func seat() {
        guard let view, long else { bar.alpha = 0; return }
        let high = max(36,room * view.bounds.height / view.contentSize.height), all = max(1,view.contentSize.height + view.adjustedContentInset.bottom + view.adjustedContentInset.top - view.bounds.height), share = min(1,max(0,(view.contentOffset.y + view.adjustedContentInset.top) / all)), wide:CGFloat = from != nil || near ? 8 : 4
        bar.frame = CGRect(x:effectiveUserInterfaceLayoutDirection == .rightToLeft ? 3 : bounds.width - wide - 3,y:6 + (room - high) * share,width:wide,height:high); bar.layer.cornerRadius = wide / 2
    }
    private func moved() {
        seat(); guard long else { return }
        if bar.alpha < 1 { UIView.animate(withDuration:0.12) { self.bar.alpha = 1 } }
        rest?.cancel(); let one = DispatchWorkItem { [weak self] in guard let self, from == nil, !near else { return }; UIView.animate(withDuration:0.35) { self.bar.alpha = 0 } }; rest = one
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.9,execute:one)
    }
    // It only takes a finger where the bar is seen, so a row stays a row right to its edge.
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bar.alpha > 0.5 && long && bar.frame.insetBy(dx:-14,dy:-8).contains(point) }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) { near = hover.state == .began || hover.state == .changed; UIView.animate(withDuration:0.18) { self.seat() }; moved() }
    @objc private func pan(_ pan:UIPanGestureRecognizer) {
        guard let view else { return }
        let all = view.contentSize.height + view.adjustedContentInset.bottom + view.adjustedContentInset.top - view.bounds.height
        switch pan.state {
        case .began: from = view.contentOffset.y; TouchFeedback.shared.play(.traitTick); UIView.animate(withDuration:0.18) { self.seat() }
        case .changed: if let from { view.contentOffset.y = min(all,max(0,from + view.adjustedContentInset.top + pan.translation(in:self).y / max(1,room - bar.bounds.height) * all)) - view.adjustedContentInset.top }
        default: from = nil; UIView.animate(withDuration:0.18) { self.seat() }; moved()
        }
    }
    /// Puts one beside a view that scrolls, above everything in it.
    static func add(_ view:UIScrollView,in host:UIView) -> KitScroller { let made = KitScroller(view); host.addSubview(made); return made }
}
