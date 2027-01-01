import Foundation

/// Day, week, and month calorie buckets for the Today chart.
struct NutritionSeries {
    struct Bucket: Identifiable {
        var id: String
        var label: String
        var accessibilityLabel: String
        var value: Double
        var isCurrent: Bool
    }

    enum Span: String, CaseIterable, Identifiable {
        case day
        case week
        case month

        var id: String { rawValue }

        var shortTitle: String {
            switch self {
            case .day: "D"
            case .week: "W"
            case .month: "M"
            }
        }

        var accessibilityName: String {
            switch self {
            case .day: "Day"
            case .week: "Week"
            case .month: "Month"
            }
        }
    }

    static func buckets(
        entries: [MealEntry],
        span: Span,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> [Bucket] {
        switch span {
        case .day:
            return (0..<7).reversed().map { offset in
                let day = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now)) ?? now
                let value = calories(in: entries, matching: { calendar.isDate($0.timestamp, inSameDayAs: day) })
                let current = calendar.isDateInToday(day)
                let weekday = day.formatted(.dateTime.weekday(.abbreviated))
                return Bucket(
                    id: isoDay(day, calendar: calendar),
                    label: weekday,
                    accessibilityLabel: current ? "\(weekday), today" : weekday,
                    value: value,
                    isCurrent: current
                )
            }
        case .week:
            let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
            return (0..<4).reversed().map { offset in
                let weekStart = calendar.date(byAdding: .weekOfYear, value: -offset, to: start) ?? now
                let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart
                let value = calories(in: entries) { $0.timestamp >= weekStart && $0.timestamp < weekEnd }
                let current = offset == 0
                let label = weekStart.formatted(.dateTime.month(.abbreviated).day())
                return Bucket(
                    id: isoDay(weekStart, calendar: calendar),
                    label: label,
                    accessibilityLabel: current ? "This week, \(label)" : "Week of \(label)",
                    value: value,
                    isCurrent: current
                )
            }
        case .month:
            let start = calendar.dateInterval(of: .month, for: now)?.start ?? now
            return (0..<6).reversed().map { offset in
                let monthStart = calendar.date(byAdding: .month, value: -offset, to: start) ?? now
                let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
                let value = calories(in: entries) { $0.timestamp >= monthStart && $0.timestamp < monthEnd }
                let current = offset == 0
                let name = monthStart.formatted(.dateTime.month(.abbreviated))
                return Bucket(
                    id: isoDay(monthStart, calendar: calendar),
                    label: name,
                    accessibilityLabel: current ? "\(name), this month" : name,
                    value: value,
                    isCurrent: current
                )
            }
        }
    }

    static func axisMax(for values: [Double], minimum: Double = 100) -> Double {
        let peak = max(values.max() ?? 0, minimum)
        let exponent = Foundation.floor(log10(peak))
        let magnitude = pow(10, exponent)
        let residual = peak / magnitude
        let nice: Double = if residual <= 1 { 1 } else if residual <= 2 { 2 } else if residual <= 5 { 5 } else { 10 }
        return nice * magnitude
    }

    static func axisLabel(_ value: Double) -> String {
        if value >= 1000 {
            let thousands = value / 1000
            if abs(thousands.rounded() - thousands) < 0.05 {
                return "\(Int(thousands.rounded()))K"
            }
            return String(format: "%.1fK", thousands)
        }
        return "\(Int(value.rounded()))"
    }

    static func summary(for buckets: [Bucket]) -> String {
        guard let current = buckets.first(where: \.isCurrent) else {
            return "No days in this range."
        }
        let peak = buckets.max { $0.value < $1.value }
        let currentText = "\(current.accessibilityLabel), \(kcal(current.value))"
        guard let peak, peak.value > 0, peak.id != current.id else {
            return currentText
        }
        return "\(currentText). Peak \(peak.accessibilityLabel), \(kcal(peak.value))"
    }

    static func kcal(_ value: Double) -> String {
        "\(Int(value.rounded())) kilocalories"
    }

    private static func calories(in entries: [MealEntry], matching: (MealEntry) -> Bool) -> Double {
        entries.reduce(0) { partial, entry in
            matching(entry) ? partial + entry.calories : partial
        }
    }

    private static func isoDay(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}

/// A gap in the journal is not a measurement of zero intake.
nonisolated struct JournalDay: Identifiable, Equatable, Sendable {
    let id: Date
    var meals = 0
    var energy = 0.0
    var protein = 0.0
    var carbs = 0.0
    var fat = 0.0
    var water = 0

    var observation: String {
        let food = meals == 0 ? "no food records" :
            "\(meals) logs, kcal \(energy.rounded()), grams protein \(protein.rounded()), carbs \(carbs.rounded()), fat \(fat.rounded())"
        return food + (water > 0 ? ", water \(water) ml" : ", no water records")
    }

    @MainActor static func week(entries: [MealEntry], sips: [WaterSip], now: Date, calendar: Calendar = .current) -> [Self] {
        let today = calendar.startOfDay(for: now)
        let days = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        return totals(entries: entries, sips: sips, days: days, through: now, calendar: calendar)
    }

    /// Each calendar date has its own local midnight, including DST changes.
    /// The calendar can show future entries, the review only shows elapsed time.
    @MainActor static func totals(entries: [MealEntry], sips: [WaterSip], days dates: [Date],
                                  through cutoff: Date = .distantFuture, calendar: Calendar = .current) -> [Self] {
        var days = dates.map { JournalDay(id: calendar.startOfDay(for: $0)) }
        let index = Dictionary(uniqueKeysWithValues: days.indices.map { (days[$0].id, $0) })
        guard let start = days.first?.id else { return [] }
        for item in entries where item.timestamp >= start && item.timestamp <= cutoff {
            guard let i = index[calendar.startOfDay(for: item.timestamp)] else { continue }
            days[i].meals += 1
            days[i].energy += item.calories
            days[i].protein += item.proteinGrams
            days[i].carbs += item.carbsGrams
            days[i].fat += item.fatGrams
        }
        for sip in sips where sip.timestamp >= start && sip.timestamp <= cutoff {
            guard let i = index[calendar.startOfDay(for: sip.timestamp)] else { continue }
            days[i].water = OxygenStore.saturatingAdd(days[i].water, sip.milliliters)
        }
        return days
    }
}
