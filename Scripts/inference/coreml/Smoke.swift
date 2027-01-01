// Run only through smoke.sh with an isolated home directory.
import CoreML
import Foundation

@main struct Smoke {
    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        let appSupport = URL.applicationSupportDirectory.resolvingSymlinksInPath()
        guard let home = env["CFFIXED_USER_HOME"], URL(fileURLWithPath: home).lastPathComponent.hasPrefix("vx-coreml-"),
              appSupport.path.hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path + "/"),
              CommandLine.arguments.count == 4 else { throw CocoaError(.fileWriteNoPermission) }
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let digest = CommandLine.arguments[2]
        let units: [String:MLComputeUnits] = ["cpu":.cpuOnly, "all":.all, "ane":.cpuAndNeuralEngine, "gpu":.cpuAndGPU]
        let item = try await CoreMLArtifact.install(from: path, for: digest)
        guard let request = units[CommandLine.arguments[3]] else { throw CoreMLDecoderError.invalidPackage }
        if env["VX_SKIP_PLAN"] == nil {
            let report = env["VX_COREML_PLAN_JSON"].map { URL(fileURLWithPath: $0) }
            _ = try await CoreMLDecoder.inspect(item, units: request, report: report)
        }
        let decoder = try await CoreMLDecoder.load(item, units: request)
        precondition(item.compiled && CoreMLArtifact.installed(for: digest)?.id == item.id)
        print("planned operations", decoder.planned ?? "unverified", "requested", CommandLine.arguments[3])
        // SmolLM2-135M-Instruct, one ChatML request about France.
        let prompt: [Int32] = [1,4093,198,1780,314,260,3575,282,4649,47,2,198,1,520,9531,198]
        var scores = try await decoder.decode(prompt, position: 0, logits: true)
        let original = scores
        let borrowed = try decoder.withLogits { $0.elementsEqual(original) }
        precondition(borrowed)
        var generated = [Int32]()
        for _ in 0..<12 {
            let token = Int32(scores.indices.max { scores[$0] < scores[$1] }!)
            generated.append(token)
            scores = try await decoder.decode([token], position: decoder.position, logits: true)
        }
        print("greedy IDs", generated)
        precondition(generated.prefix(6) == [504,3575,282,4649,314,7042])
        try decoder.rewind(to: 8)
        try await decoder.advance(prompt[8...], position: 8, logits: true)
        let replay = try decoder.withLogits { Array($0) }
        let maxError = zip(original, replay).map { abs($0 - $1) }.max()!
        print("rewind max error", maxError)
        precondition(maxError < 1 && replay.indices.max { replay[$0] < replay[$1] } == 504)
        decoder.reset()
        let reset = try await decoder.decode(prompt, position: 0, logits: true)
        let resetError = zip(original, reset).map { abs($0 - $1) }.max()!
        print("reset max error", resetError)
        precondition(resetError < 0.001)
        do {
            _ = try await decoder.decode(prompt, position: 0, logits: true)
            preconditionFailure("stale write accepted")
        } catch CoreMLDecoderError.invalidPosition {}
        let cancelled = Task {
            try await decoder.decode([504], position: prompt.count, logits: true)
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("cancelled prediction accepted")
        } catch is CancellationError {}
        decoder.reset()
        if request == .cpuOnly {
            let long = Array(repeating: Int32(504), count: item.context - 1)
            _ = try await decoder.decode(long, position: 0, logits: false)
            let last = try await decoder.decode([504], position: long.count, logits: true)
            precondition(last.count == item.vocabSize && last.allSatisfy { $0.isFinite })
            print("full context", decoder.position)
            try decoder.rewind(to: 0)
            let replay = try await decoder.decode(prompt, position: 0, logits: true)
            precondition(zip(original, replay).allSatisfy { abs($0 - $1) < 0.001 })
        }
        do {
            _ = try await CoreMLArtifact.download(from: URL(string: "http://example.invalid")!,
                                                  manifestSHA256: item.id, for: digest)
            preconditionFailure("cleartext accepted")
        } catch CoreMLDecoderError.invalidPackage {}
        do {
            _ = try await CoreMLArtifact.install(from: path, for: String(repeating: "0", count: 64))
            preconditionFailure("incompatible tokenizer accepted")
        } catch CoreMLDecoderError.invalidPackage {}
        if request == .cpuOnly {
            // Re-encode only the local manifest to create a distinct immutable
            // version of the same graph and exercise rollback without downloading.
            let replacement = appSupport.appending(path: "replacement")
            try FileManager.default.copyItem(at: path, to: replacement)
            let manifest = replacement.appending(path: "manifest.json")
            var data = try Data(contentsOf: manifest)
            data.append(10)
            try data.write(to: manifest, options: .atomic)
            let next = try await CoreMLArtifact.install(from: replacement, for: digest)
            precondition(next.id != item.id && next.hasPrevious)
            try CoreMLArtifact.rollback(for: digest)
            precondition(CoreMLArtifact.installed(for: digest)?.id == item.id)
            let weights = replacement.appending(path: "Decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin")
            try Data([0]).write(to: weights, options: .atomic)
            do {
                _ = try await CoreMLArtifact.install(from: replacement, for: digest)
                preconditionFailure("tampered weights accepted")
            } catch CoreMLDecoderError.invalidPackage {}
            precondition(CoreMLArtifact.installed(for: digest)?.id == item.id)
            print("version rollback and integrity checks passed")
        }
        try CoreMLArtifact.remove(for: digest)
        precondition(CoreMLArtifact.installed(for: digest) == nil)
        print("state isolation, rollback, cancellation and removal passed")
    }
}
