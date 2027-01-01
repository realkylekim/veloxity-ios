import CoreGraphics
import Foundation
import Vision

/// Reads a screen into words with places. Only what was redrawn is read again, and everything else is remembered.
actor ScreenEyes {
    struct Word:Sendable,Equatable { var id:Int, text:String, box:CGRect; var middle:CGPoint { CGPoint(x:box.midX,y:box.midY) } }
    struct View:Sendable { var words:[Word], size:CGSize, fresh:[Word], gone:[String], share:Double }

    private let screen:any ComputerScreen
    private var words:[Word] = [], next = 1, size = CGSize.zero, first = true
    init(_ screen:any ComputerScreen) { self.screen = screen }

    /// What is there now, and what is different since the last look.
    func look() async -> View {
        let now = screen.size
        if now != size { words = []; size = now; first = true }
        let whole = CGRect(origin:.zero,size:now)
        var area = screen.news.takeStale().intersection(whole)
        if first { area = whole }
        guard !area.isNull, area.width > 2, area.height > 2 else { return View(words:words,size:now,fresh:[],gone:[],share:0) }
        // Room around it, so that no word is cut through.
        area = area.insetBy(dx:-24,dy:-16).intersection(whole)
        for word in words where word.box.intersects(area) { area = area.union(word.box.insetBy(dx:-2,dy:-2)) }
        area = area.intersection(whole).integral
        guard let image = screen.shot(area) else { screen.news.putBack(area); return View(words:words,size:now,fresh:[],gone:[],share:0) }
        let read = await Self.read(image,at:area)
        if Task.isCancelled { screen.news.putBack(area) }
        let before = words.filter { $0.box.intersects(area) }
        var kept = words.filter { !$0.box.intersects(area) }, fresh = [Word](), used = Set<Int>()
        for (text,box) in read {
            // The same word in the same place keeps its number, so a number stays good while nothing moves.
            if let same = before.first(where:{ $0.text == text && !used.contains($0.id) && abs($0.box.midX - box.midX) < 6 && abs($0.box.midY - box.midY) < 6 }) { used.insert(same.id); kept.append(same) }
            else { let word = Word(id:next,text:text,box:box); next += 1; kept.append(word); fresh.append(word) }
        }
        let texts = Set(kept.map(\.text)), gone = before.filter { !used.contains($0.id) && !texts.contains($0.text) }.map(\.text)
        words = kept.sorted { abs($0.box.midY - $1.box.midY) < 8 ? $0.box.minX < $1.box.minX : $0.box.midY < $1.box.midY }
        let start = first
        first = false
        return View(words:words,size:now,fresh:start ? [] : fresh,gone:start ? [] : gone,share:area.width * area.height / max(1,now.width * now.height))
    }
    func word(_ id:Int) -> Word? { words.first { $0.id == id } }
    /// The place of a text, the best match first.
    func find(_ text:String) -> [Word] {
        let want = text.lowercased()
        return words.filter { $0.text.lowercased() == want } + words.filter { let have = $0.text.lowercased(); return have != want && have.contains(want) }
    }

    private static func read(_ image:CGImage,at area:CGRect) async -> [(String,CGRect)] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        // Labels and file names are no sentences.
        request.usesLanguageCorrection = false
        request.minimumTextHeightFraction = Float(min(0.05,7 / area.height))
        guard let found = try? await request.perform(on:image) else { return [] }
        return found.compactMap { line in
            guard let text = line.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let box = line.boundingBox.cgRect
            return (text,CGRect(x:area.minX + box.minX * area.width,y:area.minY + (1 - box.maxY) * area.height,width:box.width * area.width,height:box.height * area.height).integral)
        }
    }

    /// How alike two pictures are at a glance: 48 by 30 cells of light. Cheap enough to do after every action.
    static func glance(_ screen:any ComputerScreen) -> [UInt8] {
        screen.look { pixels,width,height,stride in
            guard width > 48, height > 30 else { return [] }
            let bytes = pixels.assumingMemoryBound(to:UInt8.self)
            return (0..<30).flatMap { row in (0..<48).map { column in
                var sum = 0
                for y in 0..<4 { for x in 0..<4 {
                    let at = ((row * 4 + y) * height / 120) * stride + ((column * 4 + x) * width / 192) * 4
                    sum += (Int(bytes[at]) + Int(bytes[at + 1]) * 2 + Int(bytes[at + 2])) / 4
                } }
                return UInt8(sum / 16)
            } }
        } ?? []
    }
    static func difference(_ a:[UInt8],_ b:[UInt8]) -> Double { a.count == b.count && !a.isEmpty ? Double(zip(a,b).filter { abs(Int($0) - Int($1)) > 6 }.count) / Double(a.count) : 1 }
}
