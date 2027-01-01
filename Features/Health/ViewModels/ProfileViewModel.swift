import Foundation
import SwiftData

@Observable
@MainActor
final class ProfileViewModel {
    var isSyncingHealth = false
    var statusMessage: String?
    var errorMessage: String?

    private let health = HealthKitService.shared

    func ensureProfile(context: ModelContext, profiles: [HealthProfile]) -> HealthProfile {
        if let existing = profiles.first {
            return existing
        }
        if let stored = try? context.fetch(FetchDescriptor<HealthProfile>()).first { return stored }
        let profile = HealthProfile()
        NutritionCalculator.refreshGoals(for: profile)
        context.insert(profile)
        return profile
    }

    func requestHealthAccess(for profile: HealthProfile) async {
        guard !isSyncingHealth else { return }
        statusMessage = nil
        isSyncingHealth = true
        errorMessage = nil
        defer { isSyncingHealth = false }
        do {
            try await health.requestAuthorization()
            let lastSync = profile.lastHealthKitSync
            await health.loadInto(profile: profile)
            guard profile.lastHealthKitSync != lastSync else {
                statusMessage = "No data was shared. You can enter your details manually."
                return
            }
            try profile.modelContext?.save()
            OxygenPublisher.publish()
            statusMessage = "Health data updated."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Using manual profile values."
        }
    }

    func saveManualEdits(_ profile: HealthProfile, context: ModelContext) {
        profile.dailyCalorieGoal = nil
        profile.proteinGoalGrams = nil
        NutritionCalculator.refreshGoals(for: profile)
        do {
            try context.save()
            errorMessage = nil
        } catch {
            errorMessage = "Couldn’t save your profile. Please try again."
            return
        }
        OxygenPublisher.publish()
        statusMessage = "Profile saved."
    }

    func completeOnboarding(_ profile: HealthProfile, context: ModelContext) {
        profile.hasCompletedOnboarding = true
        NutritionCalculator.refreshGoals(for: profile)
        do {
            try context.save()
            OxygenPublisher.publish()
        } catch {
            profile.hasCompletedOnboarding = false
            errorMessage = "Couldn’t save your journal. Check your device storage and try again."
        }
    }
}
