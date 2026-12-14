import Foundation

#if os(iOS)
import AppIntents
import WidgetKit

struct LogWaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Water"
    static let description = IntentDescription("Adds a drink to today's water log.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "Milliliters", default: 250)
    var milliliters: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let amount = milliliters
        guard amount > 0 else { return .result(dialog: "Enter a positive amount of water.") }
        guard amount <= OxygenStore.maximumSipMilliliters else {
            return .result(dialog: "A single pour can be at most \(OxygenStore.maximumSipMilliliters) milliliters.")
        }
        OxygenStore.addWater(milliliters: amount)
        let snapshot = OxygenStore.patchWater(on: OxygenStore.loadSnapshot() ?? .empty)
        OxygenStore.saveSnapshot(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
        await OxygenLiveActivitySync.apply(snapshot)
        OxygenStore.postChange()
        return .result(dialog: "Logged \(amount) milliliters of water.")
    }
}

struct CaloriesTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Calories Today"
    static let description = IntentDescription("Reads calories logged today.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = OxygenStore.loadSnapshot() ?? .empty
        let dialog: String
        if snapshot.calorieGoal > 0 {
            dialog = "\(snapshot.calories) of \(snapshot.calorieGoal) kilocalories today. \(snapshot.caloriesLeft) left."
        } else {
            dialog = "\(snapshot.calories) kilocalories logged today. No calorie goal is set."
        }
        return .result(dialog: "\(dialog)")
    }
}

struct NextMealIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Meal"
    static let description = IntentDescription("Reads the next meal window.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = OxygenStore.loadSnapshot() ?? .empty
        let dialog: String
        if snapshot.nextMealLogged {
            dialog = "\(snapshot.nextMealTitle) at \(snapshot.nextMealClock) is already logged."
        } else {
            dialog = "Next is \(snapshot.nextMealTitle) at \(snapshot.nextMealClock)."
        }
        return .result(dialog: "\(dialog)")
    }
}
#endif
