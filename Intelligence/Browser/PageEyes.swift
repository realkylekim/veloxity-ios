import CoreGraphics
import Vision

/// Reads a picture of a page. Pages that paint their text on a canvas have no other words.
enum PageEyes {
    struct Seen:Sendable { let text:String, at:CGPoint }
    static func read(_ image:CGImage,size:CGSize) async -> [Seen] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        guard let found = try? await request.perform(on:image) else { return [] }
        return found.compactMap { line in
            guard let text = line.topCandidates(1).first?.string, text.count > 1 else { return nil }
            let box = line.boundingBox.cgRect
            return Seen(text:text,at:CGPoint(x:box.midX * size.width,y:(1 - box.midY) * size.height))
        }.sorted { ($0.at.y,$0.at.x) < ($1.at.y,$1.at.x) }.prefix(80).map { $0 }
    }
}
