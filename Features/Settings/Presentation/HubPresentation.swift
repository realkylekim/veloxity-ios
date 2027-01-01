import CoreHaptics
import SwiftUI
import UIKit

// MARK: - Bespoke Core Haptics for Local Model Hub

@MainActor
enum HubHaptics {
    static func selectModel() {
        TouchFeedback.shared.playDynamicPattern(priority: 1, minimumInterval: 0.03) {
            let tap = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.76)
                ],
                relativeTime: 0
            )
            return try CHHapticPattern(events: [tap], parameterCurves: [])
        }
    }

    static func filterDetent() {
        TouchFeedback.shared.playDynamicPattern(priority: 1, minimumInterval: 0.025) {
            let click = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.34),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
                ],
                relativeTime: 0
            )
            return try CHHapticPattern(events: [click], parameterCurves: [])
        }
    }

    static func downloadStart() {
        TouchFeedback.shared.playDynamicPattern(priority: 3, minimumInterval: 0.06) {
            let launch = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.52),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.68)
                ],
                relativeTime: 0
            )
            let swell = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.32),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.36)
                ],
                relativeTime: 0.02,
                duration: 0.09
            )
            let curve = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.02, value: 0.3),
                    .init(relativeTime: 0.06, value: 1.0),
                    .init(relativeTime: 0.11, value: 0.0)
                ],
                relativeTime: 0
            )
            return try CHHapticPattern(events: [launch, swell], parameterCurves: [curve])
        }
    }

    static func downloadPause() {
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.05) {
            let a = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.44),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.55)
                ],
                relativeTime: 0
            )
            let b = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.28),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.38)
                ],
                relativeTime: 0.055
            )
            return try CHHapticPattern(events: [a, b], parameterCurves: [])
        }
    }

    static func downloadResume() {
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.05) {
            let a = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.30),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.50)
                ],
                relativeTime: 0
            )
            let b = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.56),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.78)
                ],
                relativeTime: 0.048
            )
            return try CHHapticPattern(events: [a, b], parameterCurves: [])
        }
    }

    static func installComplete() {
        TouchFeedback.shared.playDynamicPattern(priority: 4, minimumInterval: 0.08) {
            let first = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.48),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.62)
                ],
                relativeTime: 0
            )
            let second = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.74),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.82)
                ],
                relativeTime: 0.085
            )
            let settle = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.24),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25)
                ],
                relativeTime: 0.09,
                duration: 0.14
            )
            let decay = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.09, value: 1.0),
                    .init(relativeTime: 0.23, value: 0.0)
                ],
                relativeTime: 0
            )
            return try CHHapticPattern(events: [first, second, settle], parameterCurves: [decay])
        }
    }

    static func errorRecovery() {
        TouchFeedback.shared.playDynamicPattern(priority: 3, minimumInterval: 0.08) {
            let a = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.62),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.24)
                ],
                relativeTime: 0
            )
            let b = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.50),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.20)
                ],
                relativeTime: 0.09
            )
            return try CHHapticPattern(events: [a, b], parameterCurves: [])
        }
    }
}

// MARK: - Model Family Visual Identity System

enum HubModelFamily: String, CaseIterable, Identifiable, Sendable {
    case qwen = "Qwen"
    case deepseek = "DeepSeek"
    case llama = "Llama"
    case gemma = "Gemma"
    case mistral = "Mistral"
    case phi = "Phi"
    case smollm = "SmolLM"
    case granite = "Granite"
    case community = "Other"

    var id: String { rawValue }

    static func resolve(repo: String, family: String? = nil) -> Self {
        let probe = (repo + " " + (family ?? "")).lowercased()
        // Check explicit brand/distillation names BEFORE base GGUF architecture names (e.g. DeepSeek-R1-Distill-Qwen, Mistral with arch=llama).
        if probe.contains("deepseek") { return .deepseek }
        if probe.contains("mistral") || probe.contains("mixtral") || probe.contains("ministral") || probe.contains("codestral") || probe.contains("pixtral") { return .mistral }
        if probe.contains("qwen") { return .qwen }
        if probe.contains("gemma") { return .gemma }
        if probe.contains("phi-") || probe.contains("phi3") || probe.contains("phi4") || probe.contains("microsoft/phi") { return .phi }
        if probe.contains("smollm") || probe.contains("smol") { return .smollm }
        if probe.contains("granite") { return .granite }
        if probe.contains("llama") || probe.contains("meta-") { return .llama }
        return .community
    }

    var assetName: String? {
        switch self {
        case .qwen: "Model-qwen"
        case .deepseek: "Model-deepseek"
        case .llama: "Model-meta"
        case .gemma: "Model-gemma"
        case .mistral: "Model-mistral"
        case .phi: "Model-microsoft"
        case .smollm: "Model-huggingface"
        case .granite, .community: nil
        }
    }

    var creatorLabel: String {
        switch self {
        case .qwen: "Alibaba Qwen"
        case .deepseek: "DeepSeek"
        case .llama: "Meta"
        case .gemma: "Google"
        case .mistral: "Mistral AI"
        case .phi: "Microsoft"
        case .smollm: "Hugging Face"
        case .granite: "IBM"
        case .community: "Open Community"
        }
    }

