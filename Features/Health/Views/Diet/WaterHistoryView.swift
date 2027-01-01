import SwiftUI

/// History uses the current goal because pours store an amount and timestamp.
struct WaterRecord {
    let totals: [Date: Int]
    let goal: Int
    let calendar: Calendar
    let today: Date
    let best: Int
    let streak: Int
    var totalDays: Int { totals.count }

    init(sips: [WaterSip], goal: Int, calendar: Calendar = .current, now: Date = .now) {
        self.calendar = calendar
        self.goal = max(1, goal)
        today = calendar.startOfDay(for: now)
        var grouped = [Date: Int]()
        for sip in sips {
            let day = calendar.startOfDay(for: sip.timestamp)
            grouped[day] = OxygenStore.saturatingAdd(grouped[day] ?? 0, sip.milliliters)
        }
        totals = grouped
        var longest = 0, run = 0
        var previous: Date?
        for day in grouped.keys.sorted() where day <= today && (grouped[day] ?? 0) >= self.goal {
            let consecutive = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day
            run = consecutive ? run + 1 : 1
            longest = max(longest, run)
            previous = day
        }
        best = longest
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        streak = previous != nil && (previous == today || previous == yesterday) ? run : 0
    }

    func completed(in days: Int) -> Int {
        (0..<days).reduce(0) { count, offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return count }
            return count + ((totals[day] ?? 0) >= goal ? 1 : 0)
        }
    }
}

struct WaterHistoryView: View {
    var record: WaterRecord
    @State private var selected = Calendar.current.startOfDay(for: .now)
    @State private var showsProgress = false
    @Namespace private var transition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var calendar: Calendar { record.calendar }
    private var month: Date { calendar.dateInterval(of: .month, for: selected)?.start ?? selected }
    private var days: [Date] {
        (calendar.range(of: .day, in: .month, for: month) ?? 1..<2)
            .compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: month) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button { TouchFeedback.shared.play(.expand); showsProgress = true } label: {
                HStack(spacing: 10) {
                    Label("Progress", icon: "chart.bar.fill")
                        .font(.face(.title3, design: .rounded, weight: .bold))
                    Spacer()
                    Text("\(record.completed(in: 7)) of 7 days")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Image(icon: "chevron.forward").font(.face(.caption,.semibold)).foregroundStyle(.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(OxygenPressStyle())
            .matchedTransitionSource(id: "waterProgress", in: transition)
            HStack {
                metric("Streak", record.streak, "days")
                metric("Best streak", record.best, "days")
                metric("Logged", record.totalDays, "days")
            }
            VStack(spacing: 7) {
                HStack {
                    Text(month.formatted(.dateTime.month(.wide).year())).font(.face(.title3, design: .rounded, weight: .bold))
                    Spacer()
                    monthButton(-1)
                    monthButton(1).disabled(calendar.isDate(selected, equalTo: record.today, toGranularity: .month))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                    ForEach(0..<7) { index in
                        Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
                    ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 2) }
                    ForEach(days, id: \.self) { day in dateButton(day) }
                }
                HStack {
                    Text(calendar.isDateInToday(selected) ? "Today" : selected.formatted(.dateTime.month(.abbreviated).day()))
                    Spacer()
                    Text("\((record.totals[selected] ?? 0).formatted()) ml")
                        .monospacedDigit().contentTransition(.numericText())
                }.font(.face(.subheadline,.semibold)).padding(.top, 8)
            }

        }
        .sheet(isPresented: $showsProgress) {
            WaterProgressView(record: record)
                .navigationTransition(.zoom(sourceID: "waterProgress", in: transition))
                .oxygenFloatingSheet(detents: [.medium, .large])
        }
    }

    private func metric(_ title: String, _ value: Int, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text("\(value.formatted()) \(value == 1 ? "day" : unit)").font(.headline).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private func monthButton(_ delta: Int) -> some View {
        Button {
            if let date = calendar.date(byAdding: .month, value: delta, to: month) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                    TouchFeedback.shared.play(.detent)
                    selected = calendar.isDate(date, equalTo: record.today, toGranularity: .month) ? record.today : date
                }
            }
        } label: {
            Image(icon: delta < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "Previous month" : "Next month")
    }

    private func dateButton(_ day: Date) -> some View {
        let ml = record.totals[day] ?? 0
        let fraction = min(Double(ml) / Double(record.goal), 1)
        return Button {
            guard selected != day else { return }
            TouchFeedback.shared.play(.detent)
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { selected = day }
        } label: {
            ZStack {
                Circle().fill(fraction >= 1 ? TideInk.blue : TideInk.blue.opacity(0.055))
                Circle().trim(from: 0, to: fraction).stroke(TideInk.blue, lineWidth: 2)
                    .rotationEffect(.degrees(-90))
                Text(Calendar.current.component(.day, from: day), format: .number).font(.face(.caption,.semibold))
                    .foregroundStyle(fraction >= 1 ? OxygenColor.canvas : OxygenColor.fieldInk)
                if selected == day { Circle().strokeBorder(OxygenColor.fieldInk, lineWidth: 2).padding(-4) }
            }.frame(width: 32, height: 32)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(day > record.today)
        .opacity(day > record.today ? 0.38 : 1)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityValue("\(ml) milliliters")
        .accessibilityAddTraits(day == selected ? .isSelected : [])
    }
}

private struct WaterProgressView: View {
    var record: WaterRecord
    @State private var period = 7
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let count = record.completed(in: period)
        let ratio = Double(count) / Double(period)
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Text("Progress").font(.face(.title2,.semibold))
                    Spacer()
                    Button("Close", icon: "xmark") { dismiss() }.labelStyle(.iconOnly).frame(width: 44, height: 44).oxygenGlassButton(shape: .circle)
                }
                Picker("Period", selection: $period) {
                    Text("7 days").tag(7)
                    Text("28 days").tag(28)
                }.pickerStyle(.segmented)
                ZStack {
                    OxygenDial(progress: revealed ? ratio : 0, tint: TideInk.blue)
                    Text((revealed ? ratio : 0).formatted(.percent.precision(.fractionLength(0))))
                        .font(.face(.largeTitle, design: .rounded, weight: .bold))
                        .monospacedDigit().contentTransition(.numericText())
                }.frame(height: 158)
                Text("\(count) of \(period) days at goal").font(.headline).foregroundStyle(TideInk.blue)
                Text("Based on your current goal of \(record.goal.formatted()) ml.").font(.footnote).foregroundStyle(.secondary)
            }.padding(22)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.52), value: period)
        .onAppear { withAnimation(reduceMotion ? nil : .smooth(duration: 0.62)) { revealed = true } }
        .foregroundStyle(OxygenColor.fieldInk)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}
