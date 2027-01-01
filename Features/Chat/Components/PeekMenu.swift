import SwiftUI
import UIKit

/// The long-press menu for everything that is not a message. It lifts what was pressed, or a preview of what it opens,
/// and lays the same commands under it.
final class PeekMenu:UIView,UIScrollViewDelegate {
    struct Subject {
        /// Where the pressed thing is.
        var source:UIView
        var area:CGRect? = nil
        var radius:CGFloat = 20
        var items:[PaletteItem]
        /// Shown in place of a copy of the source.
        var preview:UIView? = nil
        /// A tap on what was lifted.
        var open:(()->Void)? = nil
    }
    private let subject:Subject
    private let start:CGRect
    private let lifted:UIView
    private let backdrop = UIVisualEffectView(effect:nil)
    private let shade = UIView()
    private let away = UIButton(type:.custom)
    private let page = UIScrollView()
    private lazy var menu = MessageCommandMenu(subject.items) { [weak self] item in self?.close(item.perform) }
    private var closing = false
    private var opened = false

    @discardableResult static func present(_ subject:Subject) -> PeekMenu? {
        guard !subject.items.isEmpty, let window = subject.source.window else { return nil }
        // The window never moves. A page can be pushed aside by the sidebar, and would take the menu with it.
        let stage:UIView = window
        guard !stage.subviews.contains(where:{ $0 is PeekMenu }) else { return nil }
        let menu = PeekMenu(subject,on:stage)
        menu.show(on:stage)
        return menu
    }

    private init(_ subject:Subject,on stage:UIView) {
        self.subject = subject
        let area = subject.area ?? subject.source.bounds
        start = subject.source.convert(area,to:stage)
        if let preview = subject.preview { lifted = preview }
        else {
            let copy = subject.source.resizableSnapshotView(from:area,afterScreenUpdates:false,withCapInsets:.zero) ?? UIView()
            copy.frame.size = start.size
            let plate = UIView(frame:CGRect(origin:.zero,size:start.size))
            plate.backgroundColor = TideTheme.paper.color
            plate.addSubview(copy)
            lifted = plate
        }
        lifted.layer.cornerRadius = min(subject.radius,lifted.bounds.height / 2)
        lifted.layer.cornerCurve = .continuous
        lifted.clipsToBounds = true
        super.init(frame:stage.bounds)
        autoresizingMask = [.flexibleWidth,.flexibleHeight]
        accessibilityViewIsModal = true
        shade.backgroundColor = UIColor { UIColor.black.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.34 : 0.12) }
        shade.alpha = 0
        backdrop.contentView.addSubview(shade)
        away.accessibilityLabel = L10n.string("accessibility.message_actions.cancel",table:.accessibility)
        away.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        page.contentInsetAdjustmentBehavior = .never
        page.showsVerticalScrollIndicator = false
        page.delaysContentTouches = false
        let outside = UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
        page.addGestureRecognizer(outside)
        outside.cancelsTouchesInView = false
        [backdrop,away,page].forEach(addSubview)
        menu.page = page
        [lifted,menu].forEach(page.addSubview)
    }
    required init?(coder:NSCoder) { fatalError() }

    @objc private func tapped(_ tap:UITapGestureRecognizer) {
        let point = tap.location(in:page)
        if menu.frame.contains(point) { return }
        if lifted.frame.contains(point), let open = subject.open { close(open) } else { close() }
    }

    private func show(on stage:UIView) {
        stage.window?.endEditing(true)
        stage.addSubview(self)
        layoutIfNeeded()
        TouchFeedback.shared.play(.expand)
        let reduce = UIAccessibility.isReduceMotionEnabled, card = subject.preview != nil
        menu.alpha = 0
        if card || reduce { lifted.alpha = 0 }
        if !reduce {
            menu.unfold(from:start.midX > bounds.midX)
            lifted.transform = card
                ? CGAffineTransform(translationX:(start.midX - lifted.center.x) * 0.4,y:(start.midY - lifted.center.y + page.contentOffset.y) * 0.4).scaledBy(x:0.78,y:0.78)
                : CGAffineTransform(translationX:start.minX - lifted.frame.minX,y:start.minY - lifted.frame.minY + page.contentOffset.y)
        }
        UIView.animate(withDuration:reduce ? 0.14 : 0.24,delay:0,options:[.curveEaseOut,.allowUserInteraction]) {
            self.backdrop.effect = UIBlurEffect(style:.systemUltraThinMaterial)
            self.shade.alpha = 1
            self.menu.alpha = 1
            self.lifted.alpha = 1
        }
        if !reduce {
            UIView.animate(withDuration:0.46,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,options:[.allowUserInteraction]) {
                self.lifted.transform = .identity
                self.menu.transform = .identity
            }
        }
        UIAccessibility.post(notification:.screenChanged,argument:menu)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !closing, bounds.width > 0 else { return }
        for layer in [backdrop,away,page] { layer.frame = bounds }
        shade.frame = bounds
        let area = safeAreaLayoutGuide.layoutFrame.insetBy(dx:12,dy:10)
        let size = lifted.bounds.size, width = min(area.width,max(250,min(300,area.width * 0.68)))
        let height = menu.height(for:width), gap:CGFloat = 10
        let card = subject.preview != nil
        let x = card ? min(area.maxX - size.width,max(area.minX,start.midX - size.width / 2)) : start.minX
        let tall = size.height + gap + height > area.height
        let y = tall ? area.minY : min(max(area.minY,card ? start.midY - size.height * 0.5 : start.minY),area.maxY - height - gap - size.height)
        page.isScrollEnabled = tall
        page.contentSize = CGSize(width:bounds.width,height:tall ? y + size.height + gap + height + bounds.height - area.maxY : bounds.height)
        let transform = lifted.transform
        lifted.transform = .identity
        lifted.frame = CGRect(origin:CGPoint(x:x,y:y),size:size)
        lifted.transform = transform
        // The commands line up with the side of the screen the finger is on.
        let near = start.width > area.width * 0.8 ? x + (card ? 0 : 8) : start.midX > bounds.midX ? start.maxX - width : start.minX
        menu.place(CGRect(x:min(area.maxX - width,max(area.minX,near)),y:y + size.height + gap,width:width,height:height),leading:true)
        if !opened {
            opened = true
            page.contentOffset.y = max(0,page.contentSize.height - bounds.height)
        }
    }

    /// The press that opened the menu runs on into it without lifting the finger.
    func track(_ press:UILongPressGestureRecognizer) {
        guard !closing else { return }
        let point = press.location(in:menu)
        if press.state == .ended { menu.finish(at:point) }
        else { menu.scrub(press.state == .changed ? point : nil) }
    }

    override func accessibilityPerformEscape() -> Bool { close(); return true }
    private func close(_ then:(()->Void)? = nil) {
        guard !closing else { return }
        closing = true
        isUserInteractionEnabled = false
        if then == nil { TouchFeedback.shared.play(.retract) }
        let reduce = UIAccessibility.isReduceMotionEnabled, card = subject.preview != nil
        UIView.animate(withDuration:0.14,delay:0,options:.curveEaseIn) { self.menu.alpha = 0 }
        UIView.animate(withDuration:reduce ? 0.12 : 0.28,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[]) {
            self.backdrop.effect = nil
            self.shade.alpha = 0
            if card || reduce { self.lifted.alpha = 0 }
            guard !reduce else { return }
            self.menu.transform = CGAffineTransform(scaleX:0.9,y:0.9)
            self.lifted.transform = card ? CGAffineTransform(scaleX:0.9,y:0.9)
                : CGAffineTransform(translationX:self.start.minX - self.lifted.frame.minX,y:self.start.minY - self.lifted.frame.minY + self.page.contentOffset.y)
        } completion: { _ in
            self.removeFromSuperview()
            UIAccessibility.post(notification:.screenChanged,argument:nil)
            then?()
        }
    }
}

