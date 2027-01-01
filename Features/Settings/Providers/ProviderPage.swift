import SwiftUI


/// One readable column on paper. Hairlines separate rows, not cards.
struct ProviderPage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) { content }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, TideTheme.margin).padding(.top, 14).padding(.bottom, 34)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .foregroundStyle(Color(uiColor: TideTheme.ink.color))
        .background(Color(uiColor: TideTheme.paper.color).ignoresSafeArea())
    }
}

struct ProviderHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: text).font(.headline).padding(.bottom, 4).accessibilityAddTraits(.isHeader) }
}
