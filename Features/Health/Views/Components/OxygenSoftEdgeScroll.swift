import SwiftUI

/// Horizontal scroller whose ends use the system soft scroll-edge effect.
/// Clear `safeAreaBar`s give the effect a region. Nothing is painted over the chips.
struct OxygenSoftEdgeScroll<Content: View>: View {
    var leading: CGFloat
    var trailing: CGFloat
    @ViewBuilder var content: () -> Content

    init(leading: CGFloat, trailing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.leading = leading
        self.trailing = trailing ?? leading
        self.content = content
    }

    var body: some View {
        let strip = ScrollView(.horizontal) {
            content()
                .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        if #available(iOS 26,*) {
            strip.scrollEdgeEffectStyle(.soft, for: .horizontal)
        .safeAreaBar(edge: .leading, spacing: 0) { bar(leading) }
        .safeAreaBar(edge: .trailing, spacing: 0) { bar(trailing) }
        } else { strip.contentMargins(.leading,leading).contentMargins(.trailing,trailing) }
    }

    private func bar(_ width: CGFloat) -> some View {
        Color.clear
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