/// Opens a `PeekMenu` from a long press and lets the same finger choose from it.
final class PeekPress:NSObject {
    private let subject:(CGPoint)->PeekMenu.Subject?
    private weak var menu:PeekMenu?
    let gesture = UILongPressGestureRecognizer()

    @discardableResult init(on view:UIView,_ subject:@escaping (CGPoint)->PeekMenu.Subject?) {
        self.subject = subject
        super.init()
        gesture.minimumPressDuration = 0.36
        gesture.addTarget(self,action:#selector(press))
        view.addGestureRecognizer(gesture)
        // The view keeps its press for as long as it lives.
        objc_setAssociatedObject(gesture,&Self.key,self,.OBJC_ASSOCIATION_RETAIN)
    }
    private static var key:UInt8 = 0

    @objc private func press() {
        if gesture.state == .began {
            menu = subject(gesture.location(in:gesture.view)).flatMap(PeekMenu.present)
            // Nothing opened, so the touch goes back to whoever wants it.
            if menu == nil { gesture.isEnabled = false; gesture.isEnabled = true }
        } else { menu?.track(gesture) }
    }
}

// MARK: SwiftUI

private struct PeekGesture:UIGestureRecognizerRepresentable {
    let anchor:PeekAnchor
    let radius:CGFloat
    let items:()->[PaletteItem]
    final class Coordinator { weak var menu:PeekMenu? }

    func makeCoordinator(converter:CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context:Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.36
        return press
    }
    func handleUIGestureRecognizerAction(_ press:UILongPressGestureRecognizer,context:Context) {
        if press.state == .began {
            guard let view = anchor.view, let window = view.window else { return }
            context.coordinator.menu = PeekMenu.present(.init(source:window,area:view.convert(view.bounds,to:window),radius:radius,items:items()))
        } else { context.coordinator.menu?.track(press) }
    }
}
private final class PeekAnchor { weak var view:UIView? }
private struct PeekPlace:UIViewRepresentable {
    let anchor:PeekAnchor
    func makeUIView(context:Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }
    func updateUIView(_ view:UIView,context:Context) { anchor.view = view }
}
private struct PeekModifier:ViewModifier {
    let radius:CGFloat
    let items:()->[PaletteItem]
    @State private var anchor = PeekAnchor()
    func body(content:Content) -> some View {
        content.background(PeekPlace(anchor:anchor))
            .gesture(PeekGesture(anchor:anchor,radius:radius,items:items))
            .accessibilityActions {
                ForEach(Array(items().enumerated()),id:\.offset) { item in Button(item.element.title) { item.element.perform() } }
            }
    }
}
extension View {
    /// The app's own long-press menu, in place of the system's.
    func peekMenu(radius:CGFloat = 20,_ items:@escaping ()->[PaletteItem]) -> some View { modifier(PeekModifier(radius:radius,items:items)) }
}
