import Foundation

/// Complete nutrition breakdown for a logged meal.
/// Calculated nutrition values are estimates.
nonisolated struct NutritionAnalysis: Codable, Hashable, Sendable {
    var calories: Double
    var proteinGrams: Double
    var carbsGrams: Double
    var fatGrams: Double
    var sugarGrams: Double
    var fiberGrams: Double

    /// Major micronutrients and other notable values (name → amount description).
    var majorNutrients: [NutrientItem]

    /// Short personalized suggestion derived from Health profile + this meal.
    var suggestion: String?

    /// Detected food labels / dish name from Vision + Foundation Models.
    var foodDescription: String
    var hasUserEdits: Bool = false

    static let empty = NutritionAnalysis(
        calories: 0,
        proteinGrams: 0,
        carbsGrams: 0,
        fatGrams: 0,
        sugarGrams: 0,
        fiberGrams: 0,
        majorNutrients: [],
        suggestion: nil,
        foodDescription: ""
    )
}

nonisolated struct NutrientItem: Codable, Hashable, Identifiable, Sendable {
    var id: String { name }
    var name: String
    var amount: String
    var unit: String
}
