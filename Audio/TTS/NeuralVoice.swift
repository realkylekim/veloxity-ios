import AVFoundation
import Foundation

/// These are pairs of independently recorded styles, not cross-language voice clones.
struct VoiceDNA: Sendable {
    let pair: Int
    let rate: Float
    let pause: Double
    let emphasis: Float

    init(identity: String, personality: DotPersonality?, genome: DotGenome?) {
        let hash = identity.utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 }
        pair = personality?.neuralVoice.flatMap { (0...1).contains($0) ? $0 : nil } ?? (hash % 2)
        let pace = Float(genome?[8] ?? 50) / 100
        let tone = personality?.tone ?? .balanced
        rate = 0.94 + pace * 0.12 + (tone == .calm ? -0.06 : tone == .playful ? 0.05 : 0)
        pause = 0.205 - 0.09 * Double(pace)
        emphasis = Float(personality?.expressivity ?? 2) * 0.013
    }

    func style(_ language: String) -> String? {
        guard (0...1).contains(pair) else { return nil }
        if language.hasPrefix("zh") { return pair == 0 ? "zf_001" : "zm_010" }
        if language.hasPrefix("en") { return pair == 0 ? "af_heart" : "am_michael" }
        return nil
    }
}

actor NeuralVoice {
    static let shared = NeuralVoice()
    private let folder = Bundle.main.resourceURL?.appendingPathComponent("Kokoro")
    private func table<T:Decodable>(_ name: String) -> [String:T] {
        guard let url = folder?.appendingPathComponent(name + ".json"),
              let data = try? Data(contentsOf:url) else { return [:] }
        return (try? JSONDecoder().decode([String:T].self, from:data)) ?? [:]
    }
    private lazy var words: [String:String] = table("words")
    private lazy var pinyin: [String:String] = table("pinyin")
    private lazy var en: [String:Int64] = table("en")
    private lazy var zh: [String:Int64] = table("zh")
    private var release: Task<Void,Never>?

    private func syllable(_ text: Substring) -> String? {
        var value = "", tone = "5"
        for c in String(text).decomposedStringWithCanonicalMapping.unicodeScalars {
            switch c.value {
            case 0x304: tone = "1"
            case 0x301: tone = "2"
            case 0x30C: tone = "3"
            case 0x300: tone = "4"
            case 0x308 where value.last == "u": value.removeLast(); value += "v"
            default: value.unicodeScalars.append(c)
            }
        }
        let initial = ["zh","ch","sh","b","p","m","f","d","t","n","l","g","k","h","j","q","x","r","z","c","s"].first { value.hasPrefix($0) } ?? ""
        var end = String(value.dropFirst(initial.count))
        if end.hasPrefix("y") {
            end.removeFirst()
            if end.hasPrefix("u") { end = "v" + end.dropFirst() }
            else if !end.hasPrefix("i") { end = "i" + end }
        } else if end.hasPrefix("w") {
            end.removeFirst()
            if end != "u" { end = "u" + end }
        } else if ["j","q","x"].contains(initial), end.hasPrefix("u") {
            end = "v" + end.dropFirst()
        } else if end == "i", ["zh","ch","sh","r","z","c","s"].contains(initial) {
            end = ["z","c","s"].contains(initial) ? "ii" : "iii"
        }
        end = ["iu":"iou","ui":"uei","un":"uen","ue":"ve"][end] ?? end
        guard let final = pinyin[end] else { return nil }
        return (pinyin[initial] ?? "") + final + tone
    }

    private func phones(_ text: String, chinese: Bool) -> String? {
        var result = "", word = ""
        func flush() -> Bool {
            guard !word.isEmpty else { return true }
            defer { word = "" }
            if chinese {
                guard let latin = word.applyingTransform(.mandarinToLatin, reverse:false) else { return false }
                for syllableText in latin.split(separator:" ") {
                    guard let sound = syllable(syllableText) else { return false }
                    if sound.last == "3" && result.last == "3" { result.removeLast(); result += "2" }
                    result += sound
                }
            } else {
                if let sound = words[word] ?? words[word.lowercased()] {
                    result += sound
                } else {
                    // Spell unknown names and acronyms with the same voice.
                    let letters = ["A","bi","si","di","i","ɛf","ʤi","Aʧ","I","ʤA","kA","ɛl","ɛm","ɛn","O","pi","kju","ɑɹ","ɛs","ti","ju","vi","dʌbəlju","ɛks","wI","zi"]
                    for c in word.lowercased() {
                        if let value = c.asciiValue, (97...122).contains(value) {
                            result += letters[Int(value)-97]+" "
                        }
                    }
                }
            }
            return true
        }
        let punctuation: [Character:Character] = ["。":".","，":",","、":",","！":"!","？":"?","：":":","；":";","-":"—"]
        let digits = chinese ? Array("零一二三四五六七八九").map(String.init) : ["zero","one","two","three","four","five","six","seven","eight","nine"]
        let normalized = text.map { c -> String in
            if let i = c.wholeNumberValue, i < 10 { return " "+digits[i]+" " }
            return String(c)
        }.joined()
        for c in normalized {
            if c.isLetter || c == "'" || c == "’" { word.append(c == "’" ? "'" : c) }
            else {
                guard flush() else { return nil }
                let mark = punctuation[c] ?? c
                result.append(".,;:!?—…".contains(mark) ? mark : " ")
            }
        }
        guard flush() else { return nil }
        return result
    }

    func unloadNow() {
        release?.cancel()
        release = nil
        VXUnloadVoice()
    }

    func render(_ text:String, language:String, dna:VoiceDNA, speed:Float = 1) -> Data? {
        guard !Task.isCancelled, MemoryGovernor.shared.canRunNeuralTTS(), let folder, let name = dna.style(language), text.count <= 480 else { return nil }
        let chinese = language.hasPrefix("zh")
        guard let sounds = phones(text,chinese:chinese), sounds.contains(where:{ !$0.isWhitespace }) else { return nil }
        let vocabulary = chinese ? zh : en
        var ids: [Int64] = [0]
        for scalar in sounds.unicodeScalars {
            guard let token = vocabulary[String(scalar)] else { return nil }
            ids.append(token)
        }
        let n = ids.count - 1
        guard (1..<510).contains(n),
              let bank = try? Data(contentsOf:folder.appendingPathComponent(name+".bin"),options:.mappedIfSafe),
              bank.count >= (n+1)*1024 else { return nil }
        ids.append(0)
        var style = [Float](repeating:0,count:256)
        _ = style.withUnsafeMutableBytes { bank.copyBytes(to:$0,from:n*1024..<(n+1)*1024) }
        let path = folder.appendingPathComponent(chinese ? "1.1-zh.onnx" : "1.0.onnx").path
        let intensity = dna.emphasis * (sounds.last == "!" ? 1.5 : 0.8)
        let rate = min(1.45,max(0.68,speed * (dna.rate + intensity)))
        let idleUnload = MemoryGovernor.shared.neuralTTSIdleUnloadInterval()
        release?.cancel()
        release = Task {
            if idleUnload > .zero {
                do { try await Task.sleep(for: idleUnload) } catch { return }
            }
            if !Task.isCancelled { VXUnloadVoice() }
        }
        var count = 0
        let length = ids.count
        guard let pcm = VXVoice(path,&ids,length,&style,rate,&count) else { return nil }
        defer { free(pcm) }
        guard !Task.isCancelled else { return nil }
        var wav = Data()
        func append<T:FixedWidthInteger>(_ value:T) {
            withUnsafeBytes(of:value.littleEndian) { wav.append(contentsOf:$0) }
        }
        wav.append(contentsOf:"RIFF".utf8)
        append(UInt32(36 + count*2))
        wav.append(contentsOf:"WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(24000)); append(UInt32(48000)); append(UInt16(2)); append(UInt16(16))
        wav.append(contentsOf:"data".utf8); append(UInt32(count*2))
        wav.append(UnsafeRawPointer(pcm).assumingMemoryBound(to:UInt8.self),count:count*2)
        return wav
    }
}

/// Keep a single Kokoro voice throughout an utterance. Render at
/// most one sentence ahead. A stopped generation cannot resume a later call.
@MainActor final class VoicePlayback {
    struct Segment {
        let line:AVSpeechUtterance
        let language:String
        let dna:VoiceDNA
        let speed:Float
        var synthesis: Task<Data?,Never>?
    }
    // Calls, previews and message readers may coexist across windows. Stop the
    // previous owner (including its prefetched sentence) before starting audio.
    private static weak var owner: VoicePlayback?
    private var queue:[Segment] = []
    private var current:Task<Void,Never>?
    private var player:AVAudioPlayer?
    var onOutput:((CGFloat,CGFloat)->Void)?
    var onChange:(()->Void)?
    var audible:Bool { player?.isPlaying == true }
    // WAV is generated above, always 24 kHz signed mono PCM with a 44-byte header.
    private static func pitch(_ data:Data,at position:TimeInterval) -> CGFloat {
        let frame = max(0,Int(position * 24000) - 960)
        guard data.count >= 44 + (frame+960)*2 else { return 0 }
        return data.withUnsafeBytes { raw -> CGFloat in
            let samples = (frame..<(frame+960)).map { Float(raw.loadUnaligned(fromByteOffset:44+$0*2,as:Int16.self)) / 32768 }
            return VoiceAudioInput.frequency(samples,count:samples.count,rate:24000)
        }
    }
    var onUnavailable:(()->Void)?
    var onEnd:((ObjectIdentifier)->Void)?

    func append(_ segment:Segment) {
        if let previous = Self.owner, previous !== self {
            let last = previous.queue.last.map { ObjectIdentifier($0.line) }
            previous.cancel()
            if let last { previous.onEnd?(last) }
        }
        Self.owner = self
        queue.append(segment)
        pump()
    }
    func cancel() {
        if Self.owner === self { Self.owner = nil }
        current?.cancel()
        current = nil
        player?.stop()
        player = nil
        queue.forEach { $0.synthesis?.cancel() }
        queue.removeAll()
    }
    private func pump() {
        for i in queue.indices.prefix(2) where queue[i].synthesis == nil {
            let item = queue[i], text = item.line.speechString
            let dna = item.dna
            queue[i].synthesis = Task {
                await NeuralVoice.shared.render(text,language:item.language,dna:dna,speed:item.speed)
            }
        }
        guard current == nil, let item = queue.first else { return }
        let id = ObjectIdentifier(item.line)
        current = Task { [weak self] in
            let data = await item.synthesis?.value
            guard !Task.isCancelled, self != nil else { return }
            guard let data, let audio = try? AVAudioPlayer(data:data) else {
                self?.unavailable(id)
                return
            }
            audio.isMeteringEnabled = true
            guard audio.play() else { self?.unavailable(id); return }
            self?.player = audio
            self?.onChange?()
            while audio.isPlaying {
                guard !Task.isCancelled, self != nil else { audio.stop(); return }
                audio.updateMeters()
                self?.onOutput?(min(1,pow(10,CGFloat(audio.averagePower(forChannel:0))/30)*2),Self.pitch(data,at:audio.currentTime))
                do { try await Task.sleep(for:.milliseconds(32)) } catch { return }
            }
            self?.onOutput?(0,0)
            do { try await Task.sleep(for:.seconds(item.line.postUtteranceDelay)) } catch { return }
            if !Task.isCancelled { self?.complete(id) }
        }
    }
    private func unavailable(_ id:ObjectIdentifier) {
        guard queue.first.map({ ObjectIdentifier($0.line) }) == id else { return }
        onUnavailable?()
        complete(id)
    }
    private func complete(_ id:ObjectIdentifier) {
        guard let item = queue.first, ObjectIdentifier(item.line) == id else { return }
        player = nil
        current = nil
        queue.removeFirst()
        if queue.isEmpty, Self.owner === self { Self.owner = nil }
        pump()
        onEnd?(id)
    }
}
