import SwiftUI

struct ProfileCardRow: View {
    var year: String

    var body: some View {
        NavigationLink(value: DietRoute.card) {
            ProfileActionRow(title: "Nutrition card", symbol: "person.text.rectangle", value: year)
        }
    }
}

struct ProfileActionRow: View {
    let title: String
    let symbol: String
    var value: String?

    var body: some View {
        HStack {
            Label(title, icon: symbol)
            Spacer()
            if let value {
                Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(OxygenColor.fieldSecondary)
            }
            Image(icon: "chevron.forward")
                .font(.face(.footnote,.semibold))
                .foregroundStyle(OxygenColor.fieldSecondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 52).contentShape(Rectangle())
    }
}
