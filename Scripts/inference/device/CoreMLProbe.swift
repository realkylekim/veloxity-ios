import Foundation
import CoreML

/// Standalone known-answer test. Never load llama weights or consume app chat data.
final class CoreMLProbe {
    static let requested = CommandLine.arguments.contains("--coreml")
    static let modelName = "SmolLM2-135M-Instruct"
    private let digest = "2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d"
    // Keep aligned with Scripts/inference/coreml/Smoke.swift.
    private let prompt: [Int32] = [1,4093,198,1780,314,260,3575,282,4649,47,2,198,1,520,9531,198]
    private let reference: [Int32] = [504,3575,282,4649,314,7042,30,7042,314,253,2240,3807]
    private let documents = URL.documentsDirectory
    private var stage = "entry"
    private var samples = [[String:Any]]()
    private var result = [String:Any]()
    private var generated = [Int32]()
    private var peak: UInt64 = 0
    private let start = ProcessInfo.processInfo.systemUptime
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func sample(_ event: String) {
        let memory = MemoryGovernor.shared.snapshot()
        peak = max(peak, memory.physicalFootprintBytes)
        samples.append(["event": event, "uptime": now, "thermal": memory.thermalState.rawValue,
                        "footprint": memory.physicalFootprintBytes, "available": memory.availableHeadroomBytes])
    }

    /// Persist boundaries outside the token loop so a native failure leaves the last stage.
    private func save(_ status: String) throws {
        result["status"] = status
        result["stage"] = stage
        result["tokens"] = generated
        result["samples"] = samples
        result["elapsedSeconds"] = now - start
        result["sampledPeak"] = peak
        result["thermal"] = ProcessInfo.processInfo.thermalState.rawValue
        result["footprint"] = samples.last?["footprint"]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys])
        try data.write(to: documents.appending(path: "results.json"), options: .atomic)
        print("VXCOREML", status, stage, generated.count)
        fflush(stdout)
    }

    private func greedy(_ scores: UnsafeBufferPointer<Float>) throws -> Int32 {
        guard !scores.isEmpty, scores.allSatisfy({ $0.isFinite }),
              let id = scores.indices.max(by: { scores[$0] < scores[$1] }) else { throw Fault.decode }
        return Int32(id)
    }

    func run(check: () throws -> Void, update: (String) -> Void) async {
        let process = ProcessInfo.processInfo
        let planURL = documents.appending(path: "plan.json")
        let args = CommandLine.arguments
        let choices: [String: MLComputeUnits] = ["ane":.cpuAndNeuralEngine, "all":.all, "cpu":.cpuOnly, "gpu":.cpuAndGPU]
        result = ["backend":"Core ML", "model":Self.modelName, "gguf":digest, "startUptime":start,
                  "startUnixTime":Date().timeIntervalSince1970, "startThermal":process.thermalState.rawValue,
                  "os":process.operatingSystemVersionString, "physical":process.physicalMemory,
                  "observedPlacement":"unverified", "prompt":prompt, "reference":reference]
        sample("entry")
        func begin(_ name: String) throws -> Double {
            stage = name
            try save("running")
            try check()
            return now
        }
        do {
            if FileManager.default.fileExists(atPath: planURL.path) { try FileManager.default.removeItem(at: planURL) }
            guard let i = args.firstIndex(of: "--coreml"), i == args.lastIndex(of: "--coreml"),
                  i + 1 < args.count, let units = choices[args[i + 1]] else { throw ProbePlan.Invalid.arguments }
            result["computeRequest"] = args[i + 1]
            result["requestedUnits"] = units.rawValue
            try check()
            update("loading")
            let install = try begin("install")
            let item = try await CoreMLArtifact.install(from: documents.appending(path: "smol.vxcoreml"), for: digest)
            result["installSeconds"] = now - install
            result["artifactID"] = item.id
            result["stateBytes"] = item.stateBytes
            result["modelBytes"] = item.bytes
            result["context"] = item.context
            result["batch"] = item.batch
            result["compiledCacheHit"] = item.compiled
            sample("installed")
            guard item.batch >= prompt.count else { throw Fault.batch }
            let compile = try begin("compile")
            _ = try await item.compile()
            result["compileSeconds"] = now - compile
            sample("compiled")
            let inspect = try begin("inspect")
            let plan = try await CoreMLDecoder.inspect(item, units: units, report: planURL)
            result["inspectSeconds"] = now - inspect
            result["planned"] = plan ?? "unverified"
            struct Plan: Decodable {
                struct Op: Decodable { let count: Int; let preferred: String }
                let operations: [Op]
            }
            if FileManager.default.fileExists(atPath: planURL.path) {
                let details = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: planURL))
                result["plannedCounts"] = details.operations.reduce(into: [String:Int]()) { $0[$1.preferred, default: 0] += $1.count }
            }
            sample("inspected")
            let load = try begin("load")
            let decoder = try await CoreMLDecoder.load(item, units: units)
            defer { decoder.reset() }
            result["loadSeconds"] = now - load
            sample("loaded")
            update("cow")
            let prefill = try begin("prefill")
            try await decoder.advance(prompt[...], position: 0, logits: true)
            generated.append(try decoder.withLogits(greedy))
            let first = now
            result["ttft"] = first - prefill
            result["startupToFirstTokenSeconds"] = first - start
            let original = try decoder.withLogits { Array($0) }
            sample("firstToken")
            let decode = try begin("decode")
            var durations = [Double]()
            for index in 1..<reference.count {
                try check()
                let token = generated[(index - 1)...]
                let began = now
                try await decoder.advance(token, position: decoder.position, logits: true)
                let next = try decoder.withLogits(greedy)
                durations.append(now - began)
                generated.append(next)
                sample("token-\(index + 1)")
            }
            result["decodeSeconds"] = now - decode
            result["tokenSeconds"] = durations
            result["greedyMatch"] = generated == reference
            let replay = try begin("replay")
            try decoder.rewind(to: 8)
            try await decoder.advance(prompt[8...], position: 8, logits: true)
            result["replaySeconds"] = now - replay
            let replayID = try decoder.withLogits(greedy)
            let difference = try decoder.withLogits { scores -> Float in
                guard scores.count == original.count else { throw Fault.decode }
                return scores.indices.reduce(Float(0)) { max($0, abs(original[$1] - scores[$1])) }
            }
            result["replayToken"] = replayID
            result["replayMaxError"] = difference
            result["replayMatch"] = difference < 1 && replayID == generated.first
            sample("replayed")
            try check()
            stage = "verify"
            guard generated == reference, difference < 1, replayID == generated.first else { throw Fault.decode }
            decoder.reset()
            sample("reset")
            stage = "complete"
            try save("finished")
            update("finished")
        } catch {
            sample("failed")
            result["failureStage"] = stage
            result["failure"] = String(describing: error)
            try? save("error")
            update("error: " + String(describing: error))
            print("VXCOREML error",stage,error)
        }
    }
}
