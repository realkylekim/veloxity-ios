import AppIntents
import Foundation
import SwiftData

/// On-device meal idea. Reads the health profile only inside the app process.
struct SuggestMealIntent: AppIntent {
    static let title: LocalizedStringResource = "Suggest a Meal"
    static let description = IntentDescription("Suggests a meal that fits the calories left today.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let request = await MainActor.run(body: { () -> (Int, Bool, String, [String])? in
            guard let context = OxygenModels.container?.mainContext,
                  let profiles = try? context.fetch(FetchDescriptor<HealthProfile>()) else { return nil }
            let snapshot = OxygenPublisher.makeSnapshot(context: context)
            let allergies = profiles.first?.allergies ?? []
            return (snapshot.caloriesLeft, snapshot.calorieGoal > 0, snapshot.nextMealTitle, allergies)
        }) else {
            return .result(dialog: "Open Health in Veloxity to check your profile.")
        }
        let text = await FoundationModelsService.shared.suggestMeal(
            remaining: request.0,
            hasGoal: request.1,
            mealTitle: request.2,
            allergies: request.3
        )
        return .result(dialog: "\(text)")
    }
}
