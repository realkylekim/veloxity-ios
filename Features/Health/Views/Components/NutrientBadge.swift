import SwiftUI

struct NutrientBadge: View {
    var title: String
    var value: String
    var unit: String
    var systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, icon: systemImage)
                .font(.face(.caption,.semibold))
                .foregroundStyle(OxygenColor.accent)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.face(.title3,.bold))
                    .monospacedDigit()
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .oxygenGlass(cornerRadius: 16, interactive: false)
    }
}

struct MacroRingSummary: View {
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    var calorieGoal: Double?

    var body: some View {
        GlassWell {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Today")
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(.secondary)
                        Text("\(Int(calories)) kcal")
                            .font(.face(.largeTitle,.bold))
                            .monospacedDigit()
                        if let calorieGoal {
                            Text("of \(Int(calorieGoal)) kcal goal")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    ProgressView(value: min(calories, calorieGoal ?? max(calories, 1)), total: max(calorieGoal ?? 2000, 1))
                        .progressViewStyle(.circular)
                        .tint(OxygenColor.accent)
                        .frame(width: 54, height: 54)
                        .oxygenGlassCircle(interactive: false, tint: OxygenColor.glassTint)
                }
                HStack(spacing: 10) {
                    mini("Protein", protein, "g")
                    mini("Carbs", carbs, "g")
                    mini("Fat", fat, "g")
                }
            }
        }
    }

    private func mini(_ title: String, _ value: Double, _ unit: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("\(Int(value))\(unit)")
                .font(.face(.subheadline,.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }
}
