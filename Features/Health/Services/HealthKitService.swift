import Foundation
import HealthKit

/// Reads height, body mass, blood type, and clinical records when available.
/// Clinical records require a special entitlement and are not available on all accounts —
/// failures fall back to manual profile fields without blocking the app.
@MainActor
final class HealthKitService {
    static let shared = HealthKitService()

    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var includesRecords: Bool {
        Bundle.main.object(forInfoDictionaryKey: "HealthClinicalRecordsEnabled") as? Bool == true
            && store.supportsHealthRecords()
    }

    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = []
        if let height = HKObjectType.quantityType(forIdentifier: .height) {
            types.insert(height)
        }
        if let mass = HKObjectType.quantityType(forIdentifier: .bodyMass) {
            types.insert(mass)
        }
        let characteristics: [HKCharacteristicTypeIdentifier] = [
            .bloodType, .biologicalSex, .dateOfBirth,
        ]
        for identifier in characteristics {
            if let type = HKObjectType.characteristicType(forIdentifier: identifier) {
                types.insert(type)
            }
        }

        guard includesRecords else { return types }
        if let allergy = HKObjectType.clinicalType(forIdentifier: .allergyRecord) {
            types.insert(allergy)
        }
        if let condition = HKObjectType.clinicalType(forIdentifier: .conditionRecord) {
            types.insert(condition)
        }
        return types
    }

    func requestAuthorization() async throws {
        guard isAvailable else {
            throw HealthKitError.unavailable
        }
        try await store.requestAuthorization(toShare: [], read: readTypes)
    }

    func loadInto(profile: HealthProfile) async {
        guard isAvailable else { return }

        var imported = false
        if let height = await latestQuantity(.height, unit: .meterUnit(with: .centi)) {
            imported = true
            profile.heightCm = height
        }
        if let mass = await latestQuantity(.bodyMass, unit: .gramUnit(with: .kilo)) {
            imported = true
            profile.weightKg = mass
        }

        do {
            let blood = try store.bloodType()
            if let type = Self.displayBloodType(blood.bloodType) {
                imported = true
                profile.bloodTypeRaw = type
            }
        } catch {
            // Characteristic may be denied — keep manual value.
        }

        do {
            let sex = try store.biologicalSex()
            switch sex.biologicalSex {
            case .female:
                profile.biologicalSex = .female
                imported = true
            case .male:
                profile.biologicalSex = .male
                imported = true
            default: break
            }
        } catch { }

        do {
            let components = try store.dateOfBirthComponents()
            if let year = components.year {
                imported = true
                profile.birthYear = year
            }
        } catch { }

        let allergies = await clinicalTitles(for: .allergyRecord)
        if !allergies.isEmpty {
            profile.allergiesText = mergeList(profile.allergiesText, allergies)
        }

        let conditions = await clinicalTitles(for: .conditionRecord)
        if !conditions.isEmpty {
            profile.conditionsText = mergeList(profile.conditionsText, conditions)
        }

        guard imported || !allergies.isEmpty || !conditions.isEmpty else { return }
        profile.lastHealthKitSync = .now
        NutritionCalculator.refreshGoals(for: profile)
    }

    private func latestQuantity(
        _ id: HKQuantityTypeIdentifier,
        unit: HKUnit
    ) async -> Double? {
        guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return nil }
        return await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: type,
                predicate: nil,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                let value = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }

    /// Attempts to read clinical record display names. Returns empty on entitlement / auth failure.
    private func clinicalTitles(for identifier: HKClinicalTypeIdentifier) async -> [String] {
        guard includesRecords, let clinicalType = HKObjectType.clinicalType(forIdentifier: identifier) else {
            return []
        }
        return await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: clinicalType,
                predicate: nil,
                limit: 40,
                sortDescriptors: [sort]
            ) { _, samples, error in
                if error != nil {
                    continuation.resume(returning: [])
                    return
                }
                let titles = (samples as? [HKClinicalRecord])?
                    .compactMap { $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty } ?? []
                continuation.resume(returning: titles)
            }
            store.execute(query)
        }
    }

    private func mergeList(_ existing: String, _ incoming: [String]) -> String {
        var set = Set(
            existing.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        var display: [String] = existing
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for item in incoming where !set.contains(item.lowercased()) {
            set.insert(item.lowercased())
            display.append(item)
        }
        return display.joined(separator: ", ")
    }

    private static func displayBloodType(_ type: HKBloodType) -> String? {
        switch type {
        case .aPositive: return "A+"
        case .aNegative: return "A-"
        case .bPositive: return "B+"
        case .bNegative: return "B-"
        case .abPositive: return "AB+"
        case .abNegative: return "AB-"
        case .oPositive: return "O+"
        case .oNegative: return "O-"
        case .notSet: return nil
        @unknown default: return nil
        }
    }
}

nonisolated enum HealthKitError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Health data is not available on this device."
        }
    }
}
