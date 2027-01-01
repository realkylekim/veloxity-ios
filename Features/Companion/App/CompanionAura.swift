import SwiftUI

/// Black stage with the character's light pooling along the edges of the glass.
/// Still behind a page that is read, liquid while something is loading.
struct CompanionAura: View {
    let character: CompanionCharacter
    var flowing = false
    @Environment(\.accessibilityReduceTransparency) private var plain
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var opened = Date()

    var body: some View {
        ZStack {
            Color.black
            if !plain {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: !flowing || reduceMotion || phase != .active)) { timeline in
                    let time = flowing && !reduceMotion ? timeline.date.timeIntervalSince(opened) : 0
                    Rectangle().fill(.black).visualEffect { [character] content, proxy in
                        content.colorEffect(Self.liquid(character.aura, size: proxy.size, time: time))
                    }
                }
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }

    nonisolated private static func liquid(_ tint: (Color, Color), size: CGSize, time: Double) -> Shader {
        ShaderLibrary.companionLiquidAura(.float2(size), .float(time), .color(tint.0), .color(tint.1))
    }
}

extension CompanionCharacter {
    /// Two lights that belong to the character.
    nonisolated var aura: (Color, Color) {
        switch identity {
        case .lumine, .ribbon: (Color(red: 0.22, green: 0.55, blue: 0.95), Color(red: 1, green: 0.62, blue: 0.24))
        }
    }
}
