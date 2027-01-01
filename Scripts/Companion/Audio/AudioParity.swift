import Foundation

/// Standalone comparison harness. Build alongside the app's audio frontend
/// using verify_openani_audio.py. No application resources or Xcode needed.
@main enum AudioParity {
    private struct Request: Decodable {
        let pcm: String
        let breaks: [Int]
        let frames: [Int]
    }

    static func main() throws {
        let requests = try JSONDecoder().decode([Request].self, from: FileHandle.standardInput.readDataToEndOfFile())
        let audio = OpenANIAudioBuffer()
        for request in requests {
            audio.reset()
            precondition(audio.availableFrames == 0 && audio.window(firstFrame: 0).mel == OpenANIAudioWindow.silence.mel)
            let bytes = try Data(contentsOf: URL(fileURLWithPath: request.pcm))
            var signal = Array(repeating: Float.zero, count: bytes.count / 4)
            _ = signal.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            var start = 0
            for end in request.breaks + [signal.count] {
                audio.append(Array(signal[start..<end]), sampleRate: 24_000, endsPhrase: end == signal.count)
                start = end
                precondition(audio.availableFrames == (end + 799) / 800)
                if end != signal.count {
                    // Force actual inference reads before missing FFT tails arrive.
                    let early = audio.window(firstFrame: end / 800)
                    precondition(!early.complete)
                }
            }
            for frame in request.frames {
                audio.discard(beforeFrame: frame)
                let w = audio.window(firstFrame: frame)
                let metadata = [Float(w.turn), w.remaining[0], w.remaining[1], w.speaking ? 1 : 0,
                                w.complete ? 1 : 0, w.faceActive ? 1 : 0]
                let row = metadata + w.mel
                try row.withUnsafeBytes { try FileHandle.standardOutput.write(contentsOf: Data($0)) }
            }
        }
    }
}
