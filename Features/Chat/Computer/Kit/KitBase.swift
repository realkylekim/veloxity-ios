import SwiftUI
import UIKit

/// How much lies in how much room. The size of a window decides, unless somebody chose it.
struct KitMeasure:Equatable {
    var density = ControlTaste.Density.regular, touch:CGFloat = 44
    var row:CGFloat { switch density { case .compact: 36; case .regular: 44; case .expanded: 52 } }
    var icon:CGFloat { switch density { case .compact: 18; case .regular: 20; case .expanded: 22 } }
    var side:CGFloat { switch density { case .compact: 10; case .regular: 14; case .expanded: 20 } }
    var gap:CGFloat { switch density { case .compact: 6; case .regular: 10; case .expanded: 16 } }
    var tile:CGFloat { switch density { case .compact: 88; case .regular: 104; case .expanded: 128 } }
    /// What a finger can hit is larger than what is seen.
    var hit:CGFloat { max(row,touch) }
}
private struct KitMeasureKey:EnvironmentKey { static let defaultValue = KitMeasure() }
extension EnvironmentValues { var kit:KitMeasure { get { self[KitMeasureKey.self] } set { self[KitMeasureKey.self] = newValue } } }

enum Kit {
    /// Follows the hand at once and comes to rest without swinging about.
    static let spring = Animation.spring(response:0.32,dampingFraction:0.84), quick = Animation.spring(response:0.22,dampingFraction:0.9)
    static let fill = SheetKit.ink.opacity(0.07), press = SheetKit.ink.opacity(0.13)
}

/// The view something opens from.
@MainActor final class KitAnchor { weak var view:UIView? }
struct KitAnchorView:UIViewRepresentable {
    let anchor:KitAnchor
    func makeUIView(context:Context) -> UIView { let view = UIView(); view.isUserInteractionEnabled = false; view.isAccessibilityElement = false; anchor.view = view; return view }
    func updateUIView(_ view:UIView,context:Context) { anchor.view = view }
}
extension KitAnchor {
    @discardableResult func menu(_ load:@escaping @MainActor () async -> KitPage) -> KitMenu? { view.flatMap { KitMenu.open($0,$0.bounds,load) } }
    func pop<V:View>(width:CGFloat = 300,@ViewBuilder _ content:@escaping (@escaping ()->Void)->V) { if let view { KitPop.open(view,view.bounds,width:width,content) } }
}

/// Something small beside what it belongs to: a calendar, colors, a hint. The same glass as a menu.
@MainActor final class KitPop:UIView {
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:false)), hint:Bool
    private var page:UIViewController?, from = CGRect.zero, on = true, wide:CGFloat
    static func open<V:View>(_ source:UIView,_ from:CGRect,width:CGFloat = 300,hint:Bool = false,@ViewBuilder _ content:(@escaping ()->Void)->V) {
        guard let window = source.window else { return }
        let pop = KitPop(window.bounds,width,hint); pop.from = source.convert(from,to:window); pop.overrideUserInterfaceStyle = source.traitCollection.userInterfaceStyle
        let page = UIHostingController(rootView:content { [weak pop] in pop?.close() }.environment(\.layoutDirection,source.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight))
        page.view.backgroundColor = .clear; page.sizingOptions = [.intrinsicContentSize]; pop.page = page; pop.glass.contentView.addSubview(page.view)
        window.addSubview(pop); pop.come()
    }
    private init(_ frame:CGRect,_ wide:CGFloat,_ hint:Bool) {
        self.wide = wide; self.hint = hint; super.init(frame:frame); autoresizingMask = [.flexibleWidth,.flexibleHeight]; addSubview(glass)
        let round:CGFloat = hint ? 14 : 24
        glass.roundGlass(round); glass.contentView.backgroundColor = TideTheme.floating.color.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.7); glass.contentView.layer.cornerRadius = round; glass.contentView.layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.2; layer.shadowRadius = 22; layer.shadowOffset = CGSize(width:0,height:10)
        accessibilityViewIsModal = !hint; isUserInteractionEnabled = !hint
        let tap = UITapGestureRecognizer(target:self,action:#selector(tap(_:))); tap.cancelsTouchesInView = false; addGestureRecognizer(tap)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let view = page?.view, glass.transform.isIdentity else { return }
        let all = bounds.inset(by:safeAreaInsets).insetBy(dx:10,dy:10), most = min(wide,all.width), want = view.sizeThatFits(CGSize(width:most,height:all.height)), size = CGSize(width:hint ? min(want.width,most) : most,height:min(want.height,all.height))
        let below = from.maxY + 8 + size.height <= all.maxY, y = below ? from.maxY + 8 : max(all.minY,from.minY - 8 - size.height)
        glass.frame = CGRect(x:min(all.maxX - size.width,max(all.minX,from.midX - size.width / 2)),y:min(y,all.maxY - size.height),width:size.width,height:size.height).integral; view.frame = glass.bounds
    }
    private func come() {
        layoutIfNeeded(); glass.alpha = 0; let still = UIAccessibility.isReduceMotionEnabled
        glass.transform = still ? .identity : CGAffineTransform(translationX:0,y:glass.center.y < from.midY ? 10 : -10).scaledBy(x:0.88,y:0.88)
        UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.glass.alpha = 1; self.glass.transform = .identity }
        UIAccessibility.post(notification:hint ? .announcement : .screenChanged,argument:page?.view)
        if hint { DispatchQueue.main.asyncAfter(deadline:.now() + 2.6) { [weak self] in self?.close() } }
    }
    func close() {
        guard on else { return }; on = false; endEditing(true)
        UIView.animate(withDuration:0.15,delay:0,options:[.curveEaseOut,.beginFromCurrentState]) { self.glass.alpha = 0 } completion:{ _ in self.removeFromSuperview() }
    }
    @objc private func tap(_ tap:UITapGestureRecognizer) { if !glass.frame.contains(tap.location(in:self)) { close() } }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
}

