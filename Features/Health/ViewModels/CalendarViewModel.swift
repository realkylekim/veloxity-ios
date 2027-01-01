import Foundation
import SwiftUI
import SwiftData
import PhotosUI

@Observable
@MainActor
final class CalendarViewModel {
    var selectedDate: Date = .now
    var isLogging = false
    var isAnalyzing = false
    var errorMessage: String?
    var draftPhotoData: Data?
    var draftTime: Date?
    var draftMealType: MealType = .auto(for: .now)
    var draftManualDescription: String = ""
    var draftAnalysis: NutritionAnalysis?
    var showManualFallback = false

    private var draftID = UUID()
    private let vision = VisionFoodService.shared
    private let models = FoundationModelsService.shared

    static func week(containing day: Date, calendar: Calendar = .current) -> [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: day)?.start else { return [day] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    func meals(from entries: [MealEntry], on day: Date, calendar: Calendar = .current) -> [MealEntry] {
        entries
            .filter { calendar.isDate($0.timestamp, inSameDayAs: day) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    func dayTotals(from entries: [MealEntry], on day: Date) -> (calories: Double, protein: Double, carbs: Double, fat: Double) {
        let dayMeals = meals(from: entries, on: day)
        return (
            dayMeals.reduce(0) { $0 + $1.calories },
            dayMeals.reduce(0) { $0 + $1.proteinGrams },
            dayMeals.reduce(0) { $0 + $1.carbsGrams },
            dayMeals.reduce(0) { $0 + $1.fatGrams }
        )
    }

    func beginLog(with data: Data?) {
        resetDraft()
        draftPhotoData = data
        let now = Date.now
        draftTime = logTimestamp(now: now)
        draftMealType = .auto(for: now)
        draftManualDescription = ""
        draftAnalysis = nil
        showManualFallback = data == nil
        errorMessage = nil
        isLogging = true
    }

    func analyzePhoto(profile: HealthProfile) async {
        guard let data = draftPhotoData else {
            showManualFallback = true
            return
        }
        guard isLogging, !isAnalyzing else { return }
        let id = draftID
        isAnalyzing = true
        errorMessage = nil
        defer { if draftID == id { isAnalyzing = false } }

        var labels: [String] = []
        do {
            let visionResult = try await vision.classifyFood(in: data)
            labels = visionResult.labels
        } catch {
            guard draftID == id else { return }
            showManualFallback = true
        }

        guard draftID == id, !Task.isCancelled else { return }
        let analysis = await models.analyze(
            .init(
                visionLabels: labels,
                mealType: draftMealType,
                profile: HealthProfileSnapshot(profile: profile),
                manualDescription: draftManualDescription.isEmpty ? nil : draftManualDescription,
                caloriesLoggedToday: caloriesLoggedToday()
            )
        )
        guard draftID == id, !Task.isCancelled else { return }
        draftAnalysis = analysis
        if analysis.foodDescription.isEmpty {
            showManualFallback = true
        }
    }

    func analyzeManual(profile: HealthProfile) async {
        guard isLogging, !isAnalyzing else { return }
        let id = draftID
        isAnalyzing = true
        defer { if draftID == id { isAnalyzing = false } }
        guard draftID == id, !Task.isCancelled else { return }
        let analysis = await models.analyze(
            .init(
                visionLabels: [],
                mealType: draftMealType,
                profile: HealthProfileSnapshot(profile: profile),
                manualDescription: draftManualDescription,
                caloriesLoggedToday: caloriesLoggedToday()
            )
        )
        guard draftID == id, !Task.isCancelled else { return }
        draftAnalysis = analysis
    }

    /// Backfill the selected journal day without overwriting it with today's
    /// date from the time picker. Keep an unedited local timestamp intact.
    func logTimestamp(now: Date = .now, calendar: Calendar = .current) -> Date {
        let clock = draftTime ?? now
        if calendar.isDate(selectedDate, inSameDayAs: clock) { return clock }
        let time = calendar.dateComponents([.hour, .minute, .second], from: clock)
        guard let value = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                        second: time.second ?? 0, of: selectedDate),
              calendar.isDate(value, inSameDayAs: selectedDate) else { return selectedDate }
        return value
    }

    func saveDraft(context: ModelContext) throws {
        guard let analysis = draftAnalysis else {
            throw CalendarError.missingAnalysis
        }
        let entry = MealEntry(
            timestamp: logTimestamp(),
            mealType: draftMealType,
            photoData: draftPhotoData,
            analysis: analysis,
            isManualEntry: draftPhotoData == nil || showManualFallback
        )
        try context.transaction { context.insert(entry) }
        resetDraft()
        OxygenPublisher.publish()
    }

    func delete(_ entry: MealEntry, context: ModelContext) throws {
        try context.transaction { context.delete(entry) }
        OxygenPublisher.publish()
    }

    /// Meals already saved on the selected day. The draft is not in the store yet.
    private func caloriesLoggedToday() -> Double {
        guard let context = OxygenModels.container?.mainContext else { return 0 }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: selectedDate)
        let end = OxygenDay.end(of: selectedDate, calendar: calendar)
        let descriptor = FetchDescriptor<MealEntry>(
            predicate: #Predicate { $0.timestamp >= start && $0.timestamp < end }
        )
        let meals = (try? context.fetch(descriptor)) ?? []
        return meals.reduce(0) { $0 + $1.calories }
    }

    func resetDraft() {
        draftID = UUID()
        errorMessage = nil
        isLogging = false
        draftPhotoData = nil
        draftTime = nil
        draftAnalysis = nil
        draftManualDescription = ""
        showManualFallback = false
        isAnalyzing = false
    }
}

nonisolated enum CalendarError: LocalizedError {
    case missingAnalysis

    var errorDescription: String? {
        switch self {
        case .missingAnalysis: return "Add nutrition details before saving."
        }
    }
}
