import SwiftUI

struct EmptyStateView: View {
    var title: String
    var message: String
    var systemImage: String
    var actionTitle: String?
    var action: (() -> Void)?
    var onCanvas: Bool = false

    var body: some View {
        VStack(spacing: 16) {
            InkDrawing(kind: InkSketch.kind(for: systemImage) ?? .journal, side: 104)
                .accessibilityHidden(true)
            Text(title)
                .font(.hubSerif(24, .title2))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(onCanvas ? OxygenColor.onCanvas : OxygenColor.formInk)
            Text(message)
                .font(.body)
                .foregroundStyle(onCanvas ? OxygenColor.onCanvasSecondary : OxygenColor.formSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
            if let actionTitle, let action {
                Button(action: action) {
                    Label(actionTitle, icon: "plus")
                        .font(.face(.body,.semibold))
                        .frame(minHeight: 44)
                }
                .oxygenGlassButton(prominent: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct LoadingOverlay: View {
    var message: String = "Loading"

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(OxygenColor.accent)
            Text(message)
                .font(.face(.subheadline,.medium))
        }
        .padding(28)
        .oxygenGlass(cornerRadius: 28, interactive: false, tint: OxygenColor.glassTint)
    }
}
