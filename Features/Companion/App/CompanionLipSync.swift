import Foundation

#if !COMPANION_STANDALONE
/// Times the lips from the phrase being played. Every time here is a position
/// in the utterance's own PCM, read against the playback clock.
@MainActor final class CompanionLipSync {
    private struct Phrase {
        let id: Int, start: Int
        var end: Int
        var track: YunaVisemeTrack?
    }
    private var phrases: [Phrase] = []
    private var serial = 0
    /// A new value makes every alignment still in flight worthless.
    private var utterance = UUID()
    private let worker = Worker()
    #if DEBUG
    /// Milliseconds from the first packet of each phrase to usable timings.
    private(set) var delays: [Double] = []
    #endif

    func reset() {
        utterance = UUID()
        phrases = []
        let current = utterance
        Task { await worker.clear(for: current) }
    }

    func append(_ chunk: SpeechChunk, pcm: [Float], at start: Int) {
        if !chunk.continuation || phrases.isEmpty {
            serial += 1
            phrases.append(Phrase(id: serial, start: start, end: start))
        }
        phrases[phrases.count - 1].end = start + pcm.count
        let id = phrases[phrases.count - 1].id, current = utterance
        let text = chunk.text, language = chunk.language, phones = chunk.phones, last = chunk.endsPhrase
        let began = ContinuousClock.now
        // Utility work must not wait behind the neural face and body.
        Task(priority: .userInitiated) { [worker, weak self] in
            let track = await worker.align(id, of: current, pcm: pcm, text: text, language: language, phones: phones, final: last)
            guard let self, current == self.utterance, let track,
                  let i = self.phrases.firstIndex(where: { $0.id == id }) else { return }
            #if DEBUG
            if self.phrases[i].track == nil {
                let wait = began.duration(to: .now).components
                self.delays.append(Double(wait.seconds) * 1000 + Double(wait.attoseconds) / 1e15)
            }
            #endif
            self.phrases[i].track = track
        }
    }

    /// Nil when no timing covers this instant. Empty when the lips should rest.
    func sample(at time: Double) -> [String: Float]? {
        let rate = Double(SpeechChunk.sampleRate), at = Int(time * rate)
        phrases.removeAll { $0.end < at - SpeechChunk.sampleRate }
        guard let phrase = phrases.last(where: { $0.start <= at }) else { return nil }
        guard at < phrase.end else { return [:] }
        return phrase.track?.sample(at: time - Double(phrase.start) / rate)
    }

    private actor Worker {
        private struct Audio { var pcm: [Float] = []; var cepstra: [Double] = []; var units: [String] = []; var served = 0 }
        private var utterance = UUID()
        private var audio: [Int: Audio] = [:]
        private let frontend = SpeechFrontend()

        func clear(for next: UUID) { audio = [:]; utterance = next }

        func align(_ id: Int, of owner: UUID, pcm: [Float], text: String, language: String, phones: [String], final: Bool) -> YunaVisemeTrack? {
            guard let aligner = SpeechAligner.bundled else { return nil }
            if owner != utterance {
                // A reset for an older utterance can still be queued behind this.
                audio = [:]; utterance = owner
            }
            var item = audio[id] ?? Audio()
            if item.units.isEmpty { item.units = SpeechAligner.units(phones.isEmpty ? Self.phones(text, language, frontend) : phones) }
            item.pcm += pcm
            // The last three frames were cut short by the end of the packet.
            let keep = max(0, item.cepstra.count / 13 - 3)
            item.cepstra.removeLast(item.cepstra.count - keep * 13)
            item.cepstra += aligner.cepstra(item.pcm, from: keep)
            audio[id] = final ? nil : item
            return YunaVisemeTrack(aligned: aligner.align(item.units, cepstra: item.cepstra, final: final))
        }

        /// The voice's own lexicon for Mandarin and English, in any mix. Other
        /// scripts are romanized, which is enough to shape lips.
        static func phones(_ text: String, _ language: String, _ frontend: SpeechFrontend) -> [String] {
            let foreign = text.unicodeScalars.contains { $0.properties.isAlphabetic && !$0.isASCII && !$0.properties.isIdeographic }
            if !foreign {
                let known = frontend.prepare(text, language: language).flatMap { $0.phones.unicodeScalars.map(String.init) + [" "] }
                if !known.isEmpty { return known }
            }
            let latin = text.applyingTransform(.toLatin, reverse: false)?.folding(options: .diacriticInsensitive, locale: nil).lowercased() ?? ""
            let sounds: [Character: String] = ["a": "ɑ", "e": "ɛ", "o": "ɔ", "g": "ɡ", "r": "ɹ", "c": "k", "q": "k", "x": "s", "y": "j"]
            return latin.map { $0.isLetter ? sounds[$0] ?? String($0) : " " }
        }
    }
}
#endif