    var monogram: String {
        switch self {
        case .qwen: "Q"
        case .deepseek: "DS"
        case .llama: "L"
        case .gemma: "G"
        case .mistral: "M"
        case .phi: "Φ"
        case .smollm: "S"
        case .granite: "Gr"
        case .community: "AI"
        }
    }

    /// Restrained, optically calibrated editorial palette per family (never generic neon/purple slop).
    func heroPalette(dark: Bool) -> (base: Color, deep: Color, accent: Color, ink: Color) {
        switch self {
        case .qwen:
            return dark
                ? (Color(red: 0.08, green: 0.11, blue: 0.22), Color(red: 0.04, green: 0.06, blue: 0.13), Color(red: 0.36, green: 0.49, blue: 0.96), .white)
                : (Color(red: 0.11, green: 0.16, blue: 0.33), Color(red: 0.06, green: 0.09, blue: 0.20), Color(red: 0.45, green: 0.58, blue: 0.98), .white)
        case .deepseek:
            return dark
                ? (Color(red: 0.05, green: 0.14, blue: 0.21), Color(red: 0.03, green: 0.07, blue: 0.12), Color(red: 0.24, green: 0.67, blue: 0.89), .white)
                : (Color(red: 0.07, green: 0.20, blue: 0.30), Color(red: 0.04, green: 0.11, blue: 0.18), Color(red: 0.32, green: 0.74, blue: 0.94), .white)
        case .llama:
            return dark
                ? (Color(red: 0.07, green: 0.13, blue: 0.24), Color(red: 0.04, green: 0.07, blue: 0.14), Color(red: 0.20, green: 0.55, blue: 0.98), .white)
                : (Color(red: 0.09, green: 0.18, blue: 0.34), Color(red: 0.05, green: 0.10, blue: 0.21), Color(red: 0.30, green: 0.64, blue: 1.00), .white)
        case .gemma:
            return dark
                ? (Color(red: 0.06, green: 0.17, blue: 0.17), Color(red: 0.03, green: 0.09, blue: 0.10), Color(red: 0.24, green: 0.76, blue: 0.71), .white)
                : (Color(red: 0.08, green: 0.24, blue: 0.24), Color(red: 0.04, green: 0.13, blue: 0.14), Color(red: 0.30, green: 0.82, blue: 0.76), .white)
        case .mistral:
            return dark
                ? (Color(red: 0.20, green: 0.11, blue: 0.07), Color(red: 0.10, green: 0.06, blue: 0.04), Color(red: 0.95, green: 0.55, blue: 0.24), .white)
                : (Color(red: 0.28, green: 0.15, blue: 0.09), Color(red: 0.15, green: 0.08, blue: 0.05), Color(red: 0.97, green: 0.62, blue: 0.30), .white)
        case .phi:
            return dark
                ? (Color(red: 0.10, green: 0.14, blue: 0.17), Color(red: 0.05, green: 0.07, blue: 0.09), Color(red: 0.35, green: 0.72, blue: 0.82), .white)
                : (Color(red: 0.14, green: 0.20, blue: 0.25), Color(red: 0.08, green: 0.12, blue: 0.15), Color(red: 0.42, green: 0.78, blue: 0.88), .white)
        case .smollm:
            return dark
                ? (Color(red: 0.08, green: 0.17, blue: 0.12), Color(red: 0.04, green: 0.09, blue: 0.06), Color(red: 0.34, green: 0.80, blue: 0.54), .white)
                : (Color(red: 0.10, green: 0.24, blue: 0.16), Color(red: 0.05, green: 0.14, blue: 0.09), Color(red: 0.40, green: 0.86, blue: 0.60), .white)
        case .granite:
            return dark
                ? (Color(red: 0.13, green: 0.13, blue: 0.16), Color(red: 0.07, green: 0.07, blue: 0.09), Color(red: 0.56, green: 0.63, blue: 0.76), .white)
                : (Color(red: 0.18, green: 0.19, blue: 0.23), Color(red: 0.10, green: 0.11, blue: 0.14), Color(red: 0.64, green: 0.71, blue: 0.84), .white)
        case .community:
            return dark
                ? (Color(red: 0.13, green: 0.13, blue: 0.15), Color(red: 0.07, green: 0.07, blue: 0.08), Color(red: 0.66, green: 0.69, blue: 0.76), .white)
                : (Color(red: 0.18, green: 0.19, blue: 0.21), Color(red: 0.10, green: 0.11, blue: 0.13), Color(red: 0.72, green: 0.76, blue: 0.82), .white)
        }
    }

    var iconAccent: Color {
        heroPalette(dark: true).accent
    }
}

// MARK: - Capability Classification

