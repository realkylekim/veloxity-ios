import Foundation
import FoundationModels
import ImageIO
import Vision

/// Sessions never cross requests. The caller explicitly supplies the permitted conversation history.
enum AppleModel {
    static var simulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
    static var available: Bool {
        guard !simulator else { return false }
        guard #available(iOS 26, *) else { return false }
        return SystemLanguageModel.default.isAvailable
    }

    static var supportsImages: Bool {
        guard #available(iOS 27, *) else { return false }
        return available
    }

    static var status: String {
        if simulator { return "Apple Intelligence is unavailable in Simulator." }

        guard #available(iOS 26, *) else { return "Requires iOS 26 or later" }
        switch SystemLanguageModel.default.availability {
        case .available: return "Ready on this device"
        case .unavailable(.deviceNotEligible): return "This device doesn’t support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in Settings."
        case .unavailable(.modelNotReady): return "Apple Intelligence is still preparing the model."
        default: return "Apple Intelligence is unavailable."
        }
    }

    struct Failure: LocalizedError {
        let key: String
        var errorDescription: String? { L10n.string(key, table: .common) }
        static let busy = Self(key: "Apple Intelligence is busy. Try again shortly.")
        static let tooLong = Self(key: "The request is too long for this device. Shorten it and try again.")
        static let language = Self(key: "Apple Intelligence doesn’t support this language.")
        static let incomplete = Self(key: "Apple Intelligence couldn’t complete this request.")
    }

    static func recent(_ turns: [String], bytes: Int) -> [String] {
        var remaining = bytes
        var kept = [String]()
        for turn in turns.reversed() {
            let size = turn.utf8.count + (kept.isEmpty ? 0 : 1)
            guard size <= remaining else { break }
            remaining -= size
            kept.append(turn)
        }
        return kept.reversed()
    }

    static func calculate(_ operation: String, _ lhs: Double, _ rhs: Double) -> Double? {
        guard lhs.isFinite, rhs.isFinite else { return nil }
        let result: Double
        switch operation {
        case "add": result = lhs + rhs
        case "subtract": result = lhs - rhs
        case "multiply": result = lhs * rhs
        case "divide" where rhs != 0: result = lhs / rhs
        default: return nil
        }
        return result.isFinite ? result : nil
    }

    typealias Card = (question: String, hint: String, answer: String)
    typealias Update = @Sendable (String) async -> Void

    static func study(instruction: String, history: [String], prompt: String) async throws -> Card {
        try Task.checkCancellation()
        guard #available(iOS 26, *), available else { throw Failure(key: status) }
        let result = try await Engine.shared.run(instruction, history, prompt, [], "study", .deterministic, { _ in })
        guard let card = result.card else { throw Failure.incomplete }
        return card
    }

    static func generate(instruction: String, history: [String], prompt: String, images: [Data],
                         mode: String, sampling: SamplingProfile? = nil, update: @escaping Update) async throws -> String {
        try Task.checkCancellation()
        guard #available(iOS 26, *), available else { throw Failure(key: status) }
        return try await Engine.shared.run(instruction, history, prompt, images, mode, sampling, update).text
    }
}

@available(iOS 26, *)
private struct Arithmetic: Tool {
    let name = "arithmetic"
    let description = "Compute a single arithmetic operation on two numbers, left operand first."
    @Generable struct Arguments {
        @Guide(.anyOf(["add", "subtract", "multiply", "divide"]))
        var operation: String
        var left: Double
        var right: Double
    }
    func call(arguments: Arguments) async throws -> String {
        try Task.checkCancellation()
        guard let result = AppleModel.calculate(arguments.operation, arguments.left, arguments.right) else {
            return "Undefined or outside the numeric range"
        }
        return String(result)
    }
}

@available(iOS 26, *)
@Generable private struct PracticeCard {
    @Guide(description: "One focused recall question without its answer.")
    var question: String
    @Guide(description: "A clue that helps the learner reason without giving away the answer.")
    var hint: String
    @Guide(description: "A concise correct answer with a short explanation.")
    var answer: String
}

@available(iOS 26, *)
@Generable private struct Digest {
    @Guide(description: "A concise summary grounded exclusively in the supplied content.")
    var summary: String
    @Guide(description: "Distinct supporting facts or decisions, ordered by importance.", .count(1...4))
    var points: [String]
}

