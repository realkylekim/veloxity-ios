import Foundation

/// BMI and Mifflin–St Jeor resting / daily energy calculations.
nonisolated enum NutritionCalculator {
    /// Body mass index from metric inputs.
    static func bmi(heightCm: Double, weightKg: Double) -> Double? {
        guard heightCm > 0, weightKg > 0 else { return nil }
        let m = heightCm / 100.0
        return weightKg / (m * m)
    }

    /// Mifflin–St Jeor basal metabolic rate (kcal/day).
    static func mifflinStJeorBMR(
        weightKg: Double,
        heightCm: Double,
        age: Int,
        sex: BiologicalSex
    ) -> Double? {
        guard weightKg > 0, heightCm > 0, age > 0 else { return nil }
        let base = (10 * weightKg) + (6.25 * heightCm) - (5 * Double(age))
        switch sex {
        case .male:
            return base + 5
        case .female:
            return base - 161
        case .unspecified:
            // Average of male/female offsets when sex is unknown.
            return base - 78
        }
    }

    /// Total daily energy expenditure using activity multiplier (default moderately active 1.375).
    static func dailyCalories(
        weightKg: Double,
        heightCm: Double,
        age: Int,
        sex: BiologicalSex,
        activityMultiplier: Double = 1.375
    ) -> Double? {
        guard let bmr = mifflinStJeorBMR(
            weightKg: weightKg,
            heightCm: heightCm,
            age: age,
            sex: sex
        ) else { return nil }
        return (bmr * activityMultiplier).rounded()
    }

    /// Suggested protein target (~1.6 g/kg for general active adults).
    static func proteinGoalGrams(weightKg: Double) -> Double {
        (weightKg * 1.6).rounded()
    }

    static func refreshGoals(for profile: HealthProfile) {
        guard
            let weight = profile.weightKg,
            let height = profile.heightCm,
            let age = profile.age
        else { return }

        if let calories = dailyCalories(
            weightKg: weight,
            heightCm: height,
            age: age,
            sex: profile.biologicalSex,
            activityMultiplier: profile.activityMultiplier
        ) {
            profile.dailyCalorieGoal = calories
        }
        profile.proteinGoalGrams = proteinGoalGrams(weightKg: weight)
    }
}
