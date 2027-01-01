import Foundation
import SwiftData
import WidgetKit

/// Writes today's snapshot, then refreshes the widget, watch, Live Activity, and meal reminders.
@MainActor enum OxygenPublisher {
    private static var followUp: Task<Void, Never>?

    @MainActor
    static func publish() {
        guard let context = OxygenModels.container?.mainContext else { return }
        let snapshot = makeSnapshot(context: context)
        let logged = loggedTypes(context: context)
        OxygenStore.saveSnapshot(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
        WatchRelay.shared.push(snapshot)
        followUp?.cancel()
        followUp = Task {
            await OxygenLiveActivitySync.apply(snapshot)
            await MealReminderScheduler.reschedule(logged: logged)
        }
    }

    @MainActor
    static func makeSnapshot(context: ModelContext) -> OxygenDaySnapshot {
        let calendar = Calendar.current
        let meals = mealsToday(context: context, calendar: calendar)
        let calories = Int(meals.reduce(0) { $0 + $1.calories }.rounded())
        let protein = Int(meals.reduce(0) { $0 + $1.proteinGrams }.rounded())
        let profiles = (try? context.fetch(FetchDescriptor<HealthProfile>())) ?? []
        let goal = Int((profiles.first?.dailyCalorieGoal ?? 0).rounded())
        let logged = Set(meals.map(\.mealType))
        let next = nextMeal(logged: logged)
        let diet = DietLibrary.shared
        return OxygenDaySnapshot(
            day: OxygenDay.identifier(calendar: calendar),
            calories: calories,
            protein: protein,
            calorieGoal: Swift.max(0, goal),
            waterMilliliters: diet.water(on: .now, calendar: calendar),
            waterGoalMilliliters: diet.waterGoalMilliliters,
            mealsLogged: meals.count,
            nextMealTitle: next.title,
            nextMealClock: next.clock,
            nextMealLogged: logged.contains(next.type),
            updatedAt: .now
        )
    }

    @MainActor
    static func loggedTypes(context: ModelContext) -> Set<MealType> {
        Set(mealsToday(context: context).map(\.mealType))
    }

    @MainActor
    private static func mealsToday(context: ModelContext, calendar: Calendar = .current) -> [MealEntry] {
        let start = calendar.startOfDay(for: .now)
        let end = OxygenDay.end(of: .now, calendar: calendar)
        let descriptor = FetchDescriptor<MealEntry>(
            predicate: #Predicate { $0.timestamp >= start && $0.timestamp < end }
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Same rule as the Meals timeline: first unlogged window from now, otherwise the last window.
    private static func nextMeal(logged: Set<MealType>) -> MealWindow {
        let start = MealType.auto(for: .now)
        let startIndex = MealWindow.all.firstIndex { $0.type == start } ?? 0
        let upcoming = MealWindow.all[startIndex...]
        if let open = upcoming.first(where: { !logged.contains($0.type) }) {
            return open
        }
        return MealWindow.all[MealWindow.all.count - 1]
    }
}
