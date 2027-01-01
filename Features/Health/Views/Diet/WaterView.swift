import SwiftUI
import UIKit

struct WaterView: View {
    var body: some View {
        NavigationStack {
            WaterScreen()
        }
    }
}

enum TideInk { static let blue = OxygenColor.water }

struct WaterScreen: View {
    @State private var sharingProgress = false
    @State private var diet = DietLibrary.shared
    @Environment(\.journalWidth) private var journalWidth
    @State private var amount = 250
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private let goals = [2000, 2500, 2800, 3000]
    @Environment(\.journalDay) private var day
    private var today: Int { diet.water(on: day) }
    private var lifetime: Int { diet.lifetimeMilliliters }
    private var level: Double { Double(today) / Double(max(1, diet.waterGoalMilliliters)) }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let width = journalWidth ?? geometry.size.width
            let wide = width >= 530 && !typeSize.isAccessibilitySize
            let headingWide = width >= 540 && typeSize <= .xLarge
            let tablet = headingWide && width >= 830 && UIDevice.current.userInterfaceIdiom == .pad
            let diameter = max(182, min(wide ? (width - 80) * 0.50 : width - 70, min(370, height - (wide ? 230 : 390))))
            ScrollView {
                VStack(spacing: 0) {
                    header.padding(.horizontal, tablet ? 40 : 20)
                        .padding(.top, 12)
                        .frame(maxWidth: headingWide ? 1120 : 590)
                    let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 28)) : AnyLayout(VStackLayout(spacing: 16))
                    columns {
                        readout(diameter: diameter).frame(maxWidth: .infinity)
                        VStack(spacing: 24) {
                            controls
                            drinks
                        }.frame(maxWidth: 420)
                    }
                    .frame(maxWidth: 960)
                    .padding(.horizontal, 20)
                    .padding(.top, wide ? 26 : 14)
                }
                .padding(.bottom, 20)
                .frame(width: width)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(OxygenColor.canvas.ignoresSafeArea())
        .tint(TideInk.blue)
    }

    private var header: some View {
        JournalHeading(icon: "calendar", openLabel: String(localized: "Water history"),
                       shareLabel: String(localized: "Share water progress"), share: {
            TouchFeedback.shared.play(.expand)
            sharingProgress = true
        }) {
            Text(healthText("water")).font(JournalInk.title)
                .accessibilityAddTraits(.isHeader)
        } destination: {
            history
        }
        .sheet(isPresented: $sharingProgress) { LocalTextShareSheet(text: shareText) }
    }

    private func readout(diameter: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                WaterVessel(saved: min(level, 1), proposed: min(1, level + Double(amount) / Double(max(1, diet.waterGoalMilliliters))))
                    .accessibilityHidden(true)
                VStack(spacing: 2) {
                    Image(icon: "drop.fill").foregroundStyle(TideInk.blue)
                        .font(.face(size: diameter * 0.078))
                        .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : today)
                    Text(today.formatted())
                        .font(.face(size: diameter * 0.21, weight: .medium))
                        .tracking(-1.4)
                        .minimumScaleFactor(0.43).lineLimit(1)
                        .contentTransition(.numericText(value: Double(today)))
                    Text(healthText("waterToday")).font(.subheadline).foregroundStyle(OxygenColor.fieldSecondary)
                    Text(level, format: .percent.precision(.fractionLength(0)))
                        .font(.face(.footnote, .semibold)).monospacedDigit().foregroundStyle(TideInk.blue)
                        .padding(.top, 3)
                }
                .frame(maxWidth: diameter * 0.59)
            }
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(healthText("water"))
            .accessibilityValue(today.formatted() + " ml, " + level.formatted(.percent))
                HStack(spacing: 9) {
                    Text(healthText("waterGoal") + "  " + diet.waterGoalMilliliters.formatted() + " ml")
                        .monospacedDigit()
                    ChoiceMark(count: goals.count, at: goals.firstIndex(of: diet.waterGoalMilliliters))
                }
                .font(.face(.subheadline,.semibold)).frame(minHeight: 44)
                .unfolds(healthText("waterGoal"), selection: Bindable(diet).waterGoalMilliliters) {
                    ForEach(goals, id: \.self) { goal in Text("\(goal.formatted()) ml").tag(goal) }
                }
            .accessibilityLabel(healthText("waterGoal"))
            .accessibilityValue(diet.waterGoalMilliliters.formatted() + " ml")
        }
        .animation(reduceMotion ? nil : JournalInk.snap, value: today)
        .animation(reduceMotion ? nil : .smooth(duration: 0.17), value: amount)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            PourScale(amount: $amount)
            Button {
                let previous = today
                diet.addWater(milliliters: amount)
                let total = today
                guard total > previous else { return }
                let goal = diet.waterGoalMilliliters
                TouchFeedback.shared.play(previous < goal && total >= goal ? .waterGoal : .pour)
            } label: {
                HStack(spacing: 9) {
                    Image(icon: "plus").fontWeight(.bold)
                    Text(L10n.format("health.pour", table: .health, amount.formatted() + " ml")).monospacedDigit().contentTransition(.numericText())
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule)
            .tint(TideInk.blue).foregroundStyle(OxygenColor.canvas)
            .accessibilityIdentifier("health.water.pour")
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: today)
    }

    private var drinks: some View {
        let saved = diet.sips.filter { Calendar.current.isDate($0.timestamp, inSameDayAs: day) }
        return LazyVStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(healthText("sips")).font(.face(.title3, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 2)
                if !saved.isEmpty {
                    Button {
                        diet.undoLastSip()
                        TouchFeedback.shared.play(.retract)
                    } label: {
                        Image(icon: "arrow.uturn.backward").frame(width: 44, height: 44)
                    }
                    .buttonStyle(OxygenPressStyle())
                    .accessibilityIdentifier("health.water.undoLast")
                    .accessibilityLabel(L10n.string("Undo"))
                    .accessibilityValue(saved.last.map { $0.milliliters.formatted() + " ml" } ?? "")
                }
            }
            if saved.isEmpty {
                Text(healthText("noWater")).font(.subheadline)
                    .foregroundStyle(OxygenColor.fieldSecondary)
            } else {
                ForEach(saved.reversed()) { sip in
                    HStack(spacing: 12) {
                        Text(sip.timestamp, style: .time).foregroundStyle(OxygenColor.fieldSecondary)
                        JournalFill(ratio: Double(sip.milliliters) / 1000, ink: TideInk.blue)
                        Text(sip.milliliters.formatted() + " ml")
                    }
                    .font(.subheadline.monospacedDigit())
                    .frame(minHeight: 30)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: saved.count)
    }

    private var history: some View {
        JournalScroll {
            VStack(alignment: .leading, spacing: 30) {
                WaterHistoryView(record: WaterRecord(sips: diet.sips, goal: diet.waterGoalMilliliters))
                weekChart
                VStack(alignment: .leading, spacing: 7) {
                    Text("Lifetime water").font(.headline)
                    Text("\(lifetime.formatted()) ml").font(.face(.title, weight: .bold))
                    if lifetime > 0 {
                        Text(sinceLine)
                        Text(poolLine).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: 560).padding(20).frame(maxWidth: .infinity)
        }
        .navigationTitle("Water history")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private var weekChart: some View {
        let days = diet.recentDays()
        let ceiling = Swift.max(days.map(\.milliliters).max() ?? 0, diet.waterGoalMilliliters)
        let summary = days.map { day in
            "\(day.isToday ? "today, " : "")\(day.label) \(day.milliliters) milliliters"
        }.joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 12) {
            Text(healthText("lastWeek"))
                .font(.face(.title3,.bold))
                .foregroundStyle(OxygenColor.onCanvas)
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(days) { day in
                    let fraction = ceiling > 0 ? Double(day.milliliters) / Double(ceiling) : 0
                    VStack(spacing: 8) {
                        Text(day.milliliters.formatted())
                            .font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                        RoundedRectangle(cornerRadius: 5)
                            .fill(TideInk.blue.opacity(day.isToday ? 1 : 0.55))
                            .frame(height: max(2, 90 * fraction))
                        Text(day.label)
                            .font(.caption2.weight(day.isToday ? .bold : .medium))
                            .foregroundStyle(OxygenColor.onCanvas)
                            .underline(day.isToday, color: OxygenColor.onCanvas)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 128, alignment: .bottom)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Water this week")
        .accessibilityValue(summary)
    }

    private var poolLine: String {
        guard lifetime > 0 else { return "Nothing logged yet" }
        let percent = diet.olympicPoolPercent.formatted(.number.precision(.fractionLength(4)))
        return "\(percent)% of an Olympic swimming pool"
    }

    private var sinceLine: String {
        let when = diet.memberSince.formatted(.dateTime.day().month(.abbreviated).year())
        guard lifetime > 0 else {
            return "Water in Veloxity Health."
        }
        let liters = (Double(lifetime) / 1000).formatted(.number.precision(.fractionLength(1)))
        return "You logged \(liters) L of water in Veloxity Health since \(when)."
    }

    private var shareText: String {
        "\(sinceLine) \(poolLine)."
    }
}

/// Each target represents 25 ml. The native scroll view handles touch, inertia and snapping.
private struct PourScale: View {
    @Binding var amount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var marker

    var body: some View {
        VStack(spacing: 6) {
            WaterRuler(amount: $amount)
                .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing))
                .overlay {
                    Capsule().fill(TideInk.blue).frame(width: 4,height: 44).allowsHitTesting(false)
                }
            .frame(height: 48)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pour size")
            .accessibilityValue("\(amount) milliliters")
            .accessibilityAdjustableAction { direction in
                select(min(1000, max(25, amount + (direction == .increment ? 25 : -25))))
            }
            HStack(spacing: 8) {
                ForEach([150, 250, 350, 500], id: \.self) { value in
                    Button { select(value) } label: {
                        Text(value.formatted())
                            .font(.face(.callout, weight: amount == value ? .bold : .medium))
                            .foregroundStyle(amount == value ? TideInk.blue : Color.secondary)
                            .lineLimit(1).minimumScaleFactor(0.65)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if amount == value { Circle().fill(TideInk.blue).frame(width: 5, height: 5).matchedGeometryEffect(id: "amount", in: marker) }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(OxygenPressStyle())
                    .accessibilityLabel("\(value) milliliters")
                    .accessibilityIdentifier("health.water.size." + String(value))
                    .accessibilityAddTraits(amount == value ? .isSelected : [])
                }
            }
            .frame(maxWidth: 336)
        }
        .animation(reduceMotion ? nil : JournalInk.snap, value: amount)
    }

    private func select(_ value: Int) {
        guard value != amount else { return }
        amount = value
        TouchFeedback.shared.play(.waterTick)
    }
}

/// Two independently animated waterlines show the logged amount and the
/// next pour. Only the lower one counts toward the daily total.
private struct WaterVessel: View, Animatable {
    var saved: Double
    var proposed: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(saved, proposed) }
        set { saved = newValue.first; proposed = newValue.second }
    }

    var body: some View {
        Canvas { layer, size in
            let d = min(size.width, size.height)
            let body = CGRect(x: d * 0.095, y: 3, width: d * 0.81, height: d - 6)
            let shell = Path(roundedRect: body, cornerRadius: d * 0.18)
            let blue = TideInk.blue
            layer.fill(shell, with: .color(blue.opacity(0.065)))
            layer.stroke(shell, with: .color(blue.opacity(0.36)), lineWidth: 1.5)
            layer.clip(to: shell)
            for (value, preview) in [(proposed, true), (saved, false)] where value > 0 {
                let edge = body.maxY - body.height * CGFloat(min(1, max(0, value)))
                let amplitude = min(d * 0.06, body.maxY - edge)
                var wave = Path()
                wave.move(to: .init(x: body.minX, y: edge))
                wave.addCurve(to: .init(x: body.maxX, y: edge),
                    control1: .init(x: d * 0.42, y: edge - amplitude),
                    control2: .init(x: d * 0.58, y: edge + amplitude))
                layer.stroke(wave, with: .color(blue.opacity(preview ? 0.5 : 1)),
                             style: .init(lineWidth: preview ? 1 : 2.5, dash: preview ? [4, 4] : []))
                wave.addLine(to: .init(x: body.maxX, y: body.maxY))
                wave.addLine(to: .init(x: body.minX, y: body.maxY))
                wave.closeSubpath()
                let top = blue.opacity(preview ? 0.14 : 0.34)
                let foot = blue.opacity(preview ? 0.08 : 0.14)
                layer.fill(wave, with: .linearGradient(.init(colors: [top, foot]),
                    startPoint: .init(x: 0, y: edge), endPoint: .init(x: 0, y: body.maxY)))
            }
            for tick in 2...18 {
                let height = body.minY + body.height * CGFloat(tick) / 20
                let major = tick.isMultiple(of: 5)
                var mark = Path()
                mark.move(to: .init(x: body.minX + 7, y: height))
                mark.addLine(to: .init(x: body.minX + d * (major ? 0.10 : 0.057), y: height))
                layer.stroke(mark, with: .color(blue.opacity(major ? 0.95 : 0.42)),
                             style: .init(lineWidth: major ? 2.5 : 1.2, lineCap: .round))
            }
        }
    }
}

private struct WaterRuler: UIViewRepresentable {
    @Binding var amount: Int
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeUIView(context: Context) -> Track {
        let track = Track()
        track.onTick = { value, speed, distance in
            guard value != amount else { return }
            amount = value
            TouchFeedback.shared.play(.waterTick,velocity:speed,distance:distance)
        }
        return track
    }

    func updateUIView(_ view: Track, context: Context) {
        view.setAmount(amount, animated: !reduced && view.window != nil)
    }

    final class Track: UIScrollView, UIScrollViewDelegate {
        private let pitch: CGFloat = 18
        private var selected = 250
        private var lastSize = CGSize.zero
        private var programmatic = false
        var onTick: ((Int,CGFloat,CGFloat) -> Void)?

        init() {
            super.init(frame: .zero)
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            decelerationRate = .fast
            semanticContentAttribute = .forceLeftToRight
            for index in 1...40 {
                let major = index.isMultiple(of: 4)
                let mark = UIView()
                mark.bounds.size = CGSize(width: major ? 2 : 1.5,height: major ? 26 : 14)
                mark.center = CGPoint(x: CGFloat(index - 1) * pitch, y: 24)
                mark.backgroundColor = .label.withAlphaComponent(major ? 0.50 : 0.21)
                mark.layer.cornerRadius = 1
                mark.isUserInteractionEnabled = false
                addSubview(mark)
            }
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            delegate = self
        }
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.size != lastSize else { return }
            lastSize = bounds.size
            programmatic = true
            contentSize = CGSize(width: pitch * 39, height: bounds.height)
            contentInset = .init(top: 0, left: bounds.width / 2, bottom: 0, right: bounds.width / 2)
            setContentOffset(offset(for: selected), animated: false)
            programmatic = false
        }

        private func offset(for value: Int) -> CGPoint {
            CGPoint(x: CGFloat(value / 25 - 1) * pitch - bounds.width / 2, y: 0)
        }

        private func nearest(_ x: CGFloat) -> Int {
            min(40, max(1, Int((x / pitch).rounded()) + 1)) * 25
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            onTick?(nearest(tap.location(in: self).x), 0, 0)
        }

        func setAmount(_ value: Int, animated: Bool) {
            guard value != selected else { return }
            selected = value
            guard bounds.width > 0 else { return }
            programmatic = true
            setContentOffset(offset(for: value), animated: animated)
            if !animated { programmatic = false }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { programmatic = false }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { programmatic = false }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !programmatic, isDragging || isDecelerating else { return }
            let value = nearest(bounds.midX)
            guard selected != value else { return }
            selected = value
            onTick?(value,panGestureRecognizer.velocity(in:self).x,panGestureRecognizer.translation(in:self).x)
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
            target.pointee = offset(for: nearest(target.pointee.x + bounds.width / 2))
        }
    }
}
