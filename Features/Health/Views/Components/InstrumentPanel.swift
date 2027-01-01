import SwiftUI

/// Tactile category keys shared by the journal, Spaces and settings.
struct CategoryOrb: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 44

    var body: some View {
        Image(icon: symbol)
            .font(.face(size: size * 0.39, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(OxygenColor.fieldRaised, in: RoundedRectangle(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

extension MealType {
    var orbColor: Color { OxygenColor.accent }
}
