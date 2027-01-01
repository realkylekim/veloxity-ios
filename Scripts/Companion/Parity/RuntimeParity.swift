import Foundation

/// Offline CLI. Link against the app's actual OpenANI actor and Euler solver,
/// not a second implementation of their Core ML tensor plumbing.
@main enum RuntimeParity {
    struct Case: Decodable {
        let name: String
        let first: Int
        let voiceFrame: Int?
        let history, faceHistory, garment, anchor, cue: [Float]
        let root, goal: SIMD3<Float>
        let style, gesture: Int
        let listening: Bool
        let seed: UInt64
    }

    struct Input: Decodable {
        let pcm: String
        let cases: [Case]
    }

    struct Output: Encodable {
        let name: String
        let body, face, command: [Float]
        let voiced: Bool
    }

    private static func emit<T: Encodable>(_ value: T) throws {
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(value))
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("OpenANI runtime check failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { throw CocoaError(.fileReadInvalidFileName) }
        if args[1] == "--noise" {
            let samples = try args.dropFirst(2).map { seed -> [[Float]] in
                guard let n = UInt64(seed) else { throw CocoaError(.fileReadCorruptFile) }
                var rng = OpenANINoise(seed: n)
                return [rng.normal(6 * 32), rng.normal(12 * 52)]
            }
            try emit(samples)
            return
        }
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let bytes = try Data(contentsOf: URL(fileURLWithPath: input.pcm))
        guard bytes.count > 0, bytes.count % 4 == 0 else { throw CocoaError(.fileReadCorruptFile) }
        var pcm = Array(repeating: Float.zero, count: bytes.count / 4)
        _ = pcm.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
        let audio = OpenANIAudioBuffer()
        for start in stride(from: 0, to: pcm.count, by: 3973) {
            let end = min(pcm.count, start + 3973)
            audio.append(Array(pcm[start..<end]), sampleRate: 24000, endsPhrase: end == pcm.count)
        }

        let models = OpenANIModels()
        _ = try await models.load(URL(fileURLWithPath: args[1], isDirectory: true))
        var steering = OpenANISteering()
        var predictions = [Output]()
        for item in input.cases {
            steering.goal = item.goal
            let command = steering.command(item.root)
            let request = OpenANIRequest(first: item.first, voiceFrame: item.voiceFrame,
                history: item.history, faceHistory: item.faceHistory, garment: item.garment,
                anchor: item.anchor, command: command, cue: item.cue,
                style: item.style, gesture: item.gesture, listening: item.listening, seed: item.seed)
            let result = try await models.generate(request, audio: audio)
            predictions.append(Output(name: item.name, body: result.body, face: result.face,
                                      command: command, voiced: result.voiced))
        }
        try emit(predictions)
    }
}
