import Foundation
import Metal

/// A single resource snapshot keeps comparisons stable while a catalogue page is sorted.
/// Scores are ordinal sorting weights, never speed measurements or probabilities.
struct HubRanking: Sendable {
    enum Grade: Int, CaseIterable, Comparable, Sendable {
        case incompatible, experimental, limited, compatible, excellent, recommended
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
        var label: String {
            switch self {
            case .recommended: L10n.string("common.scheduled.recommended", table: .common)
            case .excellent: L10n.string("common.hub.excellent", table: .common)
            case .compatible: L10n.string("Compatible", table: .common)
            case .limited: L10n.string("Limited", table: .common)
            case .experimental: L10n.string("common.hub.experimental", table: .common)
            case .incompatible: L10n.string("Incompatible", table: .common)
            }
        }
    }

    enum Focus: String, CaseIterable, Sendable {
        case chat, dots, voice, reasoning, vision, lightweight, tools, coding, multilingual
        var label: String {
            switch self {
            case .chat: L10n.string("Chat", table: .common)
            case .dots: L10n.string("Dots", table: .common)
            case .voice: L10n.string("Voice", table: .common)
            case .tools: L10n.string("Tools", table: .common)
            default: L10n.string("common.hub." + rawValue, table: .common)
            }
        }
    }

    struct Rating: Sendable {
        let grade: Grade
        let score: Double
        let reasons: [String]
        let estimate: RuntimeEstimate?
        let benchmark: LocalRun?
        let provisional: Bool
        var memory: ExtendedMemory.Assessment? = nil
        var requiresInspection = false
        var downloadable: Bool { fits || requiresInspection }
        var known: Bool { !provisional || estimate != nil }
        var fits: Bool { grade >= .compatible }
        var summary: String { reasons.first ?? grade.label }
    }

    struct Item: Identifiable, Sendable {
        let repo: HubRepository
        let model: LocalModel?
        let rating: Rating
        let focus: Set<Focus>
        let score: Double
        let parameterCount: Int64?
        var id: String { repo.id }
        var runnable: Bool { repo.mayRun && model != nil && !rating.provisional && rating.fits }
        func visible(searching: Bool) -> Bool { searching || runnable }
    }

    struct Group: Identifiable, Sendable {
        let id: String
        let family: String
        let lead: Item
        var items: [Item]
    }

    private let device: DeviceProfile
    private let settings: ExtendedMemorySettings
    private let snapshot: MemorySnapshot
    private let storage: Int64
    private let installed: Set<String>
    private let byRepository: [String: [LocalModel]]
    private let machine: String
    private let processors: Int
    private let metal: Bool

    init(device: DeviceProfile = DeviceProfile(), storage: Int64? = nil, installed: [LocalModel] = LocalModel.installed,
         settings: ExtendedMemorySettings = .current) {
        self.device = device
        self.settings = settings
        snapshot = device.snapshot
        self.storage = storage ?? device.storage
        self.installed = Set(installed.map(\.digest))
        byRepository = Dictionary(grouping: installed) { $0.repo.lowercased() }
        machine = device.hardware
        processors = ProcessInfo.processInfo.activeProcessorCount
        metal = MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true
    }

    private func compatibility(_ key: String) -> String {
        L10n.string("intelligence.compatibility." + key, table: .intelligence)
    }

