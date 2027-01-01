import SwiftUI

/// Shared motion tokens. Respect Reduce Motion by collapsing to instant changes.
enum OxygenMotion {
    static let sheetSpring = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let selectionSpring = Animation.spring(response: 0.32, dampingFraction: 0.78)
    static let appear = Animation.spring(response: 0.45, dampingFraction: 0.84)
}

extension View {
    /// Floating Liquid Glass sheet: medium by default, expandable to large; grabber visible.
    func oxygenFloatingSheet(
        detents: Set<PresentationDetent> = [.medium, .large],
        interactThroughMedium: Bool = false
    ) -> some View {
        modifier(
            OxygenFloatingSheetModifier(
                detents: detents,
                interactThroughMedium: interactThroughMedium,
                selection: nil
            )
        )
    }

    func oxygenFloatingSheet(
        detents: Set<PresentationDetent> = [.medium, .large],
        selection: Binding<PresentationDetent>,
        interactThroughMedium: Bool = false
    ) -> some View {
        modifier(
            OxygenFloatingSheetModifier(
                detents: detents,
                interactThroughMedium: interactThroughMedium,
                selection: selection
            )
        )
    }
}

private struct OxygenFloatingSheetModifier: ViewModifier {
    var detents: Set<PresentationDetent>
    var interactThroughMedium: Bool
    var selection: Binding<PresentationDetent>?

    func body(content: Content) -> some View {
        Group {
            if let selection {
                content.presentationDetents(detents, selection: selection)
            } else {
                content.presentationDetents(detents)
            }
        }
        .presentationDragIndicator(.visible)
        // Match device continuous corners so the sheet isn't hard-truncated at the bezel.
        .presentationCornerRadius(34)
        .presentationContentInteraction(.scrolls)
        .modifier(SheetBackgroundInteraction(enabled: interactThroughMedium))
    }
}

private struct SheetBackgroundInteraction: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.presentationBackgroundInteraction(.enabled(upThrough: .medium))
        } else {
            content
        }
    }
}

/// Pin appear / selection pulse for map annotations.
struct MapPinButton: View {
    var name: String
    var selected: Bool
    var action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        Button(action: action) {
            Image(icon: "fork.knife")
                .font(.face(.headline,.semibold))
                .foregroundStyle(.white)
                .frame(width: 44,height: 44)
                .background(selected ? Color(red:0.21,green:0.36,blue:0.92) : Color.black,in:Circle())
                .overlay { Circle().stroke(.white, lineWidth: selected ? 3 : 1.5) }
                .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
                .scaleEffect(appeared ? (selected ? 1.08 : 1.0) : 0.88)
                .opacity(appeared ? 1 : 0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onAppear {
            withAnimation(reduceMotion ? nil : OxygenMotion.appear) {
                appeared = true
            }
        }
    }
}
