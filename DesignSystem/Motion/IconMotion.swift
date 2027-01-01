import SwiftUI
import UIKit

/// A short movement that says what a control does: a message leaves, a loop
/// turns, a bell rings. Closing, going back, deleting and opening a page say
/// enough by happening, so those icons stay still.
enum IconMotion: CaseIterable {
    case lift, drop, nudge, turn, swing, pulse

    /// SF Symbol names and the names of the app's own drawings.
    init?(_ name: String) {
        let key = name.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { key.contains($0) } }
        if has("trash", "xmark", "slash", "stop", "minus", "chevron", "sidebar") { return nil }
        if has("square.and.arrow.up", "share", "arrow.up", "upload") { self = .lift }
        else if has("arrow.down", "tray", "download") { self = .drop }
        else if has("circlepath", "clockwise", "retry") { self = .turn }
        else if has("quote", "reply", "branch") { self = .nudge }
        else if has("bell", "bookmark", "pin") { self = .swing }
        else if has("speaker", "mic", "waveform", "voice") { self = .pulse }
        else { return nil }
    }

    private struct Pose { var x: CGFloat = 0, y: CGFloat = 0, angle: CGFloat = 0, scale: CGFloat = 1 }

    /// Offsets are in points for a 22-point icon.
    private var poses: [Pose] {
        switch self {
        case .lift: [.init(y: 1.5, scale: 0.96), .init(y: -4.5, scale: 1.06), .init(y: 0.8)]
        case .drop: [.init(y: -1.5, scale: 0.96), .init(y: 4, scale: 1.06), .init(y: -0.8)]
        case .nudge: [.init(x: 1.2, scale: 0.97), .init(x: -4, scale: 1.05), .init(x: 0.8)]
        case .turn: [.init(angle: -0.22, scale: 0.94), .init(angle: .pi * 0.62, scale: 1.08), .init(angle: .pi + 0.16)]
        case .swing: [.init(angle: 0.24, scale: 1.08), .init(angle: -0.17, scale: 1.06), .init(angle: 0.08)]
        case .pulse: [.init(scale: 1.16), .init(scale: 0.95), .init(scale: 1.07)]
        }
    }

    /// Additive, so a press scale or a layout pass on the same view survives it.
    @MainActor func play(on view: UIView?, strength: CGFloat = 1) {
        guard let view, view.window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let size = max(1, view.bounds.height) / 22 * strength
        let mirrored: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let full = poses
        let move = CAKeyframeAnimation(keyPath: "transform")
        var frames = [CATransform3DIdentity]
        for pose in full {
            var t = CATransform3DMakeTranslation(pose.x * size * mirrored, pose.y * size, 0)
            t = CATransform3DRotate(t, pose.angle, 0, 0, 1)
            let s = 1 + (pose.scale - 1) * strength
            frames.append(CATransform3DScale(t, s, s, 1))
        }
        // A half turn ends where it began, because the symbol meets itself.
        frames.append(self == .turn ? CATransform3DMakeRotation(.pi * 2, 0, 0, 1) : CATransform3DIdentity)
        move.values = frames.map { NSValue(caTransform3D: $0) }
        move.keyTimes = self == .turn ? [0, 0.14, 0.5, 0.76, 1] : [0, 0.2, 0.5, 0.78, 1]
        move.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        move.duration = self == .turn ? 0.56 : 0.46
        view.layer.removeAnimation(forKey: "icon")
        view.layer.add(move, forKey: "icon")
    }
}

/// The same table for SwiftUI controls. Plays when pressed, focused or hovered.
struct IconResponse: ViewModifier {
    let motion: IconMotion?
    let active: Bool
    @State private var hovering = false
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Pose { var x = 0.0, y = 0.0, angle = 0.0, scale = 1.0 }

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: Pose(), trigger: count) { view, pose in
                view.scaleEffect(pose.scale).rotationEffect(.degrees(pose.angle)).offset(x: pose.x, y: pose.y)
            } keyframes: { _ in
                KeyframeTrack(\.x) {
                    CubicKeyframe(motion == .nudge ? -4 : 0, duration: 0.14)
                    CubicKeyframe(motion == .nudge ? 0.8 : 0, duration: 0.14)
                    SpringKeyframe(0, duration: 0.24)
                }
                KeyframeTrack(\.y) {
                    CubicKeyframe(motion == .lift ? -4.5 : motion == .drop ? 4 : 0, duration: 0.16)
                    SpringKeyframe(0, duration: 0.34, spring: .bouncy)
                }
                KeyframeTrack(\.angle) {
                    CubicKeyframe(motion == .turn ? 190 : motion == .swing ? 14 : 0, duration: 0.2)
                    CubicKeyframe(motion == .turn ? 366 : motion == .swing ? -10 : 0, duration: 0.18)
                    CubicKeyframe(motion == .turn ? 360 : 0, duration: 0.16)
                }
                KeyframeTrack(\.scale) {
                    CubicKeyframe(motion == .pulse ? 1.16 : 1.05, duration: 0.12)
                    CubicKeyframe(motion == .pulse ? 0.96 : 1.04, duration: 0.16)
                    SpringKeyframe(1, duration: 0.24)
                }
            }
            .onHover { if $0, !hovering { play() }; hovering = $0 }
            .onChange(of: active) { _, now in if now { play() } }
    }

    private func play() { if motion != nil, !reduceMotion { count += 1 } }
}

extension View {
    func iconResponse(_ motion: IconMotion?, when active: Bool) -> some View { modifier(IconResponse(motion: motion, active: active)) }
}

extension EnvironmentValues {
    /// Set by a button style while its control is held.
    @Entry var iconPressed = false
}

/// A symbol that answers its own button.
struct PressedIcon: View {
    let name: String
    @Environment(\.iconPressed) private var pressed
    init(_ name: String) { self.name = name }
    var body: some View { Image(icon: name).iconResponse(IconMotion(name), when: pressed) }
}
