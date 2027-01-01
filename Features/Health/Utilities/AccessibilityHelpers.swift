import SwiftUI

/// Helpers for Reduce Transparency and Dynamic Type friendly glass chrome.
enum AccessibilityHelpers {
    @MainActor
    static var reduceTransparency: Bool {
        UIAccessibility.isReduceTransparencyEnabled
    }
}

/// Liquid Glass chrome. Optional `tint` is **Glass.tint** (translucent), never an opaque fill.
struct OxygenGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    var interactive: Bool = true
    var tint: Color? = nil
    var circle: Bool = false
    /// Clear glass lets the color beneath the control show through.
    var clear: Bool = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background { fallbackBackground }
        } else if #available(iOS 26.0, *) {
            if circle {
                content.glassEffect(makeGlass(), in: Circle())
            } else {
                content.glassEffect(
                    makeGlass(),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
            }
        } else {
            content.background { legacyBackground }
        }
    }

    @available(iOS 26.0, *)
    private func makeGlass() -> Glass {
        // Prefer clear glass + soft tint so accents stay translucent, not opaque candy-pink.
        var glass: Glass = clear ? .clear : .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }

    @ViewBuilder
    private var fallbackBackground: some View {
        if circle {
            Circle().fill(fallbackFill)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(fallbackFill)
        }
    }

    @ViewBuilder
    private var legacyBackground: some View {
        ZStack {
            if circle {
                Circle().fill(.ultraThinMaterial)
                if let tint {
                    Circle().fill(tint.opacity(0.18))
                }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                if let tint {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint.opacity(0.18))
                }
            }
        }
    }

    private var fallbackFill: AnyShapeStyle {
        AnyShapeStyle(tint == nil ? OxygenColor.fieldCard : OxygenColor.accentSoft)
    }
}

extension View {
    /// Untinted or tinted Liquid Glass in a rounded rect. `tint` uses `Glass.tint`, not a solid fill.
    func oxygenGlass(
        cornerRadius: CGFloat = 24,
        interactive: Bool = true,
        tint: Color? = nil,
        clear: Bool = false
    ) -> some View {
        modifier(
            OxygenGlassModifier(
                cornerRadius: cornerRadius,
                interactive: interactive,
                tint: tint,
                circle: false,
                clear: clear
            )
        )
    }

    /// Single-layer circular Liquid Glass (no nested rings).
    func oxygenGlassCircle(interactive: Bool = true, tint: Color? = nil, clear: Bool = false) -> some View {
        modifier(
            OxygenGlassModifier(
                cornerRadius: 999,
                interactive: interactive,
                tint: tint,
                circle: true,
                clear: clear
            )
        )
    }

    /// Clear Liquid Glass for controls placed directly on the background.
    func canvasLens(cornerRadius: CGFloat = 22, interactive: Bool = true) -> some View {
        modifier(CanvasLensModifier(cornerRadius: cornerRadius, interactive: interactive, circle: false))
    }

    func canvasLensCircle(interactive: Bool = true) -> some View {
        modifier(CanvasLensModifier(cornerRadius: 999, interactive: interactive, circle: true))
    }
}

/// Dark mode gets a faint lift so a clear lens is still visible on near-black.
private struct CanvasLensModifier: ViewModifier {
    var cornerRadius: CGFloat
    var interactive: Bool
    var circle: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background { darkLift }
            .modifier(
                OxygenGlassModifier(
                    cornerRadius: cornerRadius,
                    interactive: interactive,
                    tint: nil,
                    circle: circle,
                    clear: true
                )
            )
    }

    @ViewBuilder
    private var darkLift: some View {
        if colorScheme == .dark {
            if circle {
                Circle().fill(Color.white.opacity(0.08))
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            }
        }
    }
}