@available(iOS 26, *)
private extension AppleModel {
    actor Engine {
        static let shared = Engine()
        private var running = false

        func run(_ instruction: String, _ history: [String], _ prompt: String, _ images: [Data],
                 _ mode: String, _ sampling: SamplingProfile?, _ update: @escaping Update) async throws -> (text: String, card: Card?) {
            var waitedMs = 0
            while running && waitedMs < 650 {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(16))
                waitedMs += 16
            }
            guard !running else { throw Failure.busy }
            running = true
            defer { running = false }
            do {
                let model = SystemLanguageModel.default
                let trimmedRule = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
                let rules = trimmedRule.isEmpty ? "Reply naturally in the user's language." : trimmedRule
                var tools: [any Tool] = mode == "chat" ? [Arithmetic()] : []
                #if !targetEnvironment(simulator)
                if #available(iOS 27, *), !images.isEmpty {
                    tools.append(OCRTool())
                    tools.append(BarcodeReaderTool())
                }
                #endif
                let input = try await prepare(model, rules, tools, history, prompt, images)
                try Task.checkCancellation()
                let session = LanguageModelSession(model: model, tools: tools, instructions: rules)
                let short = mode == "title" || mode == "completion"
                let effectiveSampling = sampling ?? SamplingProfile.resolve(
                    tier: .appleFoundation,
                    mode: mode,
                    effort: mode == "voice" ? "fast" : "auto",
                    voice: mode == "voice"
                )
                let options: GenerationOptions
                if short || effectiveSampling.greedy {
                    options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: mode == "title" ? 36 : mode == "completion" ? 24 : 512)
                } else {
                    let maxTokens = mode == "voice" ? 220 : 768
                    options = GenerationOptions(
                        samplingMode: .random(probabilityThreshold: Double(effectiveSampling.topP)),
                        temperature: Double(effectiveSampling.temperature),
                        maximumResponseTokens: maxTokens
                    )
                }
                var card: Card?
                var text = ""
                switch mode {
                case "study":
                    let item = try await session.respond(to: input, generating: PracticeCard.self, options: options).content
                    guard [item.question, item.hint, item.answer].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                        throw Failure.incomplete
                    }
                    card = (item.question, item.hint, item.answer)
                    text = "**\(L10n.string("intelligence.apple.question", table: .intelligence))**\n\(item.question)\n\n**\(L10n.string("intelligence.apple.hint", table: .intelligence))**\n\(item.hint)\n\n**\(L10n.string("intelligence.apple.answer", table: .intelligence))**\n\(item.answer)"
                case "summary":
                    let item = try await session.respond(to: input, generating: Digest.self, options: options).content
                    text = item.summary + "\n\n**" + L10n.string("intelligence.apple.key_points", table: .intelligence) + "**\n" + item.points.map { "- " + $0 }.joined(separator: "\n")
                default:
                    for try await snapshot in session.streamResponse(to: input, options: options) {
                        try Task.checkCancellation()
                        if text != snapshot.content {
                            text = snapshot.content
                            await update(text)
                        }
                    }
                }
                try Task.checkCancellation()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.incomplete }
                if mode == "summary" || mode == "study" { await update(text) }
                try Task.checkCancellation()
                return (text, card)
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                throw mapped(error)
            }
        }

        private func mapped(_ error: Error) -> Failure {
            if let failure = error as? Failure { return failure }
            if #available(iOS 27, *), let issue = error as? LanguageModelError {
                switch issue {
                case .contextSizeExceeded: return .tooLong
                case .unsupportedLanguageOrLocale: return .language
                case .rateLimited: return .busy
                default: return .incomplete
                }
            }
            if let issue = error as? LanguageModelSession.GenerationError {
                switch issue {
                case .exceededContextWindowSize: return .tooLong
                case .unsupportedLanguageOrLocale: return .language
                case .rateLimited, .concurrentRequests: return .busy
                default: break
                }
            }
            return available ? .incomplete : Failure(key: status)
        }

        private func prepare(_ model: SystemLanguageModel, _ rules: String, _ tools: [any Tool],
                             _ history: [String], _ prompt: String, _ images: [Data]) async throws -> Prompt {
            guard images.count <= 6, prompt.utf8.count + rules.utf8.count <= model.contextSize * 8 else { throw Failure.tooLong }
            let attachments = try images.map { data -> Prompt in
                try Task.checkCancellation()
                guard #available(iOS 27, *) else { throw Failure(key: "Image understanding requires iOS 27 or later.") }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                               kCGImageSourceThumbnailMaxPixelSize: 1024,
                                               kCGImageSourceCreateThumbnailWithTransform: true]
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    throw Failure(key: "This image couldn’t be read on this device.")
                }
                return Prompt(Attachment(image))
            }
            func compose(_ turns: [String]) -> Prompt {
                Prompt {
                    if !turns.isEmpty { "Prior dialogue:\n" + turns.joined(separator: "\n") + "\nCurrent request:\n" }
                    prompt
                    attachments
                }
            }
            // Reserve output and framing space. Never silently truncate the current request.
            let budget = model.contextSize - 768 - 440
            if #available(iOS 26.4, *) {
                let instructions = try await model.tokenCount(for: Instructions(rules))
                let definitions = tools.isEmpty ? 0 : try await model.tokenCount(for: tools)
                var recentTurns = recent(history, bytes: budget * 5)
                while true {
                    try Task.checkCancellation()
                    let candidate = compose(recentTurns)
                    let cost = try await model.tokenCount(for:candidate) + instructions + definitions
                    if cost <= budget {
                        #if DEBUG
                        await DotContextInspector.measured(rules,tokens:cost)
                        #endif
                        return candidate
                    }
                    guard !recentTurns.isEmpty else { throw Failure.tooLong }
                    recentTurns.removeFirst((recentTurns.count + 1) / 2)
                }
            }
            // iOS 26.0–26.3 does not expose the tokenizer.
            let remaining = budget * 2 - rules.utf8.count - prompt.utf8.count
            guard remaining >= 0 else { throw Failure.tooLong }
            return compose(recent(history, bytes: remaining))
        }
    }
}
