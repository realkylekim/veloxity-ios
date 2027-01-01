import CryptoKit
import Foundation

/// The bundled graph has the Taiwan Mandarin prompt baked in. WhisperStream
/// chooses the decoder for the turn and owns capture, segmentation and cancel.
final class BlackBearASR: @unchecked Sendable {
    static let shared = BlackBearASR()
    static let name = "BlackBear-Flash-ASR INT8"
    private static let package = Bundle.main.resourceURL.flatMap {
        Package(folder: $0.appendingPathComponent("BlackBear", isDirectory: true))
    }
    static var isInstalled: Bool { package != nil }

    // Run and release serialize on the worker side. Cancellations travel via
    // the utterance request and never need this lock.
    private let lock = NSLock()
    private var session: OpaquePointer?
    private var tokenizer: Tokenizer?
    private var failed = false

    deinit { VXBlackBearClose(session) }

    func unload() {
        lock.withLock {
            VXBlackBearClose(session)
            session = nil
            tokenizer = nil
            failed = false
        }
    }

    func decode(_ pcm: [Float], cancellation request: OpaquePointer? = nil) throws -> WhisperStream.Fragment {
        func checkCancellation() throws {
            if Task.isCancelled || VXWhisperIsCancelled(request) != 0 { throw CancellationError() }
        }
        try checkCancellation()
        guard pcm.count <= 12 * 16_000 else { throw WhisperStream.Failure.overloaded }
        guard !pcm.isEmpty, pcm.allSatisfy(\.isFinite) else { throw WhisperStream.Failure.invalidAudio }
        guard let package = Self.package else { throw WhisperStream.Failure.unavailable }
        lock.lock()
        defer { lock.unlock() }
        try checkCancellation()
        guard !failed else { throw WhisperStream.Failure.unavailable }
        if session == nil {
            guard let tokenizer = try? Tokenizer(data: Data(contentsOf: package.tokenizer)),
                  let opened = package.graph.withUnsafeFileSystemRepresentation({ VXBlackBearOpen($0) }) else {
                failed = true
                throw WhisperStream.Failure.unavailable
            }
            self.tokenizer = tokenizer
            session = opened
        }
        guard let tokenizer else { throw WhisperStream.Failure.unavailable }
        try checkCancellation()
        var frames = [VXBlackBearFrame](repeating: VXBlackBearFrame(), count: 12 * 50 + 1)
        let capacity = frames.count
        let count = VXBlackBearRun(session, pcm, pcm.count, request, &frames, capacity)
        try checkCancellation()
        if count == -2 { throw CancellationError() }
        guard count > 0, count <= capacity else { throw WhisperStream.Failure.decode }
        let result = try tokenizer.decode(frames.prefix(Int(count)).map { (Int($0.token), $0.confidence) })
        try checkCancellation()
        return result
    }

    struct Package {
        let graph: URL
        let tokenizer: URL

        private struct Manifest: Decodable {
            let model: String
            let language: String
            let quantization: String
            let sampleRate: Int
            let vocabulary: Int
            let sha256: [String: String]
        }

        init?(folder: URL) {
            graph = folder.appendingPathComponent("flash.int8.onnx")
            tokenizer = folder.appendingPathComponent("tokenizer.json")
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                  let contract = try? JSONDecoder().decode(Manifest.self, from: data),
                  contract.model == "OpenFormosa/blackbear-flash-asr", contract.language == "zh",
                  contract.quantization == "int8", contract.sampleRate == 24_000,
                  contract.vocabulary == 8192 else { return nil }
            for file in [tokenizer, graph] {
                let size = file == graph ? 45_000_000...60_000_000 : 1...8_000_000
                guard let bytes = try? Data(contentsOf: file, options: .alwaysMapped),
                      size.contains(bytes.count), let expected = contract.sha256[file.lastPathComponent],
                      SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == expected
                else { return nil }
            }
        }
    }

