import SwiftUI
import SwiftData
import UIKit

/// Analysis is tied to the current draft. Edits invalidate stale results.
struct MealLogSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [HealthProfile]

    @Bindable var viewModel: CalendarViewModel
    var profile: HealthProfile?
    var onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editingNutrition = false
    @FocusState private var writing: Bool
    private var resolvedProfile: HealthProfile? { profile ?? profiles.first }

    private var hasValues: Bool {
        guard let analysis = viewModel.draftAnalysis else { return false }
        return analysis.hasUserEdits || analysis.calories > 0 || analysis.proteinGrams > 0
            || analysis.carbsGrams > 0 || analysis.fatGrams > 0 || analysis.sugarGrams > 0 || analysis.fiberGrams > 0
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !Calendar.current.isDateInToday(viewModel.selectedDate) {
                        Label(viewModel.selectedDate.formatted(date: .long, time: .omitted), icon: "calendar")
                            .font(.face(.subheadline,.medium))
                    }
                    if viewModel.draftAnalysis != nil {
                        analysisSection.transition(.opacity).id("result")
                        Divider()
                    }
                    photoPreview
                    if viewModel.draftAnalysis?.hasUserEdits != true { descriptionField }
                    mealTypePicker
                    DatePicker(healthText("mealTime"), selection: Binding(
                        get: { viewModel.logTimestamp() },
                        set: { viewModel.draftTime = $0 }
                    ), displayedComponents: .hourAndMinute)
                    .datePickerStyle(.compact)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("health.meal.time")
                    if viewModel.draftAnalysis == nil {
                        Button { editingNutrition = true } label: {
                            Label("Enter nutrition manually", icon: "number.square")
                                .font(.face(.subheadline,.semibold))
                                .foregroundStyle(OxygenColor.accent)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(OxygenPressStyle())
                    }
                    if resolvedProfile == nil {
                        Text("Set up your health profile before analyzing a meal.")
                            .font(.footnote).foregroundStyle(OxygenColor.warm)
                    }
                    if let error = viewModel.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .disabled(viewModel.isAnalyzing)
                .onChange(of: viewModel.draftManualDescription) { invalidateEstimate() }
                .onChange(of: viewModel.draftMealType) { invalidateEstimate() }
                .padding(.bottom, 12)
            }
            .onChange(of: viewModel.draftAnalysis != nil) { _, hasResult in
                if hasResult { withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { scroll.scrollTo("result",anchor:.top) } }
            }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: viewModel.draftAnalysis != nil)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if viewModel.draftAnalysis?.hasUserEdits != true {
                    analyzeActions
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
            }
            .background(OxygenColor.formCard.ignoresSafeArea())
            .foregroundStyle(OxygenColor.formInk)
            .sheet(isPresented: $editingNutrition) {
                MealNutritionEditor(analysis: viewModel.draftAnalysis, description: viewModel.draftManualDescription) { updated in
                    viewModel.draftAnalysis = updated
                    viewModel.errorMessage = nil
                }
                .presentationDragIndicator(.visible)
            }
            .navigationTitle(healthText("logMeal"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        viewModel.resetDraft()
                        onDismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try viewModel.saveDraft(context: modelContext)
                            TouchFeedback.shared.play(.mealSaved)
                            onDismiss()
                        } catch {
                            TouchFeedback.shared.play(.warning)
                            viewModel.errorMessage = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!hasValues || viewModel.isAnalyzing)
                }
            }
            .overlay {
                if viewModel.isAnalyzing {
                    LoadingOverlay(message: "Reading nutrition")
                }
            }
        }
        .presentationBackground(OxygenColor.formCard)
    }

    private func invalidateEstimate() {
        if viewModel.draftAnalysis?.hasUserEdits != true { viewModel.draftAnalysis = nil }
        viewModel.errorMessage = nil
    }

    @ViewBuilder
    private var photoPreview: some View {
        if let data = viewModel.draftPhotoData, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    @Namespace private var mealSelection

    private var mealTypePicker: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : typeSize > .large ? 2 : 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns), spacing: 8) {
            ForEach(MealType.allCases) { type in
                let selected = viewModel.draftMealType == type
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                        if !selected { TouchFeedback.shared.play(.detent) }
                        viewModel.draftMealType = type
                    }
                } label: {
                    Text(healthText(type.rawValue))
                        .font(.subheadline.weight(selected ? .bold : .medium))
                        .foregroundStyle(selected ? OxygenColor.accent : OxygenColor.fieldSecondary)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Capsule().fill(OxygenColor.accent).frame(height: 3)
                                    .matchedGeometryEffect(id: "choice", in: mealSelection)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(OxygenPressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var descriptionField: some View {
        TextField(
            viewModel.showManualFallback ? "What did you eat?" : "Optional notes",
            text: $viewModel.draftManualDescription,
            axis: .vertical
        )
        .font(.face(.title2,.semibold))
        .focused($writing)
        .lineLimit(2...5)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(writing ? OxygenColor.accent : OxygenColor.fieldInk.opacity(0.18))
                .frame(height: writing ? 2 : 1)
        }
    }

    private var analyzeActions: some View {
        VStack(spacing: 12) {
            if viewModel.draftPhotoData != nil {
                GlassCapsuleButton(title: "Analyze Photo", systemImage: "sparkles", accent: true) {
                    guard let resolvedProfile else { return }
                    writing = false
                    Task { await viewModel.analyzePhoto(profile: resolvedProfile) }
                }
            }
            GlassCapsuleButton(
                title: viewModel.draftPhotoData == nil ? "Analyze" : "Use Notes",
                systemImage: "text.viewfinder",
                accent: viewModel.draftPhotoData == nil
            ) {
                guard let resolvedProfile else { return }
                writing = false
                Task { await viewModel.analyzeManual(profile: resolvedProfile) }
            }
            .disabled(viewModel.draftManualDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(resolvedProfile == nil || viewModel.isAnalyzing)
        .frame(maxWidth: 560)
    }

    @ViewBuilder
    private var analysisSection: some View {
        if let analysis = viewModel.draftAnalysis {
            VStack(alignment: .leading, spacing: 12) {
                Button { editingNutrition = true } label: {
                    HStack {
                        Text(analysis.hasUserEdits ? "Your values" : hasValues ? "Estimated nutrition" : "No estimate available")
                            .font(.face(.subheadline,.medium)).foregroundStyle(.secondary)
                        Spacer()
                        Label(hasValues ? "Edit" : "Enter values", icon: "pencil")
                            .font(.face(.subheadline,.semibold)).foregroundStyle(OxygenColor.accent)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(OxygenPressStyle())
                Text(analysis.foodDescription.isEmpty ? "Nutrition" : analysis.foodDescription)
                    .font(.face(.title3,.bold))
                if hasValues {
                    MealNutritionSummary(analysis: analysis, showsExtras: analysis.hasUserEdits)
                } else {
                    Text("Enter the values from a nutrition label, or add more detail and analyze again.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if hasValues, let suggestion = analysis.suggestion, !suggestion.isEmpty {
                    Text(suggestion)
                        .font(.subheadline).lineSpacing(3)
                        .foregroundStyle(OxygenColor.fieldSecondary)
                }
            }
        }
    }
}

extension Double {
    var mealValue: String { formatted(.number.precision(.fractionLength(0...2))) }
}

/// Keep the editor independent of the original draft until the user applies it.
private struct MealNutritionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var inputs: [String]
    @FocusState private var focusedField: Int?

    private let fields = ["Calories", "Protein", "Carbs", "Fat", "Sugar", "Fiber"]
    private let original: NutritionAnalysis
    private let apply: (NutritionAnalysis) -> Void
    private let initialInputs: [String]

    init(analysis: NutritionAnalysis?, description: String, apply: @escaping (NutritionAnalysis) -> Void) {
        let source = analysis ?? .empty
        original = source
        self.apply = apply
        _name = State(initialValue: source.foodDescription.isEmpty ? description : source.foodDescription)
        let values = [source.calories, source.proteinGrams, source.carbsGrams, source.fatGrams, source.sugarGrams, source.fiberGrams]
        let formatted = values.map { value in
            value == 0 ? "" : value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
        }
        initialInputs = formatted
        _inputs = State(initialValue: formatted)
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func value(_ string: String) -> Double? {
        let input = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return 0 }
        let separator = Locale.current.decimalSeparator ?? "."
        let normalized = input.replacingOccurrences(of: separator, with: ".")
            .map { character in character.wholeNumberValue.map(String.init) ?? String(character) }
            .joined()
        guard normalized.allSatisfy({ $0.isNumber || $0 == "." }),
              let parsed = Double(normalized), (0...99999).contains(parsed) else { return nil }
        return parsed
    }

    private var updated: NutritionAnalysis? {
        let values = inputs.compactMap(value)
        guard values.count == fields.count, !cleanName.isEmpty,
              inputs.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        if cleanName == original.foodDescription && inputs == initialInputs { return nil }
        var result = original
        result.foodDescription = cleanName
        result.calories = values[0]
        result.proteinGrams = values[1]
        result.carbsGrams = values[2]
        result.fatGrams = values[3]
        result.sugarGrams = values[4]
        result.fiberGrams = values[5]
        result.hasUserEdits = true
        result.suggestion = nil
        if cleanName != original.foodDescription { result.majorNutrients = [] }
        return result
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("What did you eat?", text: $name, axis: .vertical)
                        .focused($focusedField, equals: -1)
                        .font(.face(.title2,.semibold)).padding(.vertical, 12)
                    Text("Nutrition per meal").font(.headline).padding(.top, 12)
                    ForEach(fields.indices, id: \.self) { index in
                        field(index)
                    }
                    Text("Enter at least one value. Blank fields count as zero.")
                        .font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
                }
                .frame(maxWidth: 520)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .oxygenCanvas()
            .navigationTitle("Nutrition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        guard let updated else { return }
                        apply(updated)
                        dismiss()
                    }.disabled(updated == nil)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
        }
    }

    private func field(_ index: Int) -> some View {
        let unit = index == 0 ? "kcal" : "g"
        let invalid = value(inputs[index]) == nil
        return VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Text(fields[index]).font(.body)
                Spacer(minLength: 8)
                TextField("0", text: $inputs[index])
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($focusedField, equals: index)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 88, maxWidth: 128, minHeight: 44)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(focusedField == index ? OxygenColor.accent : OxygenColor.fieldInk.opacity(0.16)).frame(height: 1)
                    }
                    .accessibilityLabel("\(fields[index]) in \(unit)")
                Text(unit).font(.subheadline).foregroundStyle(.secondary)
                    .frame(minWidth: 32, alignment: .leading)
            }
            if invalid {
                Text("Enter a number between 0 and 99,999.")
                    .font(.footnote).foregroundStyle(.red)
            }
        }
    }
}