    func rating(_ model: LocalModel) -> Rating {
        let local = installed.contains(model.digest)
        let run = model.benchmarkHistory.first { $0.machine == machine && $0.tokens > 0 }
        func unavailable(_ reason: String, _ grade: Grade = .incompatible) -> Rating {
            Rating(grade: grade, score: grade == .incompatible ? 0 : 12, reasons: [reason],
                   estimate: nil, benchmark: run, provisional: false)
        }
        guard model.size > 0, model.issue == nil else { return unavailable(compatibility("unsupported")) }
        if local && model.invalid { return unavailable(compatibility("corrupt")) }
        if model.adapter { return unavailable(compatibility("adapter"), .experimental) }
        // Never do allocator arithmetic with arbitrary remote byte counts.
        guard model.size <= 64 * 1_073_741_824 else { return unavailable(compatibility("limited")) }
        let memory = model.memoryPlan(installed: local, profile: device, settings: settings)
        var result: Rating
        if !local && storage <= model.size + 256_000_000 {
            result = unavailable(compatibility("storage"), .limited)
        } else if snapshot.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            result = unavailable(compatibility("hot"), .limited)
        } else {
            switch memory.route {
            case .unsupported:
                result = unavailable(memoryLabel("unsupported"), .limited)
            case .assisted:
                // A remote GGUF only qualifies for inspection. Rank it below
                // native fits until its actual tensor inventory has been checked.
                if !local || !model.verified {
                    result = Rating(grade: .experimental, score: 30, reasons: [memoryLabel("candidate")],
                                    estimate: nil, benchmark: nil, provisional: false, requiresInspection: true)
                } else if let run, run.storageMetrics?.route == .assisted,
                          run.thermal == "Serious" || run.thermal == "Critical" || run.truncated == true {
                    result = unavailable(L10n.string("common.hub.retest", table: .common), .experimental)
                } else {
                    result = Rating(grade: .compatible, score: 38, reasons: [memoryLabel("assisted")],
                                    estimate: nil, benchmark: run?.storageMetrics?.route == .assisted ? run : nil,
                                    provisional: false)
                }
            case .native:
                let estimate = RuntimeTuning.load(model).estimate(model, snapshot: snapshot)
                result = evaluate(estimate, bytes: model.size, local: local,
                                  run: run?.storageMetrics?.route == .assisted ? nil : run, provisional: false)
            }
        }
        result.memory = memory
        return result
    }

    /// Only a lower bound for a four-bit binary. Never substitute this for a download size,
    /// publish an invented file, or infer measured throughput from a repository name.
    private func preview(_ parameters: Int64?, context: Int?) -> Rating {
        guard let parameters, parameters > 1, parameters <= 10_000_000_000_000 else {
            return Rating(grade: .experimental, score: 28,
                          reasons: [L10n.string("common.hub.unknown", table: .common)],
                          estimate: nil, benchmark: nil, provisional: true)
        }
        let bytes = parameters / 2
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: bytes,
            modelTrainedContext: context ?? 8192, snapshot: snapshot)
        let settings = RuntimeTuning().resolved(plan, snapshot: snapshot, size: bytes, shape: nil)
        let kv = Int64(max(512, settings.context)) * max(49_152, bytes / 24_576)
        let extra = max(bytes / 6, Int64(clamping: snapshot.physicalMemoryBytes / 24))
        let available = snapshot.availableHeadroomBytes
        let estimate = RuntimeEstimate(fits: plan.fits && settings.context >= 512,
            context: settings.context, threads: settings.threads, batch: settings.batch,
            gpuLayers: settings.gpuLayers, maxOutput: settings.maxOutput,
            kvBytes: kv, totalBytes: bytes + extra + kv,
            availableBytes: Int64(clamping: available > 0 ? available : snapshot.physicalMemoryBytes / 2),
            reserveBytes: Int64(clamping: plan.safetyReserveBytes), quantizeKeys: false)
        return evaluate(estimate, bytes: bytes, local: false, run: nil, provisional: true)
    }

    private func evaluate(_ estimate: RuntimeEstimate, bytes: Int64, local: Bool,
                          run: LocalRun?, provisional: Bool) -> Rating {
        let usable = max(0, estimate.availableBytes - estimate.reserveBytes)
        let remaining = usable - estimate.totalBytes
        let heat = snapshot.thermalState
        let measured = run.flatMap { item -> Double? in
            guard let speed = item.speed, speed.isFinite, speed > 0 else { return nil }
            return speed
        }
        func result(_ grade: Grade, _ score: Double, _ reason: String) -> Rating {
            var details = [reason]
            if provisional { details.insert(L10n.string("common.hub.preview", table: .common), at: 0) }
            if snapshot.availableHeadroomBytes == 0 { details.append(compatibility("unknown")) }
            details.append(compatibility("estimate") + " · " + DeviceProfile.size(estimate.totalBytes))
            details.append(compatibility("kv") + " · " + DeviceProfile.size(estimate.kvBytes))
            if let measured {
                let rate = measured.formatted(.number.precision(.fractionLength(1)).locale(AppLocalePreferences.shared.formattingLocale))
                details.insert(L10n.string("common.lab.generation", table: .common) + " · " + rate + " " +
                               L10n.string("common.lab.rate", table: .common), at: grade >= .compatible ? 0 : details.count)
            }
            return Rating(grade: grade, score: min(100, max(0, score)), reasons: details,
                          estimate: estimate, benchmark: run, provisional: provisional)
        }
        if !local && storage <= bytes + 256_000_000 { return result(.limited, 16, compatibility("storage")) }
        if heat.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return result(.limited, 18, compatibility("hot")) }
        guard estimate.fits, remaining >= 0 else { return result(.limited, 20, compatibility("limited")) }
        if let run, run.thermal == "Serious" || run.thermal == "Critical" || run.truncated == true {
            return result(.experimental, 24, L10n.string("common.hub.retest", table: .common))
        }
        let headroom = Double(remaining) / Double(max(1, usable))
        let gpu = metal && estimate.gpuLayers > 0 && snapshot.gpuUtilizationRatio < 0.8
        let constrained = snapshot.lowPowerMode || heat != .nominal || snapshot.tier >= .elevated
        // Leave ample headroom for the rest of the app, including live voice workloads.
        var score = 45 + 29 * headroom + (gpu ? 6 : 0) + Double(min(processors, 8)) / 2
        if constrained { score -= 9 }
        if estimate.context < 2048 { score -= 6 }
        if let measured { score += min(12, measured * 0.6) }
        if let first = run?.seconds, first.isFinite, first > 0 { score += max(-8, 5 - first * 2) }
        if provisional { return result(.experimental, min(44, score), compatibility("unknown")) }
        if headroom < 0.08 {
            return result(.limited, min(39, score), L10n.string("common.hub.tight", table: .common))
        }
        let strong = !provisional && !constrained && snapshot.availableHeadroomBytes > 0
        let grade: Grade
        if strong, score >= 74, let measured, measured >= 8 { grade = .recommended }
        else if strong, score >= 65 { grade = .excellent }
        else { grade = .compatible }
        return result(grade, score, compatibility("fits"))
    }

    func rank(_ repositories: [HubRepository]) -> [Item] {
        // A search page can contain the same ID as a later metadata refresh.
        // Prefer the hydrated copy while keeping distinct publishers and releases.
        var unique = [String: HubRepository]()
        for repo in repositories {
            if Task.isCancelled { return [] }
            let key = repo.id.lowercased()
            if let old = unique[key], !old.variants.isEmpty && repo.variants.isEmpty { continue }
            unique[key] = repo
        }
        var items = [Item]()
        for repo in unique.values {
            if Task.isCancelled { return [] }
            let count = Self.parameters(repo)
            var best: (LocalModel, Rating, Double)?
            let variants = repo.variants
            let local = byRepository[repo.id.lowercased()]?.filter { $0.revision == repo.sha } ?? []
            for model in (variants.isEmpty ? local : variants) where !model.adapter {
                if Task.isCancelled { return [] }
                let rating = rating(model)
                // Prefer a balanced quantization when file sizes are close.
                let priority = rating.score + (model.quant == "Q4_K_M" ? 5 : 0)
                if let previous = best,
                   previous.1.grade > rating.grade || (previous.1.grade == rating.grade && previous.2 >= priority) {
                    continue
                }
                best = (model, rating, priority)
            }
            let result = best?.1 ?? preview(count, context: repo.gguf?.context_length)
            // Community signals are intentionally bounded. A popular model cannot
            // override a failed device check or become a verified recommendation.
            let downloads = log10(1 + Double(max(0, repo.downloads ?? 0)))
            let trend = log10(1 + max(0, repo.trend ?? 0))
            let age = repo.createdAt.map { snapshot.timestamp.timeIntervalSince($0) / 86_400 }
            let freshness = age.map { $0 < 0 ? 0 : max(0, 1 - $0 / 120) } ?? 0
            let provenance = best.map { $0.0.issue == nil ? 3.0 : 0.0 } ?? 0
            let community = min(5, downloads) + min(3, trend) + 2 * freshness + provenance
            let score = min(100, result.score * 0.87 + community)
            items.append(Item(repo: repo, model: best?.0, rating: result,
                              focus: Self.focus(repo, count: count, rating: result),
                              score: score, parameterCount: count))
        }
        return items.sorted { lhs, rhs in
            if lhs.rating.grade != rhs.rating.grade { return lhs.rating.grade > rhs.rating.grade }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.id < rhs.id
        }
    }

    private static func parameters(_ repo: HubRepository) -> Int64? {
        let reported = repo.parameters.flatMap { $0 > 0 ? $0 : nil }
        // Match declared size tokens only (e.g. 360M or 1.5B), never release numbers or Q4.
        let name = String(repo.id.split(separator: "/").last ?? "").lowercased()
        guard let range = name.range(of: #"(?<![a-z0-9.])[0-9]+(?:[.][0-9]+)?[bm](?![a-z0-9])"#,
                                     options: .regularExpression) else { return reported }
        let token = name[range]
        guard let size = Double(token.dropLast()), size > 0, size <= 10_000 else { return nil }
        let declared = Int64(size * (token.last == "b" ? 1_000_000_000 : 1_000_000))
        // Hub metadata can describe an auxiliary tensor file instead of the base model.
        if let reported, abs(Double(reported) / Double(max(1,declared)) - 1) > 0.35 { return nil }
        return reported ?? declared
    }

    private static func focus(_ repo: HubRepository, count: Int64?, rating: Rating) -> Set<Focus> {
        let keywords = (repo.tags + [repo.id, repo.derivation]).joined(separator: " ").lowercased()
        let interactive = ["chat", "instruct", "conversation", "assistant", "roleplay"].contains { keywords.contains($0) }
        let small = count.map { $0 <= 2_000_000_000 } ?? false
        var result = Set<Focus>()
        if small { result.insert(.lightweight) }
        if interactive {
            result.insert(.chat)
            if repo.tools || keywords.contains("roleplay") || keywords.contains("assistant") {
                result.insert(.dots)
            }
            let responsive = rating.benchmark.map { $0.seconds <= 1.5 && ($0.speed ?? 0) >= 8 }
            if rating.fits && (responsive ?? (small && !repo.reasoning)) { result.insert(.voice) }
        }
        if repo.reasoning { result.insert(.reasoning) }
        if repo.tools { result.insert(.tools) }
        if repo.vision { result.insert(.vision) }
        if repo.languages.count > 1 || keywords.contains("multilingual") { result.insert(.multilingual) }
        if ["coder", "coding", "code-generation"].contains(where: { keywords.contains($0) }) { result.insert(.coding) }
        return result
    }

    static func groups(_ items: [Item]) -> [Group] {
        var groups = [Group]()
        var indices = [String: Int]()
        var seen = Set<String>()
        for item in items where seen.insert(item.id.lowercased()).inserted {
            let family = item.repo.family.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = ["", "other", "unknown"].contains(family.lowercased())
            let key = fallback ? item.id.lowercased() : family.lowercased()
            if let index = indices[key] { groups[index].items.append(item) }
            else {
                indices[key] = groups.count
                groups.append(Group(id: key, family: fallback ? item.id : family, lead: item, items: [item]))
            }
        }
        return groups
    }
}

extension LocalModel {
    /// Only installed, content-addressed weights can validate a streaming route.
    func memoryPlan(installed: Bool, profile: DeviceProfile, settings: ExtendedMemorySettings = .current,
                    context requested: Int? = nil) -> ExtendedMemory.Assessment {
        ExtendedMemory.assess(size: size, architecture: architecture,
                              url: installed && verified && !invalid ? url : nil,
                              profile: profile, settings: settings, context: requested ?? RuntimeTuning.load(self).context)
    }

    var readyToActivate: Bool {
        let device = DeviceProfile()
        guard verified, !invalid, !adapter, issue == nil, device.thermal.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              LocalModel.installed.contains(where: { $0.digest == digest }),
              FileManager.default.fileExists(atPath: url.path),
              let report, report.machine == device.hardware, report.tokens > 0,
              ["Recommended", "Compatible"].contains(grade(device, installed: true)) else { return false }
        switch memoryPlan(installed: true, profile: device).route {
        case .native: return RuntimeTuning.load(self).estimate(self, snapshot: device.snapshot).fits
        case .assisted: return report.storageMetrics?.route == .assisted
        case .unsupported: return false
        }
    }
}
