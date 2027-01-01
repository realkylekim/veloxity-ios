import SwiftUI
import UIKit

/// Opens a menu from what it lies on. A tap opens it, and a finger that stays goes on into it without letting go. Names in one
/// row know each other, so a finger or a pointer goes from one menu to the next.
struct KitMenuTouch:UIViewRepresentable {
    var row = ""
    @Binding var pressed:Bool
    let load:@MainActor () async -> KitPage
    func makeUIView(context:Context) -> Pad { let pad = Pad(); pad.set(self); return pad }
    func updateUIView(_ pad:Pad,context:Context) { pad.set(self) }
    static func dismantleUIView(_ pad:Pad,coordinator:()) { pad.gone() }

    final class Pad:UIView {
        private var data:KitMenuTouch?, menu:KitMenu?
        private static let all = NSHashTable<Pad>.weakObjects()
        override init(frame:CGRect) {
            super.init(frame:frame); isAccessibilityElement = false; Self.all.add(self)
            addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tap)))
            let hold = UILongPressGestureRecognizer(target:self,action:#selector(hold(_:))); hold.minimumPressDuration = 0.16; addGestureRecognizer(hold)
        }
        required init?(coder:NSCoder) { fatalError() }
        func set(_ next:KitMenuTouch) { data = next }
        func gone() { Self.all.remove(self) }
        @objc private func tap() { open() }
        func open() {
            guard let data else { return }
            data.pressed = true
            // The others of its row, in the window, where the menu looks for them.
            let peers = data.row.isEmpty ? [] : Self.all.allObjects.filter { $0 !== self && $0.data?.row == data.row && $0.window === window }.map { pad in KitMenu.Peer(frame:pad.convert(pad.bounds,to:nil)) { [weak pad] in self.data?.pressed = false; pad?.open() } }
            menu = KitMenu.open(self,bounds,peers:peers,ended:{ [weak self] in self?.data?.pressed = false },data.load)
        }
        @objc private func hold(_ press:UILongPressGestureRecognizer) {
            switch press.state {
            case .began: open()
            case .changed: if let menu = KitMenu.now, !bounds.contains(press.location(in:self)) { menu.track(press.location(in:menu)) }
            case .ended: if let menu = KitMenu.now, !bounds.contains(press.location(in:self)) { menu.drop(press.location(in:menu)) }
            default: break
            }
        }
    }
}

/// Something with a menu behind it.
struct KitMenuButton<Label:View>:View {
    var row = "", name:String, look = KitPressing.Look.plain
    let load:@MainActor () async -> KitPage
    @ViewBuilder let label:()->Label
    @State private var on = false
    @State private var anchor = KitAnchor()
    var body:some View {
        label().background { Capsule().fill(look == .soft ? Kit.fill : .clear).overlay(Capsule().fill(Kit.press).opacity(on ? 1 : 0)) }
            .contentShape(Capsule()).background(KitAnchorView(anchor:anchor)).overlay { KitMenuTouch(row:row,pressed:$on,load:load) }.hoverEffect(.highlight).animation(Kit.quick,value:on)
            .accessibilityElement(children:.ignore).accessibilityLabel(name).accessibilityAddTraits(.isButton).accessibilityAction { anchor.menu(load) }
    }
}

/// Calls up the menu of something in a view: a finger that stays, the second button of a mouse, or a Pencil.
@MainActor final class KitMenuCall:NSObject,UIGestureRecognizerDelegate {
    /// What lies at this point and its menu. Nothing there means no menu.
    var ask:((CGPoint)->(from:CGRect,load:@MainActor () async -> KitPage)?)?, ended:(()->Void)?, tailed = false, sided = false
    private weak var view:UIView?
    init(_ view:UIView) {
        self.view = view; super.init()
        let hold = UILongPressGestureRecognizer(target:self,action:#selector(hold(_:))); hold.minimumPressDuration = 0.42; hold.delegate = self; view.addGestureRecognizer(hold)
        let second = UITapGestureRecognizer(target:self,action:#selector(second(_:))); second.buttonMaskRequired = .secondary; second.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.indirectPointer.rawValue)]; second.delegate = self; view.addGestureRecognizer(second)
    }
    @discardableResult private func open(_ at:CGPoint) -> Bool {
        guard let view, let found = ask?(at) else { return false }
        KitMenu.open(view,found.from,ended:ended,tailed:tailed,sided:sided,found.load); return true
    }
    private var from = CGPoint.zero
    @objc private func hold(_ press:UILongPressGestureRecognizer) {
        let at = press.location(in:view)
        switch press.state {
        case .began: from = at; TouchFeedback.shared.play(.traitSnap); if !open(at) { press.isEnabled = false; press.isEnabled = true }
        // It only follows once the finger has really gone somewhere, so letting go does not press what came under it.
        case .changed: if let menu = KitMenu.now, hypot(at.x - from.x,at.y - from.y) > 14 { menu.track(press.location(in:menu)) }
        case .ended: if let menu = KitMenu.now, hypot(at.x - from.x,at.y - from.y) > 14 { menu.drop(press.location(in:menu)) }
        default: break
        }
    }
    @objc private func second(_ tap:UITapGestureRecognizer) { open(tap.location(in:view)) }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool { false }
}
extension UIControl {
    /// A press opens this menu. The list is made anew each time, so it always tells what is true.
    func opens(_ load:@escaping @MainActor () -> KitPage) {
        addAction(UIAction { [weak self] _ in guard let self else { return }; TouchFeedback.shared.play(.detent); KitMenu.open(self,bounds) { load() } },for:.touchUpInside)
        accessibilityTraits.insert(.button)
    }
}
