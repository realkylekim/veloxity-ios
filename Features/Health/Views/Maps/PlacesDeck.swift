import SwiftUI

/// Map card whose height is the finger while it is down, then springs to a detent.
/// The drag uses global translation so the card cannot lag behind itself.
struct PlacesDeck<Header: View, Content: View>: View {
    @Binding var expanded: Bool
    var collapsedHeight: CGFloat
    var expandedHeight: CGFloat
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shownHeight: CGFloat?
    @State private var startHeight: CGFloat = 0
    @State private var dragging = false
    @State private var dragAxis: Axis?

    private var restingHeight: CGFloat { expanded ? expandedHeight : collapsedHeight }
    private var height: CGFloat { shownHeight ?? restingHeight }
    private var midpoint: CGFloat { (collapsedHeight + expandedHeight) / 2 }

    var body: some View {
        VStack(spacing: 0) {
            grabber
            header()
                .padding(.horizontal, 16)
                .padding(.bottom, 2)
                .simultaneousGesture(deckDrag)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .modifier(CollapsedSheetDrag(active: !expanded, gesture: deckDrag))
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .oxygenGlass(cornerRadius: 30, interactive: false)
        .onAppear(perform: syncRestingIfNeeded)
        .onChange(of: expanded) { _, isExpanded in
            guard !dragging else { return }
            let target = isExpanded ? expandedHeight : collapsedHeight
            guard shownHeight != target else { return }
            withAnimation(reduceMotion ? nil : OxygenMotion.sheetSpring) {
                shownHeight = target
            }
        }
        .onChange(of: collapsedHeight) { _, _ in retargetForViewport() }
        .onChange(of: expandedHeight) { _, _ in retargetForViewport() }
        .onChange(of: expanded) { TouchFeedback.shared.play(expanded ? .expand : .retract) }
        .accessibilityAction(named: expanded ? "Collapse" : "Expand") {
            toggleExpanded()
        }
    }

    private var grabber: some View {
        Button(action: toggleExpanded) {
            Capsule()
                .fill(OxygenColor.fieldInk.opacity(0.26))
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Collapse places" : "Expand places")
        .highPriorityGesture(deckDrag)
    }

    private var deckDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                if dragAxis == nil {
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    guard dy > dx, dy > 8 else {
                        if dx > 8 { dragAxis = .horizontal }
                        return
                    }
                    dragAxis = .vertical
                    dragging = true
                    startHeight = height + value.translation.height
                }
                guard dragAxis == .vertical else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    shownHeight = resist(startHeight - value.translation.height)
                }
            }
            .onEnded { value in
                let vertical = dragAxis == .vertical
                dragAxis = nil
                guard vertical else {
                    dragging = false
                    return
                }
                let predicted = startHeight - value.predictedEndTranslation.height
                let expand = predicted > midpoint
                let target = expand ? expandedHeight : collapsedHeight
                dragging = false
                withAnimation(reduceMotion ? nil : OxygenMotion.sheetSpring) {
                    expanded = expand
                    shownHeight = target
                }
            }
    }

    private func toggleExpanded() {
        withAnimation(reduceMotion ? nil : OxygenMotion.sheetSpring) {
            expanded.toggle()
        }
    }

    private func syncRestingIfNeeded() {
        if shownHeight == nil {
            shownHeight = restingHeight
        }
    }

    private func retargetForViewport() {
        guard !dragging else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            shownHeight = restingHeight
        }
    }

    /// 1:1 between the detents. Past either end the card resists, it does not stop dead.
    private func resist(_ proposed: CGFloat) -> CGFloat {
        if proposed > expandedHeight {
            return expandedHeight + rubber(proposed - expandedHeight, span: 64)
        }
        if proposed < collapsedHeight {
            return collapsedHeight - rubber(collapsedHeight - proposed, span: 48)
        }
        return proposed
    }

    private func rubber(_ overshoot: CGFloat, span: CGFloat) -> CGFloat {
        let coefficient: CGFloat = 0.55
        return (overshoot * span * coefficient) / (span + coefficient * overshoot)
    }
}

/// While the card is collapsed, a vertical drag on the list moves the card instead of the scroller.
private struct CollapsedSheetDrag<G: Gesture>: ViewModifier {
    var active: Bool
    var gesture: G

    func body(content: Content) -> some View {
        if active {
            content.highPriorityGesture(gesture)
        } else {
            content
        }
    }
}
