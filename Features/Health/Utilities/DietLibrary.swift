import Foundation
import SwiftUI

/// Meal clocks shared by the home timeline and the eating plan.
struct MealWindow: Identifiable, Equatable {
    var type: MealType
    var clock: String
    var hour: Int
    var minute: Int

    var id: String { type.rawValue }
    var title: String { type.displayName }

    var localTime: String {
        guard let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) else { return clock }
        return date.formatted(date: .omitted, time: .shortened)
    }

    static let all: [MealWindow] = [
        MealWindow(type: .breakfast, clock: "7:30 AM", hour: 7, minute: 30),
        MealWindow(type: .lunch, clock: "12:15 PM", hour: 12, minute: 15),
        MealWindow(type: .dinner, clock: "6:30 PM", hour: 18, minute: 30)
    ]
}

/// Name, water log, and member-since. UserDefaults, not SwiftData.
@MainActor @Observable
final class DietLibrary {
    static let shared = DietLibrary()

    /// An Olympic pool holds 2,500,000 liters. Comparisons use logged milliliters only.
    static let olympicPoolLiters = 2_500_000.0

    private var defaults: UserDefaults { OxygenStore.defaults }
    private var isReloading = false

    var displayName: String {
        didSet { guard !isReloading else { return }; defaults.set(displayName, forKey: OxygenStore.displayNameKey); noteChange() }
    }

    var waterGoalMilliliters: Int {
        didSet { guard !isReloading else { return }; defaults.set(waterGoalMilliliters, forKey: OxygenStore.waterGoalKey); noteChange() }
    }

    private(set) var sips: [WaterSip] {
        didSet { guard !isReloading else { return }; persistSips(); noteChange() }
    }


    var mealReminders: Bool {
        didSet { guard !isReloading else { return }; defaults.set(mealReminders, forKey: OxygenStore.remindersKey); noteChange() }
    }

    let memberSince: Date

    private init() {
        OxygenStore.migrateIfNeeded()
        let defaults = OxygenStore.defaults
        displayName = defaults.string(forKey: OxygenStore.displayNameKey) ?? ""
        let storedGoal = defaults.integer(forKey: OxygenStore.waterGoalKey)
        waterGoalMilliliters = storedGoal > 0 ? storedGoal : 2500
        sips = OxygenStore.loadSips()
        if defaults.object(forKey: OxygenStore.remindersKey) == nil {
            mealReminders = false
        } else {
            mealReminders = defaults.bool(forKey: OxygenStore.remindersKey)
        }
        if let stored = defaults.object(forKey: OxygenStore.memberSinceKey) as? Date {
            memberSince = stored
        } else {
            let now = Date()
            memberSince = now
            defaults.set(now, forKey: OxygenStore.memberSinceKey)
        }
    }

    /// Widget and Siri write the shared store. Pull that copy back in without posting another Darwin notice.
    func reloadFromStoreAndPublish() {
        isReloading = true
        let defaults = OxygenStore.defaults
        displayName = defaults.string(forKey: OxygenStore.displayNameKey) ?? ""
        let storedGoal = defaults.integer(forKey: OxygenStore.waterGoalKey)
        waterGoalMilliliters = storedGoal > 0 ? storedGoal : 2500
        sips = OxygenStore.loadSips()
        if defaults.object(forKey: OxygenStore.remindersKey) != nil {
            mealReminders = defaults.bool(forKey: OxygenStore.remindersKey)
        }
        isReloading = false
        OxygenHooks.republish?()
    }

    func addWater(milliliters: Int, at date: Date = .now) {
        guard (1...OxygenStore.maximumSipMilliliters).contains(milliliters) else { return }
        sips.append(WaterSip(id: UUID(), milliliters: milliliters, timestamp: date))
    }

    func undoLastSip(on day: Date = .now, calendar: Calendar = .current) {
        guard let index = sips.lastIndex(where: { calendar.isDate($0.timestamp, inSameDayAs: day) }) else { return }
        sips.remove(at: index)
    }

    func water(on day: Date, calendar: Calendar = .current) -> Int {
        sips.reduce(0) { partial, sip in
            calendar.isDate(sip.timestamp, inSameDayAs: day)
                ? OxygenStore.saturatingAdd(partial, sip.milliliters)
                : partial
        }
    }

    var lifetimeMilliliters: Int {
        sips.reduce(0) { OxygenStore.saturatingAdd($0, $1.milliliters) }
    }

    /// Share of one Olympic pool, from logged milliliters. Zero when nothing is logged.
    var olympicPoolPercent: Double {
        let liters = Double(lifetimeMilliliters) / 1000
        return liters / Self.olympicPoolLiters * 100
    }

    var poolComparison: String {
        let ml = lifetimeMilliliters
        guard ml > 0 else {
            return "Nothing logged yet. An Olympic pool holds 2,500,000 liters."
        }
        let liters = (Double(ml) / 1000).formatted(.number.precision(.fractionLength(1)))
        let percent = olympicPoolPercent.formatted(.number.precision(.fractionLength(6)))
        return "\(liters) liters logged. That is \(percent)% of an Olympic pool (2,500,000 liters)."
    }

    struct DayPour: Identifiable {
        var id: Date
        var label: String
        var milliliters: Int
        var isToday: Bool
    }

    func recentDays(count: Int = 7, calendar: Calendar = .current) -> [DayPour] {
        let start = calendar.startOfDay(for: .now)
        return (0..<count).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            return DayPour(
                id: day,
                label: day.formatted(.dateTime.weekday(.narrow)),
                milliliters: water(on: day, calendar: calendar),
                isToday: offset == 0
            )
        }
    }

    private func persistSips() {
        OxygenStore.saveSips(sips)
    }

    private func noteChange() {
        guard !isReloading else { return }
        OxygenHooks.republish?()
    }
}
