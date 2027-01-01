import SwiftUI
import UIKit

struct MealDetailView: View {
    let meal: MealEntry
    var onDelete: () -> Void

    @State private var confirmsDeletion = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    photo
                    VStack(alignment: .leading, spacing: 6) {
                        Text(meal.mealType.displayName)
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(OxygenColor.accent)
                        Text(meal.foodDescription.isEmpty ? "Meal" : meal.foodDescription)
                            .font(JournalInk.title)
                        Text(meal.timestamp.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Text(meal.hasUserEdits ? "Your values" : "Estimated nutrition")
                        .font(.headline)
                    MealNutritionSummary(analysis: meal.analysis, showsExtras: true)

                    if !meal.majorNutrients.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Estimated micronutrients").font(.headline)
                            ForEach(meal.majorNutrients) { item in
                                LabeledContent(item.name, value: "\(item.amount) \(item.unit)")
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                        .padding(.top, 10)
                    }

                    if let suggestion = meal.suggestion, !suggestion.isEmpty {
                        Text(suggestion).font(.body).lineSpacing(3).padding(.top, 8)
                    }

                    if meal.isManualEntry && !meal.hasUserEdits {
                        Text("Manual entry")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 580)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(OxygenColor.formCard.ignoresSafeArea())
            .foregroundStyle(OxygenColor.formInk)
            .confirmationDialog("Delete this meal and its nutrition record?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
                Button("Delete meal", role: .destructive, action: onDelete)
                Button("Cancel", role: .cancel) {}
            }
            .navigationTitle("Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", icon: "trash", role: .destructive) { confirmsDeletion = true }
                }
            }
        }
    }

    @ViewBuilder
    private var photo: some View {
        if let data = meal.photoData, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity)
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// Each segment represents grams, not a calorie split. Sugar and fiber are
/// listed separately to avoid counting them twice in the carbohydrate total.
struct MealNutritionSummary: View {
    let analysis: NutritionAnalysis
    let showsExtras: Bool
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false

    private var macros: [(name: String, grams: Double, ink: Color)] {
        [("Protein", analysis.proteinGrams, OxygenColor.accent),
         ("Carbs", analysis.carbsGrams, OxygenColor.fieldInk),
         ("Fat", analysis.fatGrams, OxygenColor.fieldInk.opacity(0.36))]
    }

    var body: some View {
        let total = macros.reduce(0) { $0 + max(0, $1.grams) }
        let columns = textSize.isAccessibilitySize ? 1 : 3
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(analysis.calories.mealValue)
                    .font(.face(.largeTitle,.semibold)).tracking(-1).monospacedDigit()
                Text("kcal").font(.body).foregroundStyle(OxygenColor.fieldSecondary)
            }
            .accessibilityElement(children: .combine)
            if total > 0 {
                GeometryReader { area in
                    HStack(spacing: 0) {
                        ForEach(macros, id: \.name) { item in
                            item.ink.frame(width: area.size.width * max(0, item.grams) / total)
                        }
                    }
                    .clipShape(Capsule())
                    .scaleEffect(x: appeared || reduced ? 1 : 0, anchor: .leading)
                    .animation(reduced ? nil : .smooth(duration: 0.38), value: appeared)
                    .onAppear { appeared = true }
                }
                .frame(height: 7)
                .accessibilityHidden(true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns), spacing: 12) {
                ForEach(macros, id: \.name) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            if total > 0 {
                                Circle().fill(item.ink).frame(width: 7, height: 7)
                            }
                            Text(item.name).font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
                        }
                        Text("\(item.grams.mealValue) g").font(.headline.monospacedDigit())
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if showsExtras {
                LabeledContent("Sugar", value: "\(analysis.sugarGrams.mealValue) g")
                LabeledContent("Fiber", value: "\(analysis.fiberGrams.mealValue) g")
            }
        }
        .monospacedDigit()
    }
}
