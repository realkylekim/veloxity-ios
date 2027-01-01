import UIKit

/// A pencil on a computer: it presses at once like a mouse, while fingers go on moving the picture.
final class PencilTools:NSObject,UIPencilInteractionDelegate {
    private weak var hands:ScreenHands?
    /// When a pencil was last on the glass. A hand that rests beside it means nothing.
    private(set) var last:CFTimeInterval = 0
    /// Opens the panel of the computer.
    var menu:(()->Void)?
    init(_ hands:ScreenHands) { self.hands = hands; super.init(); hands.addInteraction(UIPencilInteraction(delegate:self)) }
    func touched(_ touches:Set<UITouch>) { if touches.contains(where:{ $0.type == .pencil }) { last = CACurrentMediaTime() } }
    /// Whether a single finger is most likely the hand that holds the pencil.
    var palm:Bool { CACurrentMediaTime() - last < 0.5 }
    private func act(_ chosen:UIPencilPreferredAction) {
        guard chosen != .ignore else { return }
        TouchFeedback.shared.play(.detent)
        if chosen == .showContextualPalette || chosen == .showInkAttributes || chosen == .showColorPalette { menu?() } else { hands?.second() }
    }
    func pencilInteraction(_ interaction:UIPencilInteraction,didReceiveTap tap:UIPencilInteraction.Tap) { act(UIPencilInteraction.preferredTapAction) }
    func pencilInteraction(_ interaction:UIPencilInteraction,didReceiveSqueeze squeeze:UIPencilInteraction.Squeeze) { if squeeze.phase == .ended { act(UIPencilInteraction.preferredSqueezeAction) } }
}
