import ObjectiveC
import UIKit

private nonisolated(unsafe) var nameKey: UInt8 = 0
extension UIImage {
    /// The symbol an image was made from, so its button can move in character.
    var iconName: String? {
        get { objc_getAssociatedObject(self, &nameKey) as? String }
        set { objc_setAssociatedObject(self, &nameKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC) }
    }
    func named(_ icon: String) -> UIImage { iconName = icon; return self }
}

/// A list that already moves its icons as a highlight travels through it.
@MainActor protocol IconManaged: UIView {}

/// Watches one window and answers a press, a pointer or keyboard focus on any
/// button whose icon has a movement of its own. It never takes a touch for itself.
@MainActor final class IconTouches: NSObject, UIGestureRecognizerDelegate {
    private static var key: UInt8 = 0
    private weak var window: UIWindow?
    private weak var hovered: UIView?

    static func watch(_ window: UIWindow) {
        guard objc_getAssociatedObject(window, &key) == nil else { return }
        objc_setAssociatedObject(window, &key, IconTouches(window), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private init(_ window: UIWindow) {
        self.window = window
        super.init()
        let touch = TouchDown { [weak self] in self?.play(on: $0) }
        touch.delegate = self
        touch.cancelsTouchesInView = false
        touch.delaysTouchesBegan = false
        touch.delaysTouchesEnded = false
        window.addGestureRecognizer(touch)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hover(_:)))
        hover.delegate = self
        hover.cancelsTouchesInView = false
        window.addGestureRecognizer(hover)
        NotificationCenter.default.addObserver(self, selector: #selector(focus(_:)), name: UIFocusSystem.didUpdateNotification, object: nil)
    }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        guard let window, gesture.state == .began || gesture.state == .changed else { hovered = nil; return }
        let target = Self.button(from: window.hitTest(gesture.location(in: window), with: nil))
        guard target !== hovered else { return }
        hovered = target
        if let target { play(on: target) }
    }

    @objc private func focus(_ note: Notification) {
        guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              let view = context.nextFocusedView, view.window === window else { return }
        play(on: view)
    }

    private static func button(from view: UIView?) -> UIButton? {
        var next = view
        while let current = next {
            // Voice keeps its own choreography.
            if current is IconManaged || String(describing: type(of: current)).hasPrefix("Voice") { return nil }
            if let button = current as? UIButton {
                var parent = button.superview
                while let up = parent {
                    if up is IconManaged || String(describing: type(of: up)).hasPrefix("Voice") { return nil }
                    parent = up.superview
                }
                return button
            }
            next = current.superview
        }
        return nil
    }

    private func play(on view: UIView) {
        guard let button = Self.button(from: view), button.isEnabled else { return }
        let pressed = button as? PressFeedbackButton
        let icon = pressed?.iconView ?? button.imageView ?? button.subviews.lazy.compactMap { $0 as? UIImageView }.first
        // Photographs and avatars are content. Only icon-sized drawings move.
        let drawing = (icon as? UIImageView)?.image
        guard let icon, drawing != nil, (8...44).contains(icon.bounds.height), icon.bounds.width <= 44 else { return }
        IconMotion(pressed?.iconName ?? drawing?.iconName ?? button.currentImage?.iconName ?? "")?.play(on: icon)
    }
}

private final class TouchDown: UIGestureRecognizer {
    private let began: (UIView) -> Void
    init(_ began: @escaping (UIView) -> Void) { self.began = began; super.init(target: nil, action: nil) }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let view = touches.first?.view { began(view) }
        state = .failed
    }
}
