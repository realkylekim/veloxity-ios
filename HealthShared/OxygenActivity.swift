import Foundation

#if os(iOS)
import ActivityKit

nonisolated struct OxygenActivityAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var calories: Int
        var calorieGoal: Int
        var waterMilliliters: Int
        var waterGoalMilliliters: Int
        var nextMealTitle: String
        var nextMealClock: String
        var nextMealLogged: Bool

        var caloriesLeft: Int { Swift.max(0, calorieGoal - calories) }
    }

    var day: String
}

nonisolated extension OxygenDaySnapshot {
    var activityState: OxygenActivityAttributes.ContentState {
        OxygenActivityAttributes.ContentState(
            calories: calories,
            calorieGoal: calorieGoal,
            waterMilliliters: waterMilliliters,
            waterGoalMilliliters: waterGoalMilliliters,
            nextMealTitle: nextMealTitle,
            nextMealClock: nextMealClock,
            nextMealLogged: nextMealLogged
        )
    }
}

nonisolated enum OxygenLiveActivitySync {
    static func apply(_ snapshot: OxygenDaySnapshot) async {
        let end = OxygenDay.end()
        let state = snapshot.activityState
        let existing = Activity<OxygenActivityAttributes>.activities

        if snapshot.calorieGoal <= 0 {
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            return
        }

        var stale = existing.filter { $0.attributes.day != snapshot.day }
        while !stale.isEmpty {
            let activity = stale.removeFirst()
            await activity.end(nil, dismissalPolicy: .immediate)
        }

        var current = existing.filter { $0.attributes.day == snapshot.day }
        if current.isEmpty {
            let attributes = OxygenActivityAttributes(day: snapshot.day)
            let content = ActivityContent(state: state, staleDate: end)
            if let started = try? Activity.request(attributes: attributes, content: content, pushType: nil) {
                current = [started]
            }
        }

        while !current.isEmpty {
            let activity = current.removeFirst()
            await activity.update(ActivityContent(state: state, staleDate: end))
        }
    }
}
#endif