    /// OpenFormosa uses byte-level BPE. Token boundaries can split a
    /// Traditional Chinese character, so keep raw byte spans until the end.
    struct Tokenizer {
        private struct Document: Decodable {
            struct Model: Decodable { let type: String; let vocab: [String: Int] }
            struct Added: Decodable { let id: Int; let special: Bool }
            let model: Model
            let added_tokens: [Added]?
        }
        private let pieces: [[UInt8]]

        init(data: Data) throws {
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard document.model.type == "BPE", document.model.vocab.count == 8192 else {
                throw WhisperStream.Failure.unavailable
            }
            let excluded = Set((document.added_tokens ?? []).filter(\.special).map(\.id))
            try self.init(vocabulary: document.model.vocab, special: excluded)
        }

        init(vocabulary: [String: Int], special: Set<Int>) throws {
            var decoder = [Unicode.Scalar: UInt8]()
            var escaped: UInt32 = 256
            for i in UInt32(0)...255 {
                let visible = (33...126).contains(i) || (161...172).contains(i) || i >= 174
                decoder[Unicode.Scalar(visible ? i : escaped)!] = UInt8(i)
                if !visible { escaped += 1 }
            }
            var pieces = [[UInt8]](repeating: [], count: vocabulary.count)
            var seen = Set<Int>()
            for (token, id) in vocabulary {
                guard pieces.indices.contains(id), seen.insert(id).inserted else { throw WhisperStream.Failure.unavailable }
                if id == 0 || special.contains(id) { continue }
                let bytes = token.unicodeScalars.compactMap { decoder[$0] }
                guard !bytes.isEmpty && bytes.count == token.unicodeScalars.count else {
                    throw WhisperStream.Failure.unavailable
                }
                pieces[id] = bytes
            }
            self.pieces = pieces
        }

        func decode(_ frames: [(token: Int, confidence: Float)]) throws -> WhisperStream.Fragment {
            var bytes = [UInt8]()
            var spans = [VXWhisperToken]()
            var start = frames.startIndex
            while start < frames.endIndex {
                let id = frames[start].token
                guard pieces.indices.contains(id) else { throw WhisperStream.Failure.decode }
                var end = start + 1
                var peak = frames[start].confidence
                while end < frames.endIndex && frames[end].token == id {
                    peak = max(peak, frames[end].confidence)
                    end += 1
                }
                // Collapse repeats before skipping blanks. An intervening
                // blank separates two legitimate identical syllables.
                let piece = pieces[id]
                if !piece.isEmpty {
                    let lower = bytes.count
                    bytes.append(contentsOf: piece)
                    spans.append(VXWhisperToken(firstByte: Int32(lower), pastByte: Int32(bytes.count),
                        startMS: Int32((start - frames.startIndex) * 20), endMS: Int32((end - frames.startIndex) * 20),
                        confidence: peak))
                }
                start = end
            }
            // A partial draft may end in an incomplete UTF-8 code point.
            // Omit that tail until the next window supplies its continuation.
            let raw: String
            if let text = String(bytes: bytes, encoding: .utf8) {
                raw = text
            } else {
                guard let lead = bytes.lastIndex(where: { $0 & 0xc0 != 0x80 }),
                      (0xc2...0xf4).contains(bytes[lead]) else { throw WhisperStream.Failure.decode }
                let expected = bytes[lead] < 0xe0 ? 2 : bytes[lead] < 0xf0 ? 3 : 4
                guard bytes.count - lead < expected,
                      let text = String(bytes: bytes[..<lead], encoding: .utf8) else {
                    throw WhisperStream.Failure.decode
                }
                raw = text
            }
            let words = spans.withUnsafeBufferPointer { WhisperStream.words(raw, tokens: $0) }
            return WhisperStream.Fragment(text: raw.trimmingCharacters(in: .whitespacesAndNewlines),
                                          language: "zh-Hant-TW", words: words, model: BlackBearASR.name)
        }
    }
}
