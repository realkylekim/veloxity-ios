import Foundation
import SwiftData
import UserNotifications

/// Local meal reminders at the breakfast, lunch, and dinner clocks.
/// Each request is one future fire date, so a meal already logged today is skipped.
@MainActor enum MealReminderScheduler {
    nonisolated private static let identifiers = [
        "veloxity.health.meal.breakfast",
        "veloxity.health.meal.lunch",
        "veloxity.health.meal.dinner",
    ]

    static func requestAuthorizationIfNeeded() async {
        guard let context = OxygenModels.container?.mainContext else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else {
            await reschedule(logged: OxygenPublisher.loggedTypes(context: context))
            return
        }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await reschedule(logged: OxygenPublisher.loggedTypes(context: context))
    }

    static func reschedule(logged: Set<MealType>, now: Date = .now) async {
        let center = UNUserNotificationCenter.current()
        guard !Task.isCancelled else { return }
        let settings = await center.notificationSettings()
        guard !Task.isCancelled else { return }
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral else { return }

        await clearPendingRequests()
        guard !Task.isCancelled, OxygenStore.mealRemindersEnabled else { return }
        let calendar = Calendar.current
        let diet = DietLibrary.shared
        let water = diet.water(on: now, calendar: calendar)
        let (doubled, overflowed) = water.multipliedReportingOverflow(by: 2)
        let underHalf = !overflowed && doubled < diet.waterGoalMilliliters
        var planned: [(id: String, date: Date, title: String)] = []
        for window in MealWindow.all {
            guard let date = nextFire(window, logged: logged, now: now, calendar: calendar) else { continue }
            planned.append((id: "veloxity.health.meal.\(window.type.rawValue)", date: date, title: window.title))
        }
        let soonest = planned.min { $0.date < $1.date }?.id
        for item in planned {
            guard !Task.isCancelled else { return }
            let content = UNMutableNotificationContent()
            content.title = item.title
            if item.id == soonest, underHalf {
                content.body = "Time for \(item.title.lowercased()). Water is under half of today's goal."
            } else {
                content.body = "Time for \(item.title.lowercased())."
            }
            content.sound = .default
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let request = UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    // Removal performs synchronous XPC on some simulator runtimes. Keep it off the UI actor.
    @concurrent private static func clearPendingRequests() async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private static func nextFire(
        _ window: MealWindow,
        logged: Set<MealType>,
        now: Date,
        calendar: Calendar
    ) -> Date? {
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = window.hour
        parts.minute = window.minute
        guard var date = calendar.date(from: parts) else { return nil }
        if date <= now || logged.contains(window.type) {
            date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        }
        return date
    }
}
