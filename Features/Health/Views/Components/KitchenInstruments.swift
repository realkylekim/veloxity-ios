import SwiftUI

func healthText(_ key:String) -> String {
    L10n.string("health."+key,table:.health)
}

enum JournalInk {
    static let water = OxygenColor.water
    static let energy = OxygenColor.warm
    static let title = Font.face(.largeTitle, design: .serif, weight: .semibold)
    static let snap = Animation.interpolatingSpring(mass: 1, stiffness: 394, damping: 30)
}

/// A 24-hour clock. Hollow marks are planned meals, filled ones are real
/// journal entries. Water sits on its own inner track so a drink and a meal
/// at the same time are both visible. The photograph is never used as data.
struct JournalPlate: View {
    var meals: [MealEntry]
    var drinks: [WaterSip]
    let now: Date
    let diameter: CGFloat

    private var photograph: UIImage? {
        guard let data = meals.first(where: { $0.photoData != nil })?.photoData else { return nil }
        return UIImage(data: data)
    }

    var body: some View {
        let calendar = Calendar.current
        let food = meals.map { Self.minute($0.timestamp, calendar) }
        let sips = drinks.compactMap { sip in
            calendar.isDate(sip.timestamp, inSameDayAs: now) ? Self.minute(sip.timestamp, calendar) : nil
        }
        let plans = MealWindow.all.filter { slot in !meals.contains { $0.mealType == slot.type } }
            .map { $0.hour * 60 + $0.minute }
        let current = Self.minute(now, calendar)
        let dish = diameter * 0.68
        ZStack {
            if let picture = photograph {
                Image(uiImage: picture).resizable().scaledToFill()
                    .frame(width: dish, height: dish).clipShape(Circle())
            } else if meals.isEmpty {
                Image("JournalBreakfast").resizable().scaledToFill()
                    .frame(width: dish, height: dish).scaleEffect(1.41)
                    .offset(y: dish * 0.017).clipShape(Circle())
            } else {
                VStack(spacing: 2) {
                    Text(meals.reduce(0) { $0 + $1.calories }, format: .number.precision(.fractionLength(0)))
                        .font(.face(size: diameter * 0.16, weight: .medium, design: .rounded))
                        .monospacedDigit().minimumScaleFactor(0.45).lineLimit(1)
                    Text(verbatim: "kcal").font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
                }.frame(width: dish * 0.84)
            }
            Canvas { layer, size in
                let r = size.width / 2
                func point(_ minute: Int, radius: CGFloat) -> CGPoint {
                    let angle = CGFloat(minute) * .pi / 720
                    return CGPoint(x: r + r * radius * sin(angle), y: r - r * radius * cos(angle))
                }
                for minute in stride(from: 0, to: 1440, by: 15) {
                    let hour = minute.isMultiple(of: 60)
                    let ink = minute <= current ? JournalInk.energy : OxygenColor.fieldSecondary.opacity(hour ? 0.65 : 0.35)
                    var tick = Path()
                    tick.move(to: point(minute, radius: 0.85))
                    tick.addLine(to: point(minute, radius: hour ? 0.76 : 0.81))
                    layer.stroke(tick, with: .color(ink), style: .init(lineWidth: hour ? 1.8 : 1, lineCap: .round))
                }
                for hour in [0, 6, 12, 18] {
                    let label = Text(hour.formatted()).font(.system(size: min(13, r * 0.12), weight: .semibold))
                        .foregroundColor(OxygenColor.fieldSecondary)
                    layer.draw(label, at: point(hour * 60, radius: 0.945))
                }
                func dot(_ minute: Int, _ distance: CGFloat, _ radius: CGFloat) -> Path {
                    let p = point(minute, radius: distance)
                    return Path(ellipseIn: .init(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
                }
                for minute in plans {
                    let ring = dot(minute, 0.8, 3.5)
                    layer.fill(ring, with: .color(OxygenColor.canvas))
                    layer.stroke(ring, with: .color(JournalInk.energy), lineWidth: 1.6)
                }
                for minute in food { layer.fill(dot(minute, 0.8, 4.5), with: .color(JournalInk.energy)) }
                for minute in sips { layer.fill(dot(minute, 0.72, 2.6), with: .color(JournalInk.water)) }
                var hand = Path()
                hand.move(to: point(current, radius: 0.7))
                hand.addLine(to: point(current, radius: 0.88))
                layer.stroke(hand, with: .color(OxygenColor.fieldInk), style: .init(lineWidth: 2.6, lineCap: .round))
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private static func minute(_ date: Date, _ calendar: Calendar) -> Int {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (time.hour ?? 0) * 60 + (time.minute ?? 0)
    }
}

struct JournalFill: View {
    let ratio: Double
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment:.leading) {
                Capsule().fill(ink.opacity(0.14))
                Capsule().fill(ink)
                    .frame(width:geo.size.width * min(1,max(0,ratio)))
                    .animation(reduced ? nil : .smooth(duration:0.42),value:ratio)
            }
        }.frame(height:7).accessibilityHidden(true)
    }
}