enum HubCapability: String, CaseIterable, Identifiable, Sendable {
    case reasoningCoding
    case multimodal
    case imageGeneration
    case speechAudio
    case embedding
    case lightweight
    case voiceDots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reasoningCoding:
            return L10n.string("common.hub.reasoning", table: .common) + " & " + L10n.string("common.hub.coding", table: .common)
        case .multimodal:
            return L10n.string("common.hub.vision", table: .common)
        case .imageGeneration:
            return L10n.string("common.hub.images", table: .common)
        case .speechAudio:
            return L10n.string("common.hub.audio", table: .common)
        case .embedding:
            return L10n.string("common.hub.embeddings", table: .common)
        case .lightweight:
            return L10n.string("common.hub.lightweight", table: .common)
        case .voiceDots:
            return L10n.string("Dots", table: .common) + " & " + L10n.string("Voice", table: .common)
        }
    }

    var shortLabel: String {
        switch self {
        case .reasoningCoding: L10n.string("common.hub.reasoning", table: .common)
        case .multimodal: L10n.string("common.hub.vision", table: .common)
        case .imageGeneration: L10n.string("common.hub.images", table: .common)
        case .speechAudio: L10n.string("common.hub.audio", table: .common)
        case .embedding: L10n.string("common.hub.embeddings", table: .common)
        case .lightweight: L10n.string("common.hub.lightweight", table: .common)
        case .voiceDots: L10n.string("Voice", table: .common)
        }
    }

    var symbol: String {
        switch self {
        case .reasoningCoding: "sparkles.rectangle.stack"
        case .multimodal: "eye"
        case .imageGeneration: "wand.and.stars"
        case .speechAudio: "waveform"
        case .embedding: "point.3.connected.trianglepath.dotted"
        case .lightweight: "bolt.horizontal"
        case .voiceDots: "bubble.left.and.text.bubble.right"
        }
    }

    func matches(_ item: HubRanking.Item) -> Bool {
        let tags = item.repo.tags.map { $0.lowercased() }
        let joined = (tags + [item.repo.id.lowercased()]).joined(separator: " ")
        switch self {
        case .reasoningCoding:
            return item.focus.contains(.reasoning) || item.focus.contains(.coding) || item.repo.reasoning
        case .multimodal:
            return item.repo.vision || item.focus.contains(.vision)
        case .imageGeneration:
            return tags.contains { $0.contains("text-to-image") || $0.contains("image-generation") || $0.contains("diffusion") }
                || joined.contains("flux") || joined.contains("sdxl")
        case .speechAudio:
            return tags.contains { $0.contains("audio") || $0.contains("speech") || $0.contains("asr") || $0.contains("tts") }
                || joined.contains("whisper") || joined.contains("kokoro")
        case .embedding:
            return tags.contains { $0.contains("feature-extraction") || $0.contains("sentence-similarity") || $0.contains("embedding") }
                || joined.contains("embed") || joined.contains("bge-") || joined.contains("nomic-embed")
        case .lightweight:
            return item.focus.contains(.lightweight) || (item.parameterCount ?? Int64.max) <= 2_500_000_000
        case .voiceDots:
            return item.focus.contains(.voice) || item.focus.contains(.dots)
        }
    }
}

// MARK: - Unified Model Presentation Layer

struct HubModelPresentation: Identifiable, Sendable {
    let id: String
    let repoID: String
    let displayName: String
    let parameterTag: String?
    let developer: String
    let baseModelName: String?
    let derivationLabel: String?
    let family: HubModelFamily
    let purposeSummary: String
    let capabilityBadges: [String]
    let downloadSizeLabel: String?
    let fitLabel: String
    let fitReason: String
    let isVerifiedFit: Bool
    let isMeasured: Bool
    let measuredSpeedLabel: String?
    let contextLabel: String?
    let licenseLabel: String?

    static func present(_ item: HubRanking.Item) -> Self {
        let repo = item.repo
        let family = HubModelFamily.resolve(repo: repo.id, family: repo.family)
        let normalized = normalizeName(repoID: repo.id)
        let paramTag = formatParameters(item.parameterCount) ?? normalized.sizeToken
        let derivation: String? = ["Other", "Base"].contains(repo.derivation) ? nil : repo.derivation
        let baseName = repo.cardData?.base_model.first.map { normalizeName(repoID: $0).title }

        var badges = [String]()
        if repo.vision { badges.append(L10n.string("common.hub.vision", table: .common)) }
        if repo.reasoning { badges.append(L10n.string("common.hub.reasoning", table: .common)) }
        if item.focus.contains(.coding) { badges.append(L10n.string("common.hub.coding", table: .common)) }
        if repo.tools { badges.append(L10n.string("Tools", table: .common)) }
        if item.focus.contains(.lightweight) { badges.append(L10n.string("common.hub.lightweight", table: .common)) }
        if item.focus.contains(.multilingual) { badges.append(L10n.string("common.hub.multilingual", table: .common)) }

        let purpose = buildPurposeSummary(item: item, family: family, paramTag: paramTag)
        let sizeLabel = item.model.map { DeviceProfile.size($0.size) }

        let measuredSpeed: String? = item.rating.benchmark.flatMap { run in
            guard let speed = run.speed, speed.isFinite, speed > 0 else { return nil }
            let formatted = speed.formatted(.number.precision(.fractionLength(1)).locale(AppLocalePreferences.shared.formattingLocale))
            return "\(formatted) \(L10n.string("common.lab.rate", table: .common))"
        }

        let isMeasured = measuredSpeed != nil
        let isVerifiedFit = item.runnable
        let fitLabel: String
        if !repo.mayRun {
            fitLabel = HubRanking.Grade.incompatible.label
        } else if item.rating.provisional {
            fitLabel = L10n.string("common.hub.unknown", table: .common)
        } else if item.rating.memory?.route == .assisted && item.rating.fits {
            fitLabel = item.rating.summary
        } else if isMeasured {
            fitLabel = item.rating.grade.label
        } else if item.rating.fits {
            fitLabel = item.rating.grade >= .excellent ? HubRanking.Grade.excellent.label : HubRanking.Grade.compatible.label
        } else {
            fitLabel = item.rating.grade.label
        }

        let fitReason = buildFitReason(item: item, measuredSpeed: measuredSpeed)
        let contextLabel = (item.model?.context ?? repo.gguf?.context_length).map { formatContext($0) }
        let license = repo.cardData?.license ?? item.model?.license
        let cleanLicense = (license == nil || license == "unknown") ? nil : license

        return Self(
            id: repo.id,
            repoID: repo.id,
            displayName: normalized.title,
            parameterTag: paramTag,
            developer: repo.author,
            baseModelName: baseName == normalized.title ? nil : baseName,
            derivationLabel: derivation,
            family: family,
            purposeSummary: purpose,
            capabilityBadges: Array(badges.prefix(3)),
            downloadSizeLabel: sizeLabel,
            fitLabel: fitLabel,
            fitReason: fitReason,
            isVerifiedFit: isVerifiedFit,
            isMeasured: isMeasured,
            measuredSpeedLabel: measuredSpeed,
            contextLabel: contextLabel,
            licenseLabel: cleanLicense
        )
    }

