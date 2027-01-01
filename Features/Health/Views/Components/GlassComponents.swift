import SwiftUI

/// System Liquid Glass capsule. `accent` uses the prominent style. No custom fill or stroke.
struct GlassCapsuleButton: View {
    var title: String
    var systemImage: String?
    var accent: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(icon: systemImage)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.body)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .oxygenGlassButton(prominent: accent)
        .accessibilityLabel(title)
    }
}

/// Circular accent control. The system draws the glass; this view does not.
struct JellyAccentButton: View {
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(icon: systemImage)
                .font(.face(.title2,.bold))
                .frame(width: 44, height: 44)
        }
        .oxygenGlassButton(prominent: true, shape: .circle)
        .accessibilityLabel(systemImage)
    }
}

/// Liquid Glass column locked to its own height. The glass must not inherit a flexible parent frame.
struct GlassBar: View {
    var height: CGFloat
    var cornerRadius: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(height > 0 ? OxygenColor.accent.gradient : OxygenColor.fieldSecondary.opacity(0.22).gradient)
            .frame(maxWidth: .infinity)
            .frame(height: max(3, height))
            .accessibilityHidden(true)
    }
}

/// Leading and trailing progressive blur for a horizontal scroller.
/// No SwiftUI recipe for this lived in the design database, so this is a masked material.
struct EdgeProgressiveBlur: View {
    var width: CGFloat = 40

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 0) {
            edge(.leading)
            Spacer(minLength: 0)
            edge(.trailing)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func edge(_ side: HorizontalEdge) -> some View {
        let fade = LinearGradient(
            stops: side == .leading
                ? [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.72), location: 0.42),
                    .init(color: .black.opacity(0.28), location: 0.72),
                    .init(color: .clear, location: 1)
                ]
                : [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.28), location: 0.28),
                    .init(color: .black.opacity(0.72), location: 0.58),
                    .init(color: .black, location: 1)
                ],
            startPoint: .leading,
            endPoint: .trailing
        )
        return Group {
            if reduceTransparency {
                Rectangle().fill(OxygenColor.canvas)
            } else {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .frame(width: width)
        .mask(fade)
    }
}

/// Content well — frosted glass card.
struct GlassWell<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var tinted: Bool = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .oxygenGlass(
                cornerRadius: cornerRadius,
                interactive: false,
                tint: tinted ? OxygenColor.glassTint : nil
            )
    }
}

/// Circular system Liquid Glass icon button.
struct GlassIconButton: View {
    var systemImage: String
    var tinted: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(icon: systemImage)
                .font(.face(.body,.semibold))
                .frame(width: 44, height: 44)
        }
        .oxygenGlassButton(prominent: tinted, shape: .circle)
        .accessibilityLabel(systemImage)
    }
}

enum OxygenGlassButtonShape {
    case capsule
    case circle
    case rounded(CGFloat)
}

extension View {
    @ViewBuilder
    func oxygenGlassButton(prominent: Bool = false, shape: OxygenGlassButtonShape = .capsule) -> some View {
        let border: ButtonBorderShape = switch shape {
        case .capsule: .capsule
        case .circle: .circle
        case .rounded(let radius): .roundedRectangle(radius: radius)
        }
        if #available(iOS 26, *) {
            if prominent { self.foregroundStyle(OxygenColor.canvas).buttonStyle(.glassProminent).buttonBorderShape(border).tint(OxygenColor.accent) }
            else { self.buttonStyle(.glass).buttonBorderShape(border).foregroundStyle(OxygenColor.fieldInk) }
        } else if prominent {
            self.foregroundStyle(OxygenColor.canvas).buttonStyle(.borderedProminent).buttonBorderShape(border)
        } else {
            self.buttonStyle(.bordered).buttonBorderShape(border)
        }
    }
}

/// Adaptive reading surface behind navigation and glass controls.
struct OxygenAtmosphereBackground: View {
    var body: some View {
        OxygenColor.canvas
        .ignoresSafeArea()
    }
}

extension View {
    /// Clear system chrome so `OxygenAtmosphereBackground` shows through.
    func oxygenClearChrome() -> some View {
        self
            .scrollContentBackground(.hidden)
            .toolbarBackground(.hidden, for: .navigationBar)
            .background(.clear)
            .containerBackground(.clear, for: .navigation)
    }

    /// Progressive material fade behind pinned footers (Find My / Maps CTAs).
    func oxygenProgressiveBlurFooter() -> some View {
        modifier(OxygenProgressiveBlurFooterModifier())
    }
}

private struct OxygenProgressiveBlurFooterModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(alignment: .top) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black.opacity(0.45), location: 0.32),
                                .init(color: .black, location: 0.62),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .padding(.top, -28)
                    .ignoresSafeArea(edges: .bottom)
            }
    }
}