extension YunaVisemeTrack {
    /// Sounds that glide need both ends of the glide.
    private static let glides: [String: (String, String)] = [
        "I": ("a", "ɪ"), "W": ("a", "ʊ"), "O": ("o", "ʊ"), "A": ("ɛ", "ɪ"), "Y": ("ɔ", "ɪ"),
        "ㄞ": ("ㄚ", "ㄧ"), "ㄠ": ("ㄚ", "ㄨ"), "ㄟ": ("ㄝ", "ㄧ"), "ㄡ": ("ㄛ", "ㄨ"),
        "压": ("ㄧ", "ㄚ"), "言": ("ㄧ", "ㄝ"), "阳": ("ㄧ", "ㄚ"), "要": ("ㄧ", "ㄠ"), "又": ("ㄧ", "ㄛ"),
        "穵": ("ㄨ", "ㄚ"), "我": ("ㄨ", "ㄛ"), "外": ("ㄨ", "ㄚ"), "为": ("ㄨ", "ㄝ"), "万": ("ㄨ", "ㄚ"), "王": ("ㄨ", "ㄚ"),
        "文": ("ㄨ", "ㄣ"), "月": ("ㄩ", "ㄝ"), "元": ("ㄩ", "ㄝ"), "用": ("ㄩ", "ㄛ")
    ]
    /// The tongue makes these. The lips stay with the vowels around them.
    private static let hidden = Set("tdnlɾkɡgŋhʔəᵊㄉㄊㄋㄌㄍㄎㄏ".map(String.init))

    #if !COMPANION_STANDALONE
    init?(aligned: [SpeechAligner.Segment]) {
        var sounds: [(phone: String, start: Double, end: Double)] = []
        for item in aligned {
            if let (from, to) = Self.glides[item.phone] {
                let middle = item.start + (item.end - item.start) * 0.5
                sounds.append((from, item.start, middle)); sounds.append((to, middle, item.end))
            } else { sounds.append((item.phone, item.start, item.end)) }
        }
        self.init(timed: sounds)
    }
    #endif

    init?(timed sounds: [(phone: String, start: Double, end: Double)]) {
        let shapes = sounds.map { Self.weights(for: $0.phone == "sil" ? "" : $0.phone) }
        guard shapes.contains(where: { !$0.isEmpty }) else { return nil }
        func vowel(_ from: Int, _ step: Int) -> Weights? {
            var i = from + step
            while sounds.indices.contains(i), abs(i - from) <= 3, sounds[i].phone != "sil" {
                if !Self.hidden.contains(sounds[i].phone) { return shapes[i] }
                i += step
            }
            return nil
        }
        self.init(segments: sounds.indices.map { i in
            var shape = shapes[i]
            if Self.hidden.contains(sounds[i].phone) {
                let near = [vowel(i, -1), vowel(i, 1)].compactMap { $0 }
                shape = shape.mapValues { $0 * (near.isEmpty ? 1 : 0.55) }
                for side in near {
                    for (name, value) in side where name != "V_Explosive" && name != "V_Dental_Lip" {
                        shape[name, default: 0] += value * 0.5 / Float(near.count)
                    }
                }
            }
            return Segment(start: sounds[i].start, end: sounds[i].end, weights: shape)
        })
    }
}

/// The last writer for the lips. Expression, breath, touch and the neural face
/// arrive first; while a phone is heard, its shape decides the aperture.
struct LipArticulation {
    /// A drawn frame reaches the display about this long after it is sampled.
    static let display = 0.02
    private(set) var weight: Float = 0
    private var held: [String: Float] = [:]

    private static let shapes = ["V_Open", "V_Explosive", "V_Dental_Lip", "V_Tight_O", "V_Tight", "V_Wide", "V_Affricate", "V_Lip_Open",
        "V_Tongue_up", "V_Tongue_Raise", "V_Tongue_Out", "V_Tongue_Narrow", "V_Tongue_Lower"]
    private static let lips = ["Mouth_Pucker", "Mouth_Roll_In_Lower", "Mouth_Roll_In_Upper", "Mouth_Shrug_Lower", "Mouth_Shrug_Upper",
        "Mouth_L", "Mouth_R", "Jaw_Forward", "Jaw_L", "Jaw_R", "Cheek_Puff"]
        + ["Mouth_Stretch", "Mouth_Press", "Mouth_Lower_Down", "Mouth_Upper_Up"].flatMap { [$0 + "_L", $0 + "_R"] }

    /// - cue: the timed shape, or nil when nothing is being spoken.
    /// - effort: how strongly the line is delivered. It never opens a closed sound.
    mutating func compose(_ cue: [String: Float]?, effort: Float, dt: Float, into morphs: inout [String: Float]) {
        let step = dt.isFinite ? min(0.1, max(0, dt)) : 0
        weight += ((cue == nil ? 0 : 1) - weight) * (1 - exp(-(cue == nil ? 12 : 45) * step))
        if let cue { held = cue } else { for key in held.keys { held[key]! *= exp(-16 * step) } }
        guard weight > 0.002 else { weight = cue == nil ? 0 : weight; return }
        func unit(_ x: Float) -> Float { x.isFinite ? min(1, max(0, x)) : 0 }
        let seal = unit(held["V_Explosive"] ?? 0)
        let round = unit((held["V_Tight_O"] ?? 0) + (held["V_Tight"] ?? 0))
        let reach = min(1.2, max(0.7, effort))
        for name in Self.shapes {
            guard let target = held[name] ?? (morphs[name] == nil ? nil : 0) else { continue }
            let shape = name == "V_Explosive" ? target : name == "V_Dental_Lip" ? target * (1 - seal) : target * reach * (1 - seal)
            morphs[name] = unit((morphs[name] ?? 0) * (1 - weight) + shape * weight)
        }
        // Keep a trace of the neural lips as texture. It cannot hold them apart.
        for name in Self.lips {
            if let value = morphs[name] { morphs[name] = value * (1 - weight * (0.7 + 0.3 * seal)) }
        }
        for side in ["L", "R"] {
            let key = "Mouth_Corner_Pull_" + side
            if let value = morphs[key] { morphs[key] = value * (1 - weight * min(0.8, 0.6 * round + 0.25 * seal)) }
        }
    }
}
