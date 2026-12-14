import Foundation

/// App Group container shared by the iOS app and the widget. The watch uses WatchConnectivity instead.
nonisolated enum OxygenStore {
    static let suiteName = "group.si.veloxity.chat.health"
    static let displayNameKey = "oxygen.displayName"
    static let waterGoalKey = "oxygen.waterGoalMl"
    static let sipsKey = "oxygen.waterSips"
    static let memberSinceKey = "oxygen.memberSince"
    static let remindersKey = "oxygen.mealReminders"
    static let snapshotKey = "oxygen.daySnapshot"
    static let migrationKey = "oxygen.didMigrateToAppGroup"
    static let darwinName = "si.veloxity.chat.health.store"

    /// Largest single pour accepted from the app, widget, Siri, or watch.
    /// The Water tab buttons are 150, 250, 350, and 500 ml, all inside this bound.
    static let maximumSipMilliliters = 10_000

    static let legacyKeys = [displayNameKey, waterGoalKey, sipsKey, memberSinceKey]

    static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func migrateIfNeeded() {
        let suite = defaults
        guard suite.object(forKey: migrationKey) == nil else { return }
        let legacy = UserDefaults.standard
        for key in legacyKeys where suite.object(forKey: key) == nil {
            if let value = legacy.object(forKey: key) {
                suite.set(value, forKey: key)
            }
        }
        suite.set(true, forKey: migrationKey)
    }

    static func loadSips() -> [WaterSip] {
        migrateIfNeeded()
        guard let data = defaults.data(forKey: sipsKey),
              let decoded = try? JSONDecoder().decode([WaterSip].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveSips(_ sips: [WaterSip]) {
        migrateIfNeeded()
        if let data = try? JSONEncoder().encode(sips) {
            defaults.set(data, forKey: sipsKey)
        }
    }

    static func waterGoal() -> Int {
        migrateIfNeeded()
        let stored = defaults.integer(forKey: waterGoalKey)
        return stored > 0 ? stored : 2500
    }

    static func waterMilliliters(on day: Date = .now, calendar: Calendar = .current) -> Int {
        loadSips().reduce(0) { partial, sip in
            calendar.isDate(sip.timestamp, inSameDayAs: day) ? saturatingAdd(partial, sip.milliliters) : partial
        }
    }

    @discardableResult
    static func addWater(milliliters: Int, at date: Date = .now, id: UUID = UUID()) -> [WaterSip] {
        guard (1...maximumSipMilliliters).contains(milliliters) else { return loadSips() }
        var sips = loadSips()
        guard !sips.contains(where: { $0.id == id }) else { return sips }
        sips.append(WaterSip(id: id, milliliters: milliliters, timestamp: date))
        saveSips(sips)
        return sips
    }

    static func loadSnapshot() -> OxygenDaySnapshot? {
        migrateIfNeeded()
        guard let data = defaults.data(forKey: snapshotKey) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(OxygenDaySnapshot.self, from: data) else { return nil }
        guard snapshot.day != OxygenDay.identifier() else { return snapshot }
        // A widget can wake after midnight before the app has published again.
        var fresh = OxygenDaySnapshot.empty
        fresh.calorieGoal = snapshot.calorieGoal
        return patchWater(on: fresh)
    }

    static func saveSnapshot(_ snapshot: OxygenDaySnapshot) {
        migrateIfNeeded()
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: snapshotKey)
        }
    }

    static func patchWater(on snapshot: OxygenDaySnapshot) -> OxygenDaySnapshot {
        var copy = snapshot
        copy.day = OxygenDay.identifier()
        copy.waterMilliliters = waterMilliliters()
        copy.waterGoalMilliliters = waterGoal()
        copy.updatedAt = .now
        return copy
    }

    /// Missing key means reminders stay on.
    static var mealRemindersEnabled: Bool {
        let suite = defaults
        guard suite.object(forKey: remindersKey) != nil else { return false }
        return suite.bool(forKey: remindersKey)
    }

    static func saturatingAdd(_ total: Int, _ milliliters: Int) -> Int {
        let (sum, overflow) = total.addingReportingOverflow(milliliters)
        return overflow ? Int.max : sum
    }

    static func postChange() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinName as CFString),
            nil,
            nil,
            true
        )
    }
}