    static func present(_ model: LocalModel) -> (title: String, developer: String, family: HubModelFamily, quantDescription: String) {
        let normalized = normalizeName(repoID: model.repo)
        let developer = model.origin.map { words($0.hasPrefix("magnet") ? "From a magnet link" : $0 == "starmesh" ? "From StarMesh" : "From a file") } ?? String(model.repo.prefix(while: { $0 != "/" }))
        let family = HubModelFamily.resolve(repo: model.repo)
        return (normalized.title, developer, family, quantizationSummary(model.quant))
    }

    static func normalizeName(repoID: String) -> (title: String, sizeToken: String?) {
        let raw = String(repoID.split(separator: "/").last ?? Substring(repoID))
        var clean = raw
            .replacingOccurrences(of: #"(?i)[-_](?:GGUF|MLX|EXL2|AWQ|GPTQ|HF|IT-GGUF)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)[-_](?:Q[0-9][A-Z0-9_]*|IQ[0-9][A-Z0-9_]*|BF16|F16|F32)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip trailing noisy fine-tune author tags if title is excessively long
        if clean.count > 44 {
            let tokens = clean.split(separator: " ")
            clean = tokens.prefix(5).joined(separator: " ")
        }

        var sizeToken: String?
        if let range = clean.range(of: #"(?i)\b\d+(?:\.\d+)?[bm]\b"#, options: .regularExpression) {
            sizeToken = String(clean[range]).uppercased()
        }
        return (clean.isEmpty ? raw : clean, sizeToken)
    }

    static func quantizationSummary(_ quant: String) -> String {
        let upper = quant.uppercased()
        if upper == "Q4_K_M" || upper == "IQ4_XS" || upper == "IQ4_NL" {
            return "Balanced quality & memory"
        }
        if upper.hasPrefix("Q2") || upper.hasPrefix("Q3") {
            return "Smallest download & RAM"
        }
        if upper.hasPrefix("Q5") || upper.hasPrefix("Q6") {
            return "Higher accuracy, larger RAM"
        }
        if upper.hasPrefix("Q8") || upper == "F16" || upper == "BF16" || upper == "F32" {
            return "Near-lossless fidelity"
        }
        return "Standard quantized weights"
    }

    static func formatParameters(_ count: Int64?) -> String? {
        guard let count, count > 0 else { return nil }
        if count >= 1_000_000_000 {
            let b = Double(count) / 1_000_000_000
            return b >= 10 ? "\(Int(b.rounded()))B" : String(format: "%.1fB", b).replacingOccurrences(of: ".0B", with: "B")
        }
        let m = Double(count) / 1_000_000
        return "\(Int(m.rounded()))M"
    }

    static func formatContext(_ length: Int) -> String {
        if length >= 1024 {
            let k = length / 1024
            return "\(k)K"
        }
        return "\(length)"
    }

    private static func buildPurposeSummary(item: HubRanking.Item, family: HubModelFamily, paramTag: String?) -> String {
        let repo = item.repo
        if repo.vision && repo.reasoning {
            return "Visual understanding and step-by-step reasoning directly on device."
        }
        if repo.vision {
            return "Multimodal model for reading images, screenshots, and everyday chat."
        }
        if repo.reasoning && item.focus.contains(.coding) {
            return "Structured problem solving, code analysis, and multi-step reasoning."
        }
        if repo.reasoning {
            return "Deliberate multi-step reasoning for complex questions and planning."
        }
        if item.focus.contains(.coding) {
            return "Code generation, debugging, and technical explanation offline."
        }
        if item.focus.contains(.voice) || item.focus.contains(.lightweight) {
            return "Fast, low-latency responses tuned for everyday chat and voice calls."
        }
        if repo.tools {
            return "Conversational intelligence with structured tool use and Dot workflows."
        }
        if item.focus.contains(.multilingual) {
            return "General-purpose multilingual conversation running privately on device."
        }
        if let paramTag {
            return "\(paramTag) \(family == .community ? "local" : family.rawValue) language model for private offline dialogue."
        }
        return "Private on-device language model ready for offline conversation."
    }

    private static func buildFitReason(item: HubRanking.Item, measuredSpeed: String?) -> String {
        if let measuredSpeed {
            return "Measured \(measuredSpeed) on this \(UIDevice.current.localizedModel)"
        }
        if !item.repo.mayRun {
            return item.rating.summary
        }
        if item.rating.provisional {
            return "Open to inspect verified file sizes"
        }
        if item.rating.memory?.route == .assisted && item.rating.fits { return memoryLabel("slower") }
        if let estimate = item.rating.estimate, item.rating.fits {
            return "Est. \(DeviceProfile.size(estimate.totalBytes)) RAM · Fits this \(UIDevice.current.localizedModel)"
        }
        return item.rating.summary
    }
}

// MARK: - Optically Aligned Model Icon

struct HubBrandIcon: View {
    let family: HubModelFamily
    var size: CGFloat = 46
    var cornerRadius: CGFloat? = nil

