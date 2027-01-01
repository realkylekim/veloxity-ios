import Foundation
import SwiftData

/// On-device health profile used for BMI, calorie targets, and personalization.
@Model
final class HealthProfile {
    var id: UUID
    /// Height in centimeters.
    var heightCm: Double?
    /// Body mass in kilograms.
    var weightKg: Double?
    /// Biological sex for Mifflin–St Jeor (`male`, `female`, or `unspecified`).
    var biologicalSexRaw: String
    var birthYear: Int?
    var bloodTypeRaw: String?
    /// Comma-separated allergy names (HealthKit clinical + manual).
    var allergiesText: String
    /// Comma-separated condition names.
    var conditionsText: String
    /// Activity multiplier default (1.2 sedentary … 1.9 very active).
    var activityMultiplier: Double
    var dailyCalorieGoal: Double?
    var proteinGoalGrams: Double?
    var hasCompletedOnboarding: Bool
    var lastHealthKitSync: Date?

    init(
        id: UUID = UUID(),
        heightCm: Double? = nil,
        weightKg: Double? = nil,
        biologicalSex: BiologicalSex = .unspecified,
        birthYear: Int? = nil,
        bloodType: String? = nil,
        allergiesText: String = "",
        conditionsText: String = "",
        activityMultiplier: Double = 1.375,
        dailyCalorieGoal: Double? = nil,
        proteinGoalGrams: Double? = nil,
        hasCompletedOnboarding: Bool = false
    ) {
        self.id = id
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.biologicalSexRaw = biologicalSex.rawValue
        self.birthYear = birthYear
        self.bloodTypeRaw = bloodType
        self.allergiesText = allergiesText
        self.conditionsText = conditionsText
        self.activityMultiplier = activityMultiplier
        self.dailyCalorieGoal = dailyCalorieGoal
        self.proteinGoalGrams = proteinGoalGrams
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.lastHealthKitSync = nil
    }

    var biologicalSex: BiologicalSex {
        get { BiologicalSex(rawValue: biologicalSexRaw) ?? .unspecified }
        set { biologicalSexRaw = newValue.rawValue }
    }

    var allergies: [String] {
        allergiesText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var conditions: [String] {
        conditionsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Body mass index when height and weight are present.
    var bmi: Double? {
        guard let heightCm, let weightKg, heightCm > 0, weightKg > 0 else { return nil }
        let meters = heightCm / 100.0
        return weightKg / (meters * meters)
    }

    var bmiCategory: String? {
        guard let bmi else { return nil }
        switch bmi {
        case ..<18.5: return "Underweight"
        case 18.5..<25: return "Healthy"
        case 25..<30: return "Overweight"
        default: return "Obese"
        }
    }

    var age: Int? {
        guard let birthYear else { return nil }
        let year = Calendar.current.component(.year, from: .now)
        return max(0, year - birthYear)
    }
}

nonisolated enum BiologicalSex: String, Codable, CaseIterable, Identifiable, Sendable {
    case male
    case female
    case unspecified

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .male: "Male"
        case .female: "Female"
        case .unspecified: "Unspecified"
        }
    }
}