/// What something is for, said when a finger stays on it or a pointer rests there.
struct KitTip:ViewModifier {
    let text:String
    @State private var anchor = KitAnchor()
    @State private var wait:Task<Void,Never>?
    private func show() { if let view = anchor.view { KitPop.open(view,view.bounds,width:260,hint:true) { _ in Text(text).font(.face(.footnote)).foregroundStyle(SheetKit.ink).padding(.horizontal,14).padding(.vertical,10) } } }
    func body(content:Content) -> some View {
        if text.isEmpty { content } else {
            content.background(KitAnchorView(anchor:anchor)).accessibilityHint(text)
                .onHover { on in wait?.cancel(); wait = nil; if on { wait = Task { try? await Task.sleep(for:.milliseconds(700)); if !Task.isCancelled { show() } } } }
                .simultaneousGesture(LongPressGesture(minimumDuration:0.55).onEnded { _ in TouchFeedback.shared.play(.traitTick); show() })
        }
    }
}

/// A button gives way under the finger, and its edges stay round while it does.
struct KitPressing:ButtonStyle {
    enum Look { case plain, soft, main, danger }
    var look = Look.plain
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isEnabled) private var on
    func makeBody(configuration c:Configuration) -> some View {
        let ground:Color = look == .main ? SheetKit.tint : look == .danger ? .red : look == .soft ? Kit.fill : .clear
        c.label.foregroundStyle(look == .main ? SheetKit.onTint : look == .danger ? .white : SheetKit.ink)
            .background { Capsule().fill(ground).overlay(Capsule().fill((look == .main || look == .danger ? Color.black : SheetKit.ink).opacity(c.isPressed ? 0.12 : 0))) }
            .contentShape(Capsule()).scaleEffect(x:c.isPressed && !still ? 0.97 : 1,y:c.isPressed && !still ? 0.93 : 1).opacity(on ? 1 : 0.4)
            .animation(c.isPressed ? .easeOut(duration:0.08) : Kit.spring,value:c.isPressed).hoverEffect(.highlight)
    }
}

/// A place to write in. The edge shows where the words will go.
struct KitWell:ViewModifier {
    var focus = false, round:CGFloat = 14
    func body(content:Content) -> some View {
        content.background(Kit.fill,in:RoundedRectangle(cornerRadius:round,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:round,style:.continuous).strokeBorder(SheetKit.tint,lineWidth:focus ? 2 : 0).opacity(focus ? 1 : 0) }
            .animation(Kit.quick,value:focus)
    }
}
