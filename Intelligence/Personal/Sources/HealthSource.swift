import CoreMotion
import Foundation
import HealthKit

struct HealthSource:PersonalProvider {
    let source = PersonalSource.health
    private static let store = HKHealthStore()
    enum Measure:String,CaseIterable,Sendable {
        case sleep, steps, distance, energy, exercise, heart, resting, weight, workouts
        fileprivate var quantity:(HKQuantityTypeIdentifier,HKUnit,HKStatisticsOptions,String)? {
            let beats = HKUnit.count().unitDivided(by:.minute())
            return switch self {
            case .steps: (.stepCount,.count(),.cumulativeSum,"steps")
            case .distance: (.distanceWalkingRunning,.meterUnit(with:.kilo),.cumulativeSum,"km")
            case .energy: (.activeEnergyBurned,.kilocalorie(),.cumulativeSum,"kcal")
            case .exercise: (.appleExerciseTime,.minute(),.cumulativeSum,"min")
            case .heart: (.heartRate,beats,.discreteAverage,"bpm")
            case .resting: (.restingHeartRate,beats,.discreteAverage,"bpm")
            case .weight: (.bodyMass,.gramUnit(with:.kilo),.discreteAverage,"kg")
            case .sleep,.workouts: nil
            }
        }
    }
    private static var types:Set<HKObjectType> {
        Set(Measure.allCases.compactMap { $0.quantity.map { HKQuantityType($0.0) } } as [HKObjectType] + [HKCategoryType(.sleepAnalysis),HKObjectType.workoutType()])
    }
    func grant() async -> PersonalGrant {
        guard HKHealthStore.isHealthDataAvailable() else { return .missing("Health") }
        // Health never says whether reading was refused, only whether it was asked.
        let status = try? await Self.store.statusForAuthorizationRequest(toShare:[],read:Self.types)
        return status == .unnecessary ? .granted : .notAsked
    }
    func ask() async -> PersonalGrant {
        guard HKHealthStore.isHealthDataAvailable() else { return await grant() }
        try? await Self.store.requestAuthorization(toShare:[],read:Self.types)
        return await grant()
    }

