import SwiftUI

/// The character in a ring of real progress. Shared by the first download and
/// by the curtain, so both read as one wait.
struct CompanionRing: View {
    let look: CompanionCharacter
    let progress: Double
    let label: String
    let id: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        portrait
            .frame(width: 160, height: 160)
            .background(.white.opacity(0.045))
            .clipShape(.circle)
            .padding(19)
            .overlay {
                Circle().stroke(.white.opacity(0.07), lineWidth: 4.5)
                Circle().trim(from: 0, to: max(0.004, min(1, progress)))
                    .stroke(.white, style: .init(lineWidth: 4.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: progress)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier(id)
    }

    @ViewBuilder private var portrait: some View {
        #if COMPANION_STANDALONE
        CompanionAvatar.still(look.thumbnail)
        #else
        // Cut out of its scene: no background here can be mistaken for the stage.
        CompanionStill(look: look, kind: .cutout).id(look)
            .frame(width: 160, height: 200).offset(y: 22)
        #endif
    }
}

/// Covers the stage from the first moment until it holds steady with the right
/// character, scene, light and camera. Nothing half-built is ever shown.
struct CompanionCurtain: View {
    let look: CompanionCharacter
    let progress: Double
    /// Leaves room for the character picker underneath.
    let raised: Bool
    var layout: CompanionStageLayout?

    var body: some View {
        ZStack {
            CompanionAura(character: look, flowing: true)
            CompanionRing(look: look, progress: progress, label: companionText("companion.loading"), id: "companion.loading")
                .offset(y: raised ? -84 : 0)
                .modifier(CompanionRingPosition(layout: layout))
        }
        // A touch must not reach a stage that cannot be seen yet.
        .contentShape(.rect)
    }
}

struct CompanionRingPosition: ViewModifier {
    let layout: CompanionStageLayout?

    func body(content: Content) -> some View {
        if let layout, layout.split {
            content.frame(width: layout.portraitWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(layout.rightEdge, layout.inset)
        } else { content }
    }
}