    var body: some View {
        // The maker's own mark, unframed.
        Group {
            if let asset = family.assetName, let uiImage = UIImage(named: asset) {
                Image(uiImage: uiImage).resizable().scaledToFit().padding(size * 0.06)
            } else {
                Text(family.monogram)
                    .font(.face(size: size * 0.5, weight: .regular, design: .serif))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Formatting & Native Liquid Glass Primitives

enum HubFormat {
    /// Whole integer percentage string (`0%`...`100%`) — never displays decimal digits.
    static func integerPercent(_ progress: Double) -> String {
        let clamped = min(1, max(0, progress.isFinite ? progress : 0))
        return "\(Int((clamped * 100).rounded(.down)))%"
    }
}

private struct HubGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool
    let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // A sheet of the side column on the page. No glass, no shadow.
        content.background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(uiColor: TideTheme.column.color))
                .overlay { if let tint { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(tint.opacity(0.35)) } }
        )
    }
}

private struct HubGlassCapsuleModifier: ViewModifier {
    let interactive: Bool
    let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        if #available(iOS 26, *), !opaque {
            switch (interactive, tint) {
            case (true, let color?):
                content.glassEffect(.regular.tint(color).interactive(), in: shape)
            case (true, nil):
                content.glassEffect(.regular.interactive(), in: shape)
            case (false, let color?):
                content.glassEffect(.regular.tint(color), in: shape)
            case (false, nil):
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content
                .background(
                    shape.fill(tint?.opacity(scheme == .dark ? 0.26 : 0.16)
                               ?? Color.primary.opacity(scheme == .dark ? 0.12 : 0.07))
                )
        }
    }
}

extension View {
    func hubGlassCard(cornerRadius: CGFloat = 20, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(HubGlassSurfaceModifier(cornerRadius: cornerRadius, interactive: interactive, tint: tint))
    }

    func hubGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(HubGlassCapsuleModifier(interactive: interactive, tint: tint))
    }
}

// MARK: - Custom Liquid Glass Fluid Progress Bar

/// Sculptural Apple Liquid Glass progress bar with refractive fluid meniscus and spring motion.
struct HubLiquidGlassProgressBar: View {
    let progress: Double
    var tint: Color = .hubAccent
    var height: CGFloat = 12
    var active: Bool = true
    var indeterminate: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    @State private var shimmerPhase: CGFloat = -0.45

    private var clamped: Double {
        indeterminate ? 1.0 : min(1, max(0, progress.isFinite ? progress : 0))
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let fillW = clamped > 0 ? max(height, w * CGFloat(clamped)) : 0

            ZStack(alignment: .leading) {
                // Outer refractive glass chamber
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.04))

                if fillW > 0 {
                    // Luminous refractive fluid column
                    ZStack(alignment: .trailing) {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        tint.opacity(scheme == .dark ? 0.62 : 0.72),
                                        tint.opacity(scheme == .dark ? 0.94 : 0.96)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            // Specular top highlight along the glass fluid
                            .overlay(alignment: .top) {
                                Capsule(style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(scheme == .dark ? 0.36 : 0.48), .clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(height: max(3, height * 0.42))
                                    .padding(.horizontal, 3)
                                    .padding(.top, 1.5)
                            }
                            // Subtle flowing specular sweep while actively downloading
                            .overlay {
                                if active && !reduced {
                                    LinearGradient(
                                        colors: [.clear, Color.white.opacity(0.32), .clear],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .frame(width: max(36, fillW * 0.38))
                                    .offset(x: shimmerPhase * w)
                                }
                            }
                            .clipShape(Capsule(style: .continuous))

                        // Refractive leading meniscus rim
                        if active && clamped > 0.02 && clamped < 0.99 {
                            Circle()
                                .fill(Color.white.opacity(0.65))
                                .frame(width: max(4, height * 0.45), height: max(4, height * 0.45))
                                .blur(radius: 1.5)
                                .padding(.trailing, max(2, height * 0.2))
                        }
                    }
                    .frame(width: fillW, height: max(4, height - 2))
                    .padding(.leading, 1)
                    .animation(reduced ? nil : .spring(response: 0.36, dampingFraction: 0.88), value: clamped)
                }
            }
            .clipShape(Capsule(style: .continuous))
            .hubGlassCapsule(interactive: false)
        }
        .frame(height: height)
        .flipsForRightToLeftLayoutDirection(true)
        .onAppear {
            guard active && !reduced else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false)) {
                shimmerPhase = 1.15
            }
        }
    }
}

