import Foundation
import NaturalLanguage

final class ShieldTagger:ShieldNaming,@unchecked Sendable {
    // Only NLModel is shared. Each call gets its own strings and Apple tagger.
    private let model:NLModel
    private let lock = NSLock()

    init?(model url:URL) {
        guard url.isFileURL, url.pathExtension == "mlmodelc",
              let loaded = try? NLModel(contentsOf:url), loaded.configuration.type == .sequence else { return nil }
        model = loaded
    }

    func names(in text:String) -> [ShieldFinding] { scan(text,merge:true) }
    func modelNames(in text:String) -> [ShieldFinding] { scan(text,merge:false) }

    private func scan(_ text:String,merge:Bool) -> [ShieldFinding] {
        var hits = [ShieldFinding](), offset = 0
        // Don't join two lines in a form. Overlap long lines so a cut through
        // an address doesn't turn its two halves into independent findings.
        for line in text.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline) {
            var start = line.startIndex
            while start < line.endIndex {
                let end = line.index(start,offsetBy:1024,limitedBy:line.endIndex) ?? line.endIndex
                let left = line.index(start,offsetBy:-160,limitedBy:line.startIndex) ?? line.startIndex
                let right = line.index(end,offsetBy:160,limitedBy:line.endIndex) ?? line.endIndex
                let margin = line[left..<start].utf16.count, width = line[start..<end].utf16.count
                let part = String(line[left..<right])
                let findings = predict(part)
                for var hit in findings where (margin..<margin+width).contains(hit.range.lowerBound) {
                    let base = offset-margin
                    hit.range = (base+hit.range.lowerBound)..<(base+hit.range.upperBound)
                    if hit.range.lowerBound >= (hits.last?.range.upperBound ?? 0) { hits.append(hit) }
                }
                offset += width
                start = end
            }
            if line.endIndex < text.endIndex { offset += text[line.endIndex].utf16.count }
        }
        if merge {
            for h in Self.systemNames(text) where !hits.contains(where:{ $0.range.overlaps(h.range) }) { hits.append(h) }
            hits.sort { $0.range.lowerBound < $1.range.lowerBound }
        }
        return hits
    }

    private func predict(_ text:String) -> [ShieldFinding] {
        let tokens = ShieldTokens.read(text)
        guard !tokens.isEmpty else { return [] }
        let features = tokens.map(\.feature)
        let labels:[(key:String,value:Double?)] = lock.withLock {
            let scores = model.predictedLabelHypotheses(forTokens:features,maximumCount:7)
            let best = scores.compactMap { $0.max { $0.value < $1.value } }
            if best.count == features.count { return best.map { ($0.key,$0.value) } }
            // A runtime with labels but no scores can still find names. Zero
            // indicates unavailable confidence, never an invented probability.
            return model.predictedLabels(forTokens:features).map { ($0,nil) }
        }
        guard labels.count == tokens.count else { return [] }
        var hits = [ShieldFinding](), i = 0
        while i < tokens.count {
            let start = i
            i += 1
            let label = labels[start].key
            let kind:ShieldKind
            switch label {
            case "B-P": kind = .person
            case "B-O": kind = .organization
            case "B-A": kind = .address
            default: continue
            }
            let inside = "I-" + label.dropFirst(2)
            while i < tokens.count, labels[i].key == inside { i += 1 }
            let span = ShieldTokens.bounded(kind,tokens[start..<i])
            guard let first = span.first, let last = span.last else { continue }
            let range = first.range.lowerBound..<last.range.upperBound
            let confidence = labels[span.indices].compactMap(\.value).min()
            let street = kind == .address && span.contains { ["street","streetEnd","roadStem"].contains($0.feature) }
            let company = kind == .organization && (first.feature == "companyStart" || first.feature == "firm" ||
                last.feature == "firm" || last.feature == "companyEnd" || last.feature == "corporation")
            let threshold = street ? 0.6 : company ? 0.65 : 0.75
            guard confidence.map({ (threshold...1).contains($0) }) ?? true, range.count <= 160,
                  ShieldTokens.accepts(kind,span,tokens,score:confidence ?? 0),
                  let r = Range(NSRange(range),in:text) else { continue }
            hits.append(ShieldFinding(range:range,kind:kind,text:String(text[r]),sureness:confidence ?? 0))
        }
        return hits
    }

    // Apple's language guess applies to one utterance. Mixed transcripts
    // use the multilingual rules and CRF without a per-line language pass.
    static func systemNames(_ text:String) -> [ShieldFinding] {
        guard text.utf8.count <= 512, !text.contains(where:\.isNewline),
              text.filter(\.isUppercase).count >= 2,
              let language = NLLanguageRecognizer.dominantLanguage(for:text),
              NLTagger.availableTagSchemes(for:.word,language:language).contains(.nameType) else { return [] }
        let tagger = NLTagger(tagSchemes:[.nameType])
        tagger.string = text
        let full = text.startIndex..<text.endIndex
        tagger.setLanguage(language,range:full)
        let options:NLTagger.Options = [.omitWhitespace,.omitPunctuation,.joinNames]
        var result = [ShieldFinding]()
        tagger.enumerateTags(in:full,unit:.word,scheme:.nameType,options:options) { tag,r in
            let kind:ShieldKind
            switch tag {
            case .personalName: kind = .person
            case .organizationName: kind = .organization
            default: return true
            }
            let ns = NSRange(r,in:text), range = ns.location..<NSMaxRange(ns)
            guard range.count <= 160 else { return true }
            let name = String(text[r]), tokens = ShieldTokens.read(name)
            guard tokens.count >= 2, let first = tokens.first, let last = tokens.last,
                  first.value.first?.isUppercase == true, last.value.first?.isUppercase == true,
                  ShieldDetector.plausible(first.value.lowercased(),last.value.lowercased()),
                  !tokens.contains(where:{ $0.feature == "product" || $0.feature == "title" }) else { return true }
            let (scores,_) = tagger.tagHypotheses(at:r.lowerBound,unit:.word,scheme:.nameType,maximumCount:5)
            guard let tag, let score = scores[tag.rawValue], (0.85...1).contains(score) else { return true }
            result.append(ShieldFinding(range:range,kind:kind,text:name,sureness:score))
            return true
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
