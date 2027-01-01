// OpenANI-1 on-device inference. Normalization lives in the three exported
// ML Programs. The caller owns continuity and can reject cancelled work.
import CoreML
import Foundation

struct OpenANIMetadata: Decodable, Sendable {
    let version: Int
    let rest, offsets, faceMean, faceStd: [Float]
    let bodyStyles, faceStyles: Int
    let gestures, faceChannels: [String]
    let bodyMelMean, bodyMelStd, faceMelMean, faceMelStd: Float

    func validate() throws {
        guard version == 1, rest.count == 1480, offsets.count == 183,
              faceMean.count == 52, faceStd.count == 52, faceChannels.count == 52,
              Set(faceChannels).count == 52, Set(gestures).count == gestures.count,
              (2...65536).contains(bodyStyles), (1...65536).contains(faceStyles),
              bodyMelStd.isFinite, faceMelStd.isFinite, bodyMelStd > 0, faceMelStd > 0,
              bodyMelMean.isFinite, faceMelMean.isFinite,
              rest.allSatisfy(\.isFinite), offsets.allSatisfy(\.isFinite),
              faceMean.allSatisfy(\.isFinite), faceStd.allSatisfy({ $0.isFinite && $0 > 0 })
        else { throw OpenANIError.invalidMetadata }
    }
}

struct OpenANIRequest: Sendable {
    let first: Int
    let voiceFrame: Int?
    let history, faceHistory, garment: [Float]
    let anchor, command, cue: [Float]
    let style, gesture: Int
    let listening: Bool
    let seed: UInt64
}

struct OpenANIResult: Sendable {
    let body, face: [Float]
    let voiced: Bool
    let complete: Bool
    let available: Int
}

protocol OpenANIInference: Actor {
    func load(_ folder: URL) async throws -> OpenANIMetadata
    func generate(_ request: OpenANIRequest, audio: OpenANIAudioBuffer) async throws -> OpenANIResult
}

