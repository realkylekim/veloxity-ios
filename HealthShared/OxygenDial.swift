import SwiftUI

/// A 270-degree scale shared by the nutrition and hydration instruments.
struct OxygenDial: View, Animatable {
    var progress: Double
    var tint: Color
    var track: Color = .white.opacity(0.16)

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let diameter = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let ticks = 40
            let level = min(max(progress, 0), 1) * Double(ticks)
            for index in 0..<ticks {
                let angle = (.pi / 180) * (135 + 270 * Double(index) / Double(ticks - 1))
                let dx = cos(angle) * diameter
                let dy = sin(angle) * diameter
                let major = index.isMultiple(of: 5)
                let inner = major ? 0.365 : 0.405
                var path = Path()
                path.move(to: CGPoint(x: center.x + inner * dx, y: center.y + inner * dy))
                path.addLine(to: CGPoint(x: center.x + 0.478 * dx, y: center.y + 0.478 * dy))
                let stroke = StrokeStyle(lineWidth: diameter * (major ? 0.022 : 0.014), lineCap: .round)
                context.stroke(path, with: .color(track), style: stroke)
                let intensity = min(max(level - Double(index), 0), 1)
                if intensity > 0 {
                    context.stroke(path, with: .color(tint.opacity(intensity)), style: stroke)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

nonisolated enum OxygenInstrument {
    static let night = Color(red: 0.049, green: 0.091, blue: 0.101)
    static let forest = Color(red: 0.085, green: 0.21, blue: 0.19)
    static let mint = Color(red: 0.49, green: 0.96, blue: 0.68)
    static let aqua = Color(red: 0.49, green: 0.87, blue: 0.97)
}
