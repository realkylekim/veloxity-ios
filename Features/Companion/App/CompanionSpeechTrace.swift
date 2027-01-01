#if DEBUG && !COMPANION_STANDALONE
import Foundation

/// One record per utterance, from synthesis to the weights the skinning pass
/// receives. Off unless a test or `-companion-speech-trace` installs it.
/// Holds numbers and phrase lengths only, never the words.
@MainActor final class CompanionSpeechTrace {
    static var current: CompanionSpeechTrace? =
        ProcessInfo.processInfo.arguments.contains("-companion-speech-trace") ? CompanionSpeechTrace() : nil

    struct Packet: Codable {
        let utterance, provider: String
        let offset, samples, phones: Int
        let continuation, terminal: Bool
        let scheduledAt: Double
    }

    struct Frame: Codable {
        let utterance: String
        let host, dt: Double
        let playback: Double?
        let phase: String
        /// RMS of the PCM at the audible sample, independent of animation.
        let audible: Float
        /// Which driver owned the mouth on this frame.
        let generated, neuralSample, claire: Bool
        /// What each stage proposed, and what reached the renderer.
        let cue: [String: Float]
        let timed: Bool
        let rendered: [String: Float]
        let jaw: Float
    }

    private(set) var utterance = ""
    private(set) var packets: [Packet] = []
    private(set) var frames: [Frame] = []
    private(set) var pcm: [String: [Float]] = [:]
    private(set) var interruptions: [(utterance: String, host: Double)] = []

    static let channels = ["V_Open","V_Explosive","V_Dental_Lip","V_Tight_O","V_Tight","V_Wide","V_Affricate","V_Lip_Open",
        "Mouth_Pucker","Mouth_Roll_In_Lower","Mouth_Roll_In_Upper","Mouth_Lower_Down_L","Mouth_Upper_Up_L",
        "Mouth_Stretch_L","Mouth_Press_L","Mouth_Corner_Pull_L"]

    func begin() {
        utterance = String(UUID().uuidString.prefix(8))
        pcm[utterance] = []
    }

    func interrupted() {
        if !utterance.isEmpty { interruptions.append((utterance, ProcessInfo.processInfo.systemUptime)) }
    }

    func schedule(_ chunk: SpeechChunk) {
        packets.append(Packet(utterance: utterance, provider: "\(chunk.provider)", offset: pcm[utterance]?.count ?? 0,
            samples: chunk.samples.count, phones: chunk.phones.count, continuation: chunk.continuation,
            terminal: chunk.endsPhrase, scheduledAt: ProcessInfo.processInfo.systemUptime))
        pcm[utterance, default: []] += chunk.samples.map { Float($0) / 32768 }
    }

    func level(at playback: Double?) -> Float {
        guard let playback, let samples = pcm[utterance] else { return 0 }
        let center = Int(playback * Double(SpeechChunk.sampleRate))
        let a = max(0, center - 360), b = min(samples.count, center + 360)
        guard a < b else { return 0 }
        return sqrt(samples[a..<b].reduce(0) { $0 + $1 * $1 } / Float(b - a))
    }

    func record(_ frame: Frame) { frames.append(frame) }

    func write(to folder: URL, name: String) throws {
        struct File: Codable { let packets: [Packet]; let frames: [Frame]; let cuts: [String] }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(File(packets: packets, frames: frames, cuts: interruptions.map(\.utterance)))
        try data.write(to: folder.appendingPathComponent(name + ".json"))
        for (id, samples) in pcm where !samples.isEmpty {
            try samples.withUnsafeBytes { Data($0) }.write(to: folder.appendingPathComponent("\(name)-\(id).f32"))
        }
    }
}
#endif
