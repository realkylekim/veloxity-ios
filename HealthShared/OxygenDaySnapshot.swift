import Foundation

/// Today's nutrition numbers for the widget, Live Activity, and watch.
/// Allergies and clinical records stay out of this payload.
nonisolated struct OxygenDaySnapshot: Codable, Equatable, Hashable, Sendable {
    var day: String
    var calories: Int
    var protein: Int
    var calorieGoal: Int
    var waterMilliliters: Int
    var waterGoalMilliliters: Int
    var mealsLogged: Int
    var nextMealTitle: String
    var nextMealClock: String
    var nextMealLogged: Bool
    var updatedAt: Date

    var caloriesLeft: Int {
        Swift.max(0, calorieGoal - calories)
    }

    static var empty: OxygenDaySnapshot {
        OxygenDaySnapshot(
            day: OxygenDay.identifier(),
            calories: 0,
            protein: 0,
            calorieGoal: 0,
            waterMilliliters: 0,
            waterGoalMilliliters: 2500,
            mealsLogged: 0,
            nextMealTitle: "Breakfast",
            nextMealClock: "7:30 AM",
            nextMealLogged: false,
            updatedAt: .now
        )
    }

    static let placeholder = OxygenDaySnapshot(
        day: OxygenDay.identifier(),
        calories: 640,
        protein: 32,
        calorieGoal: 2000,
        waterMilliliters: 750,
        waterGoalMilliliters: 2500,
        mealsLogged: 1,
        nextMealTitle: "Lunch",
        nextMealClock: "12:15 PM",
        nextMealLogged: false,
        updatedAt: .now
    )
}

nonisolated enum OxygenDay {
    static func identifier(for date: Date = .now, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func end(of date: Date = .now, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? date
    }
}

/// One logged pour. The app group store and the in-app water log share this shape.
nonisolated struct WaterSip: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var milliliters: Int
    var timestamp: Date
}

nonisolated enum WatchCommand {
    static let logWater = "log-water"
    static let refresh = "refresh-health"
    static let sip = "sip"
    static let action = "action"
    static let snapshot = "snapshot"
    static let defaultMilliliters = 250
}
