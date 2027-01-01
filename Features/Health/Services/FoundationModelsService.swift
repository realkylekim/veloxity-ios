import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence / Foundation Models nutrition analysis with deterministic fallback.
/// When Foundation Models is unavailable (simulator, older OS, restricted device),
/// use a local estimate only when notes or Vision labels match a known food.
actor FoundationModelsService {
    static let shared = FoundationModelsService()

    struct AnalysisRequest: Sendable {
        var visionLabels: [String]
        var mealType: MealType
        var profile: HealthProfileSnapshot
        var manualDescription: String?
        /// Kilocalories already saved today. This meal is not included.
        var caloriesLoggedToday: Double = 0
    }

    func analyze(_ request: AnalysisRequest) async -> NutritionAnalysis {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
            if let modelResult = await analyzeWithFoundationModels(request) {
                return modelResult
            }
        }
        #endif
        return heuristicAnalysis(request)
    }

    // MARK: - Foundation Models path

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func analyzeWithFoundationModels(_ request: AnalysisRequest) async -> NutritionAnalysis? {
        // Foundation Models availability varies by device and Apple Intelligence entitlement.
        // Soft-fail into heuristic path when the session cannot start.
        do {
            let session = LanguageModelSession()
            let prompt = buildPrompt(request)
            let response = try await session.respond(to: prompt)
            return parseModelJSON(
                response.content,
                fallbackLabels: request.visionLabels,
                profile: request.profile,
                caloriesLoggedToday: request.caloriesLoggedToday
            )
        } catch {
            return nil
        }
    }

    private func buildPrompt(_ request: AnalysisRequest) -> String {
        let labels = request.visionLabels.isEmpty ? "unknown plated meal" : request.visionLabels.joined(separator: ", ")
        let manual = request.manualDescription.map { "User description: \($0)." } ?? ""
        let allergies = request.profile.allergies.joined(separator: ", ")
        let conditions = request.profile.conditions.joined(separator: ", ")
        return """
        You are a nutrition analyst for a private journal. Given a \(request.mealType.displayName.lowercased()) photo classified as: \(labels). \(manual)
        User allergies: \(allergies.isEmpty ? "none listed" : allergies).
        User conditions: \(conditions.isEmpty ? "none listed" : conditions).
        Kilocalories already logged today, before this meal: \(Int(request.caloriesLoggedToday.rounded())).
        Daily calorie goal: \(request.profile.dailyCalorieGoal.map { String(Int($0.rounded())) } ?? "unset").
        If the suggestion mentions kilocalories remaining, subtract this meal and the kilocalories already logged from the daily goal.
        Return ONLY compact JSON with keys:
        foodDescription (string), calories, proteinGrams, carbsGrams, fatGrams, sugarGrams, fiberGrams (numbers),
        majorNutrients (array of {name, amount, unit}), suggestion (string mark quantities as estimates, no medical advice).
        """
    }

    private func parseModelJSON(
        _ text: String,
        fallbackLabels: [String],
        profile: HealthProfileSnapshot,
        caloriesLoggedToday: Double
    ) -> NutritionAnalysis? {
        guard let data = extractJSONObject(from: text)?.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        let nutrients = (obj["majorNutrients"] as? [[String: Any]])?.compactMap { item -> NutrientItem? in
            guard let name = item["name"] as? String else { return nil }
            return NutrientItem(
                name: name,
                amount: String(describing: item["amount"] ?? ""),
                unit: item["unit"] as? String ?? ""
            )
        } ?? []

        guard double(obj["calories"]) > 0 else { return nil }
        return NutritionAnalysis(
            calories: double(obj["calories"]),
            proteinGrams: double(obj["proteinGrams"]),
            carbsGrams: double(obj["carbsGrams"]),
            fatGrams: double(obj["fatGrams"]),
            sugarGrams: double(obj["sugarGrams"]),
            fiberGrams: double(obj["fiberGrams"]),
            majorNutrients: nutrients,
            suggestion: obj["suggestion"] as? String ?? personalizedSuggestion(
                labels: fallbackLabels,
                profile: profile,
                calories: double(obj["calories"]),
                caloriesLoggedToday: caloriesLoggedToday
            ),
            foodDescription: (obj["foodDescription"] as? String)
                ?? fallbackLabels.prefix(3).joined(separator: ", ").capitalized
        )
    }

    private func extractJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            return nil
        }
        return String(text[start...end])
    }

    private func double(_ any: Any?) -> Double {
        let number = (any as? Double) ?? (any as? String).flatMap { Double($0) }
        guard let number, number.isFinite, (0...100_000).contains(number) else { return 0 }
        return number
    }
    #endif

    // MARK: - Heuristic fallback (always on-device)

    func heuristicAnalysis(_ request: AnalysisRequest) -> NutritionAnalysis {
        let labels = (request.visionLabels + [request.manualDescription ?? ""]).map { $0.lowercased() }.filter { !$0.isEmpty }
        let description = request.manualDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
        let foodName: String = {
            if let description, !description.isEmpty { return description }
            if labels.isEmpty { return "\(request.mealType.displayName) meal" }
            return labels.prefix(3).joined(separator: ", ").capitalized
        }()

        var calories = 0.0, protein = 0.0, carbs = 0.0, fat = 0.0, sugar = 0.0, fiber = 0.0
        var nutrients: [NutrientItem] = []

        func bump(_ cal: Double, _ p: Double, _ c: Double, _ f: Double, _ s: Double, _ fi: Double) {
            calories = cal; protein = p; carbs = c; fat = f; sugar = s; fiber = fi
        }

        if labels.contains(where: { $0.contains("salad") }) {
            bump(320, 18, 28, 12, 6, 9)
            nutrients.append(NutrientItem(name: "Vitamin A", amount: "420", unit: "mcg"))
        } else if labels.contains(where: { $0.contains("pizza") }) {
            bump(680, 28, 72, 28, 8, 4)
        } else if labels.contains(where: { $0.contains("sushi") || $0.contains("seafood") || $0.contains("fish") }) {
            bump(410, 32, 38, 10, 4, 2)
            nutrients.append(NutrientItem(name: "Omega-3", amount: "1.2", unit: "g"))
        } else if labels.contains(where: { $0.contains("burger") || $0.contains("sandwich") }) {
            bump(620, 30, 48, 28, 9, 3)
        } else if labels.contains(where: { $0.contains("pasta") || $0.contains("noodle") }) {
            bump(540, 20, 70, 16, 5, 5)
        } else if labels.contains(where: { $0.contains("fruit") || $0.contains("apple") || $0.contains("banana") || $0.contains("berry") }) {
            bump(180, 2, 42, 1, 28, 5)
            nutrients = [
                NutrientItem(name: "Vitamin C", amount: "45", unit: "mg"),
                NutrientItem(name: "Potassium", amount: "380", unit: "mg"),
                NutrientItem(name: "Fiber", amount: "5", unit: "g")
            ]
        } else if labels.contains(where: { $0.contains("egg") || $0.contains("breakfast") }) {
            bump(380, 24, 22, 22, 4, 2)
        } else if labels.contains(where: { $0.contains("rice") || $0.contains("bowl") }) {
            bump(490, 26, 58, 14, 6, 5)
        }

        guard calories > 0 else {
            var result = NutritionAnalysis.empty
            result.foodDescription = foodName
            result.suggestion = "No reliable estimate. Enter values from the nutrition label."
            return result
        }
        switch request.mealType {
        case .snack:
            calories *= 0.55; protein *= 0.55; carbs *= 0.55; fat *= 0.55; sugar *= 0.7; fiber *= 0.7
        case .breakfast:
            calories *= 0.9
        case .dinner:
            calories *= 1.05
        case .lunch:
            break
        }

        return NutritionAnalysis(
            calories: calories.rounded(),
            proteinGrams: protein.rounded(),
            carbsGrams: carbs.rounded(),
            fatGrams: fat.rounded(),
            sugarGrams: sugar.rounded(),
            fiberGrams: fiber.rounded(),
            majorNutrients: nutrients,
            suggestion: personalizedSuggestion(
                labels: labels,
                profile: request.profile,
                calories: calories,
                caloriesLoggedToday: request.caloriesLoggedToday
            ),
            foodDescription: foodName
        )
    }

    private func personalizedSuggestion(
        labels: [String],
        profile: HealthProfileSnapshot,
        calories: Double,
        caloriesLoggedToday: Double
    ) -> String {
        if profile.allergies.contains(where: { allergy in
            labels.contains { $0.localizedCaseInsensitiveContains(allergy) }
        }) {
            return "This meal may conflict with your allergies — choose an alternative next time."
        }
        if let goal = profile.dailyCalorieGoal {
            let remaining = Swift.max(0, goal - caloriesLoggedToday - calories)
            return "Estimated intake after this meal leaves \(Int(remaining.rounded())) kcal remaining toward today's \(Int(goal.rounded())) kcal goal."
        }
        return "Check the serving size against the label and adjust the estimate if needed."
    }

    /// One spoken meal idea. Foundation Models when it is available, otherwise the calories left.
    func suggestMeal(remaining: Int, hasGoal: Bool, mealTitle: String, allergies: [String]) async -> String {
        let avoid = allergies.isEmpty ? "none listed" : allergies.joined(separator: ", ")
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
            do {
                let session = LanguageModelSession()
                let response = try await session.respond(
                    to: """
                    Suggest one \(mealTitle) for a nutrition journal.
                    \(hasGoal && remaining > 0 ? "Remaining energy budget: \(remaining) kcal." : "Do not suggest a specific calorie target.")
                    Avoid these allergies: \(avoid).
                    Reply with one short sentence. Do not give medical advice.
                    """
                )
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            } catch {
                // Soft-fail into the calorie sentence below.
            }
        }
        #endif
        guard hasGoal else {
            return "No calorie goal is set. A balanced \(mealTitle) is a steady choice."
        }
        if remaining <= 0 {
            return "Today's calorie goal is already met. Keep \(mealTitle) light."
        }
        return "A \(mealTitle) around \(remaining) kilocalories fits the rest of today's goal."
    }
}

extension FoundationModelsService {
    /// Only daily aggregates enter the on-device session. No notes, photographs or identifiers.
    func journalInsight(days: [JournalDay], language: String) async -> String? {
        #if canImport(FoundationModels)
        guard #available(iOS 26, *), SystemLanguageModel.default.isAvailable,
              days.contains(where: { $0.meals > 0 || $0.water > 0 }),
              !Task.isCancelled else { return nil }
        let session = LanguageModelSession(instructions: """
        Summarize a personal logging journal in one brief, warm sentence in \(language).
        Mention one pattern in the recorded data, prioritizing today. For a single day,
        describe what has been logged. Missing entries are unknown, never zero intake.
        Do not extrapolate from partial days, give health advice, judge intake, or infer causes.
        Use no numbers, headings or markdown. Only report observations supported by the log.
        """)
        let records = days.map { $0.observation }.joined(separator: "\n")
        guard let response = try? await session.respond(to: "Oldest to newest, last is today.\n" + records),
              !Task.isCancelled else { return nil }
        let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 240, !text.contains(where: { $0.isNumber || $0.isNewline }) else { return nil }
        return text
        #else
        return nil
        #endif
    }
}