// MARK: - In-Place Morphing Liquid Glass Download Button (Zero Row Height Jump)

/// Morphs seamlessly in place from Download → Live Liquid Glass Progress Pill → Pause/Resume/Cancel → Verifying → Ready.
/// Driven strictly by `HubStore` + `ModelTransfers.shared` (Single Source of Truth). Always displays whole integer percentages.
struct HubMorphDownloadButton: View {
    let model: LocalModel
    let store: HubStore
    var prominent: Bool = false
    let onManage: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    private var state: HubStore.ModelTransferState {
        store.transferState(for: model)
    }

    private var pillHeight: CGFloat { prominent ? 46 : 34 }

    var body: some View {
        let current = state
        let morph = reduced ? nil : Animation.spring(response: 0.38, dampingFraction: 0.84)
        let onAccent = Color.hubAccentForeground(for: scheme)

        GlassEffectContainer(spacing: 8) {
            Group {
                switch current {
                case .idle:
                    Button {
                        if !store.isDebugFixtureMode, ["Incompatible", "Limited"].contains(model.grade(DeviceProfile(), installed: false)) {
                            onManage()
                            return
                        }
                        HubHaptics.downloadStart()
                        store.startOrQueueDownload(model)
                    } label: {
                        HStack(spacing: prominent ? 8 : 5) {
                            Image(icon: "arrow.down")
                                .font(.face(size: prominent ? 14 : 12, weight: .bold))
                            Text(prominent
                                 ? "\(L10n.string("Download", table: .common)) · \(DeviceProfile.size(model.size))"
                                 : L10n.string("Download", table: .common))
                                .font(.face(size: prominent ? 15 : 13, weight: .semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .foregroundStyle(prominent ? onAccent : Color.primary)
                        .padding(.horizontal, prominent ? 22 : 14)
                        .frame(minWidth: prominent ? 180 : 94)
                        .frame(height: pillHeight)
                        .hubGlassCapsule(interactive: true, tint: prominent ? Color.hubAccent : nil)
                    }
                    .buttonStyle(.plain)

                case .queued(let position):
                    HStack(spacing: 6) {
                        Image(icon: "clock")
                            .font(.face(size: 11, weight: .semibold))
                        Text("#\(position)")
                            .font(.face(size: 12, weight: .semibold))
                            .monospacedDigit()
                        Button {
                            HubHaptics.downloadPause()
                            store.removeFromQueue(model)
                        } label: {
                            Image(icon: "xmark")
                                .font(.face(size: 10, weight: .bold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("Cancel", table: .common))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .frame(height: pillHeight)
                    .hubGlassCapsule(interactive: true)

                case .downloading(let progress, let canPause):
                    let clamped = min(1, max(0.02, progress))
                    let pct = HubFormat.integerPercent(progress)
                    HStack(spacing: 8) {
                        Button {
                            guard canPause else { return }
                            HubHaptics.downloadPause()
                            store.pauseActiveDownload()
                        } label: {
                            ZStack(alignment: .leading) {
                                GeometryReader { geo in
                                    let fillW = max(pillHeight, geo.size.width * CGFloat(clamped))
                                    Capsule(style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [
                                                    Color.hubAccent.opacity(scheme == .dark ? 0.26 : 0.20),
                                                    Color.hubAccent.opacity(scheme == .dark ? 0.44 : 0.34)
                                                ],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .overlay(alignment: .top) {
                                            Capsule(style: .continuous)
                                                .fill(Color.white.opacity(scheme == .dark ? 0.16 : 0.28))
                                                .frame(height: pillHeight * 0.38)
                                                .padding(.horizontal, 6)
                                                .padding(.top, 2)
                                        }
                                        .frame(width: fillW)
                                        .animation(reduced ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: clamped)
                                }

                                HStack(spacing: 6) {
                                    Image(icon: canPause ? "pause.fill" : "arrow.down")
                                        .font(.face(size: prominent ? 12 : 10, weight: .bold))
                                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                                    Text(pct)
                                        .font(.face(size: prominent ? 15 : 13, weight: .semibold))
                                        .monospacedDigit()
                                        .contentTransition(reduced ? .identity : .numericText())
                                    if prominent {
                                        if let rate = store.transfer.rate, rate > 0 {
                                            Text("· \(DeviceProfile.size(Int64(rate)))/s")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .foregroundStyle(Color.primary)
                                .padding(.horizontal, prominent ? 18 : 13)
                            }
                            .frame(minWidth: prominent ? 196 : 98, maxWidth: prominent ? 280 : 118)
                            .frame(height: pillHeight)
                            .clipShape(Capsule(style: .continuous))
                            .hubGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canPause)
                        .accessibilityLabel("\(L10n.string("Pause", table: .common)) \(pct)")

                        if prominent {
                            Button {
                                HubHaptics.errorRecovery()
                                store.cancelActiveDownload()
                            } label: {
                                Image(icon: "xmark")
                                    .font(.face(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: pillHeight, height: pillHeight)
                                    .hubGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.string("Cancel transfer", table: .common))
                        }
                    }

                case .paused(let progress, let failed):
                    let pct = HubFormat.integerPercent(progress)
                    let pillTint: Color = failed ? .orange : .hubAccent
                    HStack(spacing: 8) {
                        Button {
                            HubHaptics.downloadResume()
                            store.startOrQueueDownload(model)
                        } label: {
                            HStack(spacing: 6) {
                                Image(icon: failed ? "arrow.clockwise" : "play.fill")
                                    .font(.face(size: prominent ? 12 : 10, weight: .bold))
                                Text(failed
                                     ? L10n.string("Retry", table: .common)
                                     : (prominent ? "\(L10n.string("Resume", table: .common)) · \(pct)" : pct))
                                    .font(.face(size: prominent ? 14 : 12, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(failed ? Color.orange : Color.primary)
                            .padding(.horizontal, prominent ? 18 : 12)
                            .frame(height: pillHeight)
                            .hubGlassCapsule(interactive: true, tint: pillTint.opacity(0.28))
                        }
                        .buttonStyle(.plain)

                        Button {
                            HubHaptics.errorRecovery()
                            store.cancelActiveDownload()
                        } label: {
                            Image(icon: "xmark")
                                .font(.face(size: prominent ? 12 : 10, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: pillHeight, height: pillHeight)
                                .hubGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("Cancel transfer", table: .common))
                    }

                case .verifying:
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text(prominent ? L10n.string("Verifying SHA-256…", table: .common) : L10n.string("hub.action.verify", table: .settings))
                            .font(.face(size: prominent ? 14 : 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, prominent ? 18 : 13)
                    .frame(height: pillHeight)
                    .hubGlassCapsule(interactive: false)

                case .installed(let isActive):
                    Button {
                        HubHaptics.selectModel()
                        onManage()
                    } label: {
                        HStack(spacing: 6) {
                            Image(icon: isActive ? "checkmark.circle.fill" : "slider.horizontal.3")
                                .font(.face(size: prominent ? 14 : 12, weight: .semibold))
                            Text(isActive
                                 ? L10n.string("studio.active", table: .settings)
                                 : L10n.string("intelligence.hub.manage", table: .intelligence))
                                .font(.face(size: prominent ? 15 : 13, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? Color.green : Color.primary)
                        .padding(.horizontal, prominent ? 20 : 14)
                        .frame(minWidth: prominent ? 140 : 92)
                        .frame(height: pillHeight)
                        .hubGlassCapsule(interactive: true, tint: isActive ? Color.green.opacity(0.28) : nil)
                    }
                    .buttonStyle(.plain)
                }
            }
            .animation(morph, value: current)
        }
    }
}

// MARK: - Art-Directed Empty / Offline / Error State

struct HubEmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var accent: Color = .hubAccent
    var actionTitle: String? = nil
    var actionSymbol: String? = nil
    var action: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    private var sketch: InkSketch.Kind {
        switch symbol {
        case "arrow.down.circle": .download
        case "arrow.triangle.2.circlepath", "checkmark.seal.fill": .updates
        case "magnifyingglass": .search
        case "wifi.exclamationmark": .plug
        default: .models
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            InkDrawing(kind: sketch, side: 112)

            VStack(spacing: 8) {
                Text(title)
                    .font(.hubSerif(24, .title2))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 320)
            }

            if let actionTitle, let action {
                VStack(spacing: 10) {
                    Button {
                        HubHaptics.selectModel()
                        action()
                    } label: {
                        Text(actionTitle)
                            .font(.face(.subheadline,.medium))
                            .foregroundStyle(Color(uiColor: TideTheme.paper.color))
                            .padding(.horizontal, 20)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(Color(uiColor: TideTheme.ink.color)))
                    }
                    .buttonStyle(.plain)

                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle) {
                            HubHaptics.filterDetent()
                            secondaryAction()
                        }
                        .font(.face(.subheadline,.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 38)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Apple Storage Management–Style Capacity Overview

struct HubStorageSnapshot: Sendable, Equatable {
    let weights: Int64
    let adapters: Int64
    let voices: Int64
    let staging: Int64
    let cache: Int64
    let deviceFree: Int64

    var hubTotal: Int64 { weights + adapters + voices + staging + cache }

    nonisolated static func scan(_ models: [LocalModel], root: URL, cache: URL, deviceFree: Int64) -> Self {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        func bytes(_ url: URL) -> Int64 {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { return 0 }
            return Int64(values.fileSize ?? 0)
        }
        func contents(_ directory: URL?) -> Int64 {
            guard let directory,
                  let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else { return 0 }
            var total: Int64 = 0
            for case let url as URL in files { total += bytes(url) }
            return total
        }
        var weights: Int64 = 0
        var adapters: Int64 = 0
        let vision = Set(models.filter(\.adapter).map { $0.digest + ".gguf" })
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
        for url in files where url.pathExtension == "gguf" {
            if vision.contains(url.lastPathComponent) { adapters += bytes(url) }
            else { weights += bytes(url) }
        }
        // Fallback to registered model sizes if files are mocked in DEBUG fixture previews
        let registeredWeights = models.filter { !$0.adapter }.reduce(Int64(0)) { $0 + $1.size }
        let registeredAdapters = models.filter(\.adapter).reduce(Int64(0)) { $0 + $1.size }
        if weights == 0 && registeredWeights > 0 { weights = registeredWeights }
        if adapters == 0 && registeredAdapters > 0 { adapters = registeredAdapters }
        return Self(
            weights: weights,
            adapters: adapters,
            voices: contents(ModelFiles.shared.root),
            staging: contents(root.appendingPathComponent("torrent")) + bytes(root.appendingPathComponent("verifying")) + bytes(root.appendingPathComponent("resume")),
            cache: contents(cache),
            deviceFree: deviceFree
        )
    }
}

/// The track describes the files managed by the hub. Free space is a
/// separate reading, since the rest of the device also contains other apps.
struct HubStorageBarView: View {
    let snapshot: HubStorageSnapshot
    var expandedByDefault = false
    var onClearCache: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var details: Bool?

    private var expanded: Bool { details ?? expandedByDefault }
    private var segments: [(label: String, bytes: Int64, color: Color)] {
        [
            (L10n.string("intelligence.hub.gguf", table: .intelligence), snapshot.weights, Color.hubAccent),
            (L10n.string("common.local.vision", table: .common), snapshot.adapters, Color.teal),
            (L10n.string("intelligence.hub.voice", table: .intelligence), snapshot.voices, Color.indigo),
            (L10n.string("intelligence.hub.staging", table: .intelligence), snapshot.staging, Color.orange),
            (L10n.string("intelligence.hub.cache", table: .intelligence), snapshot.cache, Color.secondary)
        ].filter { $0.bytes > 0 }
    }

    var body: some View {
        let files = segments
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        VStack(alignment: .leading, spacing: 12) {
            Button {
                HubHaptics.filterDetent()
                withAnimation(reduced ? nil : .smooth(duration: 0.23)) { details = !expanded }
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    layout {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(L10n.string("Storage", table: .common)).font(.face(.subheadline, .medium))
                                if !files.isEmpty {
                                    Image(icon: "chevron.down").font(.face(.caption, .semibold))
                                        .rotationEffect(.degrees(expanded ? 180 : 0))
                                }
                            }.foregroundStyle(.secondary)
                            Text(DeviceProfile.size(snapshot.hubTotal))
                                .font(.hubSerif(27, .title2)).monospacedDigit()
                        }.fixedSize(horizontal: false, vertical: true)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 2) }
                        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 5) {
                            Text(L10n.string("settings.model_hub.available", table: .settings))
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(DeviceProfile.size(snapshot.deviceFree)).font(.face(.headline, .medium)).monospacedDigit()
                        }
                    }
                    // Draw each category in proportion to the bytes it occupies.
                    GeometryReader { bounds in
                        HStack(spacing: 0) {
                            ForEach(files.indices, id: \.self) { i in
                                let ratio = CGFloat(files[i].bytes) / CGFloat(max(1, snapshot.hubTotal))
                                Rectangle().fill(files[i].color).frame(width: bounds.size.width * ratio)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.primary.opacity(0.09))
                        .mask {
                            Canvas { context, size in
                                let count = max(1, Int(size.width / 5))
                                let step = size.width / CGFloat(count)
                                for i in 0..<count {
                                    let rect = CGRect(x: CGFloat(i) * step, y: 0, width: max(1, step - 1.5), height: size.height)
                                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.black))
                                }
                            }
                        }
                    }
                    .frame(height: 24)
                    .accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(files.isEmpty)
            .accessibilityIdentifier("hub.storage")
            if expanded {
                ForEach(files.indices, id: \.self) { i in
                    HStack(spacing: 9) {
                        RoundedRectangle(cornerRadius: 1.5).fill(files[i].color).frame(width: 4, height: 14)
                        Text(files[i].label).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(DeviceProfile.size(files[i].bytes)).fontWeight(.medium).monospacedDigit()
                    }.font(.footnote).accessibilityElement(children: .combine)
                }
                if let onClearCache, snapshot.cache > 0 {
                    Button {
                        HubHaptics.filterDetent()
                        onClearCache()
                    } label: {
                        Label(L10n.string("intelligence.hub.clear", table: .intelligence), icon: "trash")
                            .font(.face(.subheadline, .medium)).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("hub.storage.clear")
                }
            }
        }
    }
}