/// One actor per active portrait. No shared mutable model inputs, no queue
/// of unbounded predictions, and no Metal command buffers on the LLM queue.
actor OpenANIModels: OpenANIInference {
    private var programs: Programs?

    func load(_ folder: URL) throws -> OpenANIMetadata {
        if let programs { return programs.metadata }
        let bytes = try Data(contentsOf: folder.appendingPathComponent("metadata.json"))
        let metadata = try JSONDecoder().decode(OpenANIMetadata.self, from: bytes)
        try metadata.validate()
        let models = try Programs(folder: folder, metadata: metadata)
        programs = models
        return metadata
    }

    func generate(_ request: OpenANIRequest, audio: OpenANIAudioBuffer) throws -> OpenANIResult {
        guard let programs else { throw OpenANIError.invalidMetadata }
        try Task.checkCancellation()
        let window = request.voiceFrame.map { audio.window(firstFrame: $0) } ?? .silence
        var random = OpenANINoise(seed: request.seed)
        return try programs.predict(request, window: window, bodyNoise: random.normal(6*32),
                                    faceNoise: random.normal(12*52))
    }

    /// Arrays are fixed-shape and reused across all four Euler evaluations.
    /// Core ML may return a padded output, especially with ANE execution.
    private final class Program {
        let model: MLModel
        let inputs: [String: MLMultiArray]
        let provider: MLDictionaryFeatureProvider
        let output: String
        let outputShape: [Int]

        init(_ folder: URL, _ name: String, _ shapes: [String: [Int]], _ result: String, _ shape: [Int]) throws {
            let url = folder.appendingPathComponent(name + ".mlmodelc", isDirectory: true)
            let config = MLModelConfiguration()
            #if targetEnvironment(simulator)
            config.computeUnits = .cpuOnly
            #else
            config.computeUnits = .cpuAndNeuralEngine
            #endif
            do { model = try MLModel(contentsOf: url, configuration: config) }
            catch {
                guard config.computeUnits != .cpuOnly else { throw error }
                config.computeUnits = .cpuOnly
                model = try MLModel(contentsOf: url, configuration: config)
            }
            let spec = model.modelDescription
            guard Set(spec.inputDescriptionsByName.keys) == Set(shapes.keys),
                  let out = spec.outputDescriptionsByName[result]?.multiArrayConstraint,
                  out.dataType == .float32, out.shape.map(\.intValue) == shape
            else { throw OpenANIError.invalidFeature(name) }
            var arrays: [String: MLMultiArray] = [:]
            for (key, dims) in shapes {
                let kind: MLMultiArrayDataType = ["turn","style","gesture"].contains(key) ? .int32 : .float32
                guard let constraint = spec.inputDescriptionsByName[key]?.multiArrayConstraint,
                      constraint.dataType == kind, constraint.shape.map(\.intValue) == dims
                else { throw OpenANIError.invalidFeature(key) }
                arrays[key] = try MLMultiArray(shape: dims.map(NSNumber.init(value:)), dataType: kind)
            }
            inputs = arrays
            provider = try MLDictionaryFeatureProvider(dictionary: arrays)
            output = result
            outputShape = shape
        }

        func set(_ key: String, _ values: [Float]) throws {
            guard let input = inputs[key], input.dataType == .float32, input.count == values.count,
                  values.allSatisfy(\.isFinite) else { throw OpenANIError.invalidFeature(key) }
            let dims = input.shape.map(\.intValue)
            let strides = input.strides.map(\.intValue)
            input.withUnsafeMutableBytes { raw, _ in
                let dst = raw.bindMemory(to: Float.self)
                values.withUnsafeBufferPointer { src in
                    switch dims.count {
                    case 1:
                        let s0 = strides[0]
                        if s0 == 1 {
                            dst.baseAddress!.update(from: src.baseAddress!, count: dims[0])
                        } else {
                            for i in 0..<dims[0] { dst[i * s0] = src[i] }
                        }
                    case 2:
                        let s0 = strides[0], s1 = strides[1]
                        if s1 == 1 && s0 == dims[1] {
                            dst.baseAddress!.update(from: src.baseAddress!, count: values.count)
                        } else {
                            var idx = 0
                            for r in 0..<dims[0] {
                                let rowBase = r * s0
                                for c in 0..<dims[1] {
                                    dst[rowBase + c * s1] = src[idx]
                                    idx += 1
                                }
                            }
                        }
                    case 3:
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2]
                        if s2 == 1 && s1 == dims[2] && s0 == dims[1] * dims[2] {
                            dst.baseAddress!.update(from: src.baseAddress!, count: values.count)
                        } else {
                            var idx = 0
                            for b in 0..<dims[0] {
                                let bBase = b * s0
                                for r in 0..<dims[1] {
                                    let rBase = bBase + r * s1
                                    for c in 0..<dims[2] {
                                        dst[rBase + c * s2] = src[idx]
                                        idx += 1
                                    }
                                }
                            }
                        }
                    default:
                        dst.baseAddress!.update(from: src.baseAddress!, count: values.count)
                    }
                }
            }
        }

        func index(_ key: String, _ value: Int) throws {
            guard let input = inputs[key], input.dataType == .int32, let id = Int32(exactly: value),
                  id >= 0 else { throw OpenANIError.invalidFeature(key) }
            input.withUnsafeMutableBytes { raw, _ in
                raw.bindMemory(to: Int32.self)[0] = id
            }
        }

        func run() throws -> [Float] {
            try Task.checkCancellation()
            return try autoreleasepool {
                guard let out = try model.prediction(from: provider).featureValue(for: output)?.multiArrayValue,
                      out.shape.map(\.intValue) == outputShape, out.dataType == .float32
                else { throw OpenANIError.invalidFeature(output) }
                let result: [Float] = out.withUnsafeBytes { raw in
                    let stride = out.strides.map(\.intValue)
                    let p = raw.bindMemory(to: Float.self)
                    var y = [Float]()
                    y.reserveCapacity(out.count)
                    for row in 0..<outputShape[1] {
                        for col in 0..<outputShape[2] { y.append(p[row * stride[1] + col * stride[2]]) }
                    }
                    return y
                }
                guard result.allSatisfy(\.isFinite) else { throw OpenANIError.invalidPrediction }
                return result
            }
        }
    }

    private final class Programs {
        let body, decoder, face: Program
        let metadata: OpenANIMetadata
        let nullMel: [Float]

        init(folder: URL, metadata: OpenANIMetadata) throws {
            self.metadata = metadata
            nullMel = Array(repeating: metadata.bodyMelMean, count: 80 * 72)
            var shapes = ["mel":[1,80,72], "t":[1], "turn":[1], "style":[1], "gesture":[1],
                          "remaining":[1,2], "cue":[1,2], "anchor":[1,4], "x":[1,12,52], "history":[1,4,52]]
            face = try Program(folder, "FaceFlow", shapes, "velocity", [1,12,52])
            shapes["x"] = [1,6,32]
            shapes["history"] = [1,4,370]
            shapes["command"] = [1,5]
            shapes["garment"] = [1,18,8]
            body = try Program(folder, "BodyFlow", shapes, "velocity", [1,6,32])
            decoder = try Program(folder, "MotionDecoder", ["history":[1,4,370],"latent":[1,6,32]], "motion", [1,12,370])
        }

        func predict(_ r: OpenANIRequest, window w: OpenANIAudioWindow,
                     bodyNoise: [Float], faceNoise: [Float]) throws -> OpenANIResult {
            guard (0..<metadata.bodyStyles - 1).contains(r.style), (0...metadata.gestures.count).contains(r.gesture),
                  (0...3).contains(w.turn) else { throw OpenANIError.invalidMetadata }
            func common(_ program: Program, history: [Float]) throws {
                try program.set("history", history)
                try program.index("turn", r.listening && r.voiceFrame == nil ? 3 : w.turn)
                try program.set("remaining", w.remaining)
                try program.set("anchor", r.anchor)
            }
            try common(body, history: r.history)
            try body.set("command", r.command)
            try body.set("garment", r.garment)
            let guided = w.speaking && r.style != 2 && r.style != 54
            let latent = try OpenANIFlow.integrate(noise: bodyNoise,
                audio: guided || (!w.speaking && r.gesture > 0), style: guided) { x, t, pass in
                    try body.set("x", x)
                    try body.set("t", [t])
                    try body.index("style", pass == .unnamed ? metadata.bodyStyles - 1 : r.style)
                    try body.index("gesture", pass == .free ? 0 : r.gesture)
                    try body.set("cue", pass == .free ? [0,0] : r.cue)
                    try body.set("mel", pass == .free ? nullMel : w.mel)
                    return try body.run()
                }
            try decoder.set("history", r.history)
            try decoder.set("latent", latent)
            let motion = try decoder.run()
            var values = [Float](repeating: 0, count: 12*52)
            if w.faceActive {
                try common(face, history: r.faceHistory)
                try face.index("style", r.style < metadata.faceStyles ? r.style : 0)
                try face.index("gesture", 0)
                try face.set("cue", [0,0])
                try face.set("mel", w.mel)
                let normalized = try OpenANIFlow.integrate(noise: faceNoise, audio: false, style: false) { x, t, _ in
                    try face.set("x", x)
                    try face.set("t", [t])
                    return try face.run()
                }
                for i in values.indices {
                    let v = normalized[i] * metadata.faceStd[i % 52] + metadata.faceMean[i % 52]
                    guard v.isFinite else { throw OpenANIError.invalidPrediction }
                    values[i] = min(1, max(0, v))
                }
            }
            return OpenANIResult(body: motion, face: values, voiced: w.faceActive,
                                 complete: w.complete, available: w.availableFrames)
        }
    }
}