    struct Day:Sendable { var day:Date; var value:Double }
    func days(_ measure:Measure,_ count:Int) async throws -> [Day] {
        guard HKHealthStore.isHealthDataAvailable() else { throw AgentProblem("Health is not available on this device.") }
        let calendar = Calendar.current, today = calendar.startOfDay(for:Date()), from = calendar.date(byAdding:.day,value:1 - max(1,min(120,count)),to:today)!
        if measure == .sleep { return try await nights(from) }
        guard let (id,unit,option,_) = measure.quantity else { return [] }
        let query = HKStatisticsCollectionQueryDescriptor(predicate:.quantitySample(type:HKQuantityType(id),predicate:HKQuery.predicateForSamples(withStart:from,end:nil)),
                                                          options:option,anchorDate:today,intervalComponents:DateComponents(day:1))
        let result = try await query.result(for:Self.store)
        var days:[Day] = []
        result.enumerateStatistics(from:from,to:Date()) { item,_ in
            if let value = (option == .cumulativeSum ? item.sumQuantity() : item.averageQuantity())?.doubleValue(for:unit) { days.append(Day(day:item.startDate,value:value)) }
        }
        return days
    }
    /// Hours asleep, counted for the day of waking. Several devices can report the same night, so overlaps count once.
    private func nights(_ from:Date) async throws -> [Day] {
        let asleep = HKQuery.predicateForSamples(withStart:from.addingTimeInterval(-12 * 3600),end:nil)
        let samples = try await HKSampleQueryDescriptor(predicates:[.categorySample(type:HKCategoryType(.sleepAnalysis),predicate:asleep)],sortDescriptors:[SortDescriptor(\.startDate)]).result(for:Self.store)
        let real = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        return Self.nights(samples.filter { real.contains($0.value) }.map { $0.startDate..<$0.endDate })
    }
    static func nights(_ spans:[Range<Date>],calendar:Calendar = .current) -> [Day] {
        var joined:[Range<Date>] = []
        for span in spans.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
            if let last = joined.last, span.lowerBound <= last.upperBound { joined[joined.count - 1] = last.lowerBound..<max(last.upperBound,span.upperBound) } else { joined.append(span) }
        }
        // Sleep that starts after six in the evening belongs to the next day.
        let days = Dictionary(grouping:joined) { calendar.startOfDay(for:$0.lowerBound.addingTimeInterval(6 * 3600)) }
        return days.map { Day(day:$0,value:$1.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) } / 3600) }.sorted { $0.day < $1.day }
    }
    func workouts(_ count:Int) async throws -> [String] {
        let from = Date().addingTimeInterval(Double(-max(1,min(120,count))) * 86400)
        let list = try await HKSampleQueryDescriptor(predicates:[.workout(HKQuery.predicateForSamples(withStart:from,end:nil))],sortDescriptors:[SortDescriptor(\.startDate,order:.reverse)],limit:40).result(for:Self.store)
        return list.map { workout in
            let energy = workout.statistics(for:HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for:.kilocalorie())
            return AgentClock.text(workout.startDate) + " | " + Self.name(workout.workoutActivityType) + " | \(Int(workout.duration / 60)) min" + (energy.map { " | \(Int($0)) kcal" } ?? "")
        }
    }
    private static func name(_ type:HKWorkoutActivityType) -> String {
        switch type {
        case .running: "running"
        case .walking: "walking"
        case .cycling: "cycling"
        case .swimming: "swimming"
        case .yoga: "yoga"
        case .hiking: "hiking"
        case .traditionalStrengthTraining,.functionalStrengthTraining: "strength training"
        case .highIntensityIntervalTraining: "interval training"
        case .basketball: "basketball"
        case .soccer: "football"
        case .tennis: "tennis"
        case .badminton: "badminton"
        case .dance,.cardioDance,.socialDance: "dance"
        default: "workout"
        }
    }
    /// The newest night, for plans that should be lighter after a short one.
    func lastNight() async -> Double? { try? await days(.sleep,2).last?.value }
    static func report(_ measure:Measure,_ days:[Day]) -> String {
        guard !days.isEmpty else { return "\(measure.rawValue): no records. Health does not say whether that is because reading is off." }
        let unit = measure == .sleep ? "h" : measure.quantity?.3 ?? ""
        func number(_ value:Double) -> String { value.formatted(.number.locale(Locale(identifier:"en_US_POSIX")).grouping(.never).precision(.fractionLength(0...1))) }
        let half = days.count / 2, average = days.map(\.value).reduce(0,+) / Double(days.count)
        var text = "\(measure.rawValue): average \(number(average)) \(unit) over \(days.count) days"
        if half >= 3 {
            let before = days.prefix(half).map(\.value).reduce(0,+) / Double(half), after = days.suffix(half).map(\.value).reduce(0,+) / Double(half)
            text += ", earlier half \(number(before)), later half \(number(after))"
        }
        return text + "\n" + days.suffix(14).map { AgentClock.text($0.day,day:true) + ": " + number($0.value) }.joined(separator:"; ")
    }
}

struct MotionSource:PersonalProvider {
    let source = PersonalSource.motion
    private static let activity = CMMotionActivityManager(), steps = CMPedometer()
    func grant() async -> PersonalGrant {
        guard CMMotionActivityManager.isActivityAvailable() || CMPedometer.isStepCountingAvailable() else { return .missing("Motion") }
        return switch CMMotionActivityManager.authorizationStatus() {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .refused
        }
    }
    func ask() async -> PersonalGrant {
        // Reading a moment of it is what makes iOS ask.
        _ = try? await walked(Date().addingTimeInterval(-60))
        return await grant()
    }
    func walked(_ from:Date) async throws -> (steps:Int,metres:Double) {
        guard CMPedometer.isStepCountingAvailable() else { throw AgentProblem("This device does not count steps.") }
        return try await withCheckedThrowingContinuation { next in
            Self.steps.queryPedometerData(from:from,to:Date()) { data,error in
                if let data { next.resume(returning:(data.numberOfSteps.intValue,data.distance?.doubleValue ?? 0)) } else { next.resume(throwing:error ?? AgentProblem.closed("motion")) }
            }
        }
    }
    func moving() async throws -> String {
        guard CMMotionActivityManager.isActivityAvailable() else { throw AgentProblem("This device does not record movement.") }
        let latest:String? = await withCheckedContinuation { next in
            Self.activity.queryActivityStarting(from:Date().addingTimeInterval(-900),to:Date(),to:.main) { list,_ in
                next.resume(returning:list?.last(where:{ $0.confidence != .low }).map { item in
                    let name = item.automotive ? "in a vehicle" : item.cycling ? "cycling" : item.running ? "running" : item.walking ? "walking" : item.stationary ? "still" : "unknown"
                    return name + " since " + AgentClock.text(item.startDate)
                })
            }
        }
        guard let latest else { throw AgentProblem("No movement was recorded in the last quarter of an hour.") }
        return latest
    }
}
