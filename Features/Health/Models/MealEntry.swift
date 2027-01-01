import Foundation
import SwiftData

/// Persisted food log entry with photo and full nutrition analysis.
@Model
final class MealEntry {
    var id: UUID
    var timestamp: Date
    var mealTypeRaw: String
    var photoData: Data?
    var foodDescription: String
    var calories: Double
    var proteinGrams: Double
    var carbsGrams: Double
    var fatGrams: Double
    var sugarGrams: Double
    var fiberGrams: Double
    /// JSON-encoded `[NutrientItem]`.
    var majorNutrientsJSON: Data?
    var suggestion: String?
    var isManualEntry: Bool
    var hasUserEdits: Bool = false

    init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        mealType: MealType = .auto(for: .now),
        photoData: Data? = nil,
        analysis: NutritionAnalysis = .empty,
        isManualEntry: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.mealTypeRaw = mealType.rawValue
        self.photoData = photoData
        self.foodDescription = analysis.foodDescription
        self.calories = analysis.calories
        self.proteinGrams = analysis.proteinGrams
        self.carbsGrams = analysis.carbsGrams
        self.fatGrams = analysis.fatGrams
        self.sugarGrams = analysis.sugarGrams
        self.fiberGrams = analysis.fiberGrams
        self.majorNutrientsJSON = try? JSONEncoder().encode(analysis.majorNutrients)
        self.suggestion = analysis.suggestion
        self.isManualEntry = isManualEntry
        self.hasUserEdits = analysis.hasUserEdits
    }

    var mealType: MealType {
        get { MealType(rawValue: mealTypeRaw) ?? .snack }
        set { mealTypeRaw = newValue.rawValue }
    }

    var majorNutrients: [NutrientItem] {
        get {
            guard let data = majorNutrientsJSON else { return [] }
            return (try? JSONDecoder().decode([NutrientItem].self, from: data)) ?? []
        }
        set {
            majorNutrientsJSON = try? JSONEncoder().encode(newValue)
        }
    }

    var analysis: NutritionAnalysis {
        NutritionAnalysis(
            calories: calories,
            proteinGrams: proteinGrams,
            carbsGrams: carbsGrams,
            fatGrams: fatGrams,
            sugarGrams: sugarGrams,
            fiberGrams: fiberGrams,
            majorNutrients: majorNutrients,
            suggestion: suggestion,
            foodDescription: foodDescription,
            hasUserEdits: hasUserEdits
        )
    }

    func apply(analysis: NutritionAnalysis) {
        hasUserEdits = analysis.hasUserEdits
        foodDescription = analysis.foodDescription
        calories = analysis.calories
        proteinGrams = analysis.proteinGrams
        carbsGrams = analysis.carbsGrams
        fatGrams = analysis.fatGrams
        sugarGrams = analysis.sugarGrams
        fiberGrams = analysis.fiberGrams
        majorNutrients = analysis.majorNutrients
        suggestion = analysis.suggestion
    }
}
