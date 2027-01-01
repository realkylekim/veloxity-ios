import Foundation
import Vision

struct ShieldCovers:Sendable {
    var boxes:[CGRect] = [], counts:[ShieldKind:Int] = [:]
    var document:ShieldKind? = nil
    mutating func add(_ box:CGRect,_ kind:ShieldKind?) throws {
        guard boxes.count < 16384, !box.isEmpty, !box.isInfinite,
              box.intersects(CGRect(x:0,y:0,width:1,height:1)) else { throw ShieldReadError.unreadable }
        boxes.append(box)
        if let kind { counts[kind,default:0] += 1 }
    }
}

struct ShieldScene:Sendable {
    private var document:ShieldKind?
    private var vehicle = false
    private var previous:[String:[CGRect]] = [:]
    private static let plate = [
        #"[A-Z]{2,3}[- ]?\d{3,4}|\d{3,4}[- ]?[A-Z]{2,3}"#, // TW
        #"(?:\p{Han}{1,4}\s{0,3}\d{2,3}\s{0,3})?[ぁ-んァ-ン]?\s{0,3}\d{2}[-・ ]\d{2}"#, // JP
        #"(?:[가-힣]{2}\s{0,3})?\d{2,3}\s{0,3}[가-힣]\s{0,3}\d{4}"#, // KR
        #"[京津沪渝冀豫云辽黑湘皖鲁新苏浙赣鄂桂甘晋蒙陕吉闽贵粤青藏川宁琼使领]\s{0,3}[A-Z][· .-]?[A-Z0-9]{4,6}[挂学警港澳]?"#,
        #"[A-Z]{2}[- ]?\d{3}[- ]?[A-Z]{2}|[A-Z]{1,3}[- ]?[A-Z]{1,2}[- ]?\d{1,4}[EH]?|[A-Z]{2}[- ]?\d{2,3}[- ]?[A-Z]{2,3}"#, // EU
        #"\d[A-Z]{3}\s?\d{3}|[A-Z0-9]{2,4}[- ]?[A-Z0-9]{2,4}"# // US
    ].joined(separator:"|")
    static func plates(_ text:String) throws -> [NSRange] {
        let pattern = #"(?i)(?<![\p{L}\d])(?:"# + plate + #")(?![\p{L}\d])"#
        return try ranges(pattern,text).filter {
            let value = (text as NSString).substring(with:$0)
            return value.contains(where:\.isNumber) && (value.contains(where:\.isLetter) ||
                value.range(of:#"^\s{0,3}\d{2}[-・ ]\d{2}$"#,options:.regularExpression) != nil)
        }
    }

    private static func ranges(_ pattern:String,_ text:String) throws -> [NSRange] {
        try NSRegularExpression(pattern:pattern).matches(in:text,range:NSRange(text.startIndex...,in:text)).map(\.range)
    }
    static func documentKind(_ s:String) -> ShieldKind? {
        let id = #"(?i)passport|identity|identification card|national id|id card|resident card|identity document|social security|身分证|身份證|居留證|居民身份证|駕駛執照|驾照|マイナンバー|운전면허|carte d.identité|carta d.identità|documento de identidad|identiteitskaart|driver.?s? licen[cs]e|P<[A-Z]{3}|身[分份]證|身份证|護照|护照|駕照|驾驶证|旅券|免許証|주민등록|여권|passeport|personalausweis|pasaporte|passaporto|passaporte|paspoort|جواز سفر|דרכון"#
        let card = #"(?i)(?:credit|debit|bank|payment) card|master\s?card|\bvisa\b|american express|unionpay|amex|valid (?:thru|through)|expiration date|card number|cardholder|cvv|cvc|信用卡|銀行卡|银行卡|クレジット|신용카드|(?:\d[ \n-]?){13,19}"#
        if s.range(of:id,options:.regularExpression) != nil { return .identity }
        if s.range(of:card,options:.regularExpression) != nil { return .card }
        return nil
    }

    mutating func inspect(_ image:CGImage,_ job:ShieldMediaJob) throws -> ShieldCovers {
        let lines = try ShieldPicture.read(image), strings = lines.map(\.string)
        let body = strings.joined(separator:"\n")
        guard body.utf16.count <= 256*1024 else { throw ShieldReadError.unreadable }
        document = document ?? Self.documentKind(body.replacingOccurrences(of:"\n",with:" "))
        var result = ShieldCovers()
        var pieces = try Self.matches(strings,job,document,&result)
        document = result.document
        let codes = VNDetectBarcodesRequest(), faces = VNDetectFaceRectanglesRequest()
        var requests:[VNRequest] = [codes]
        let coverFaces = job.faces || document != nil
        if coverFaces { requests.append(faces) }
        let plates = try strings.map(Self.plates)
        let classify = VNClassifyImageRequest()
        if !vehicle, plates.contains(where:{ !$0.isEmpty }) {
            let hint = #"(?i)\b(car|vehicle|truck|motorcycle|license plate|number plate|registration plate)\b|車牌|车牌|汽車|汽车|ナンバー|차량"#
            vehicle = body.range(of:hint,options:.regularExpression) != nil
            if !vehicle { requests.append(classify) }
        }
        try VNImageRequestHandler(cgImage:image).perform(requests)
        let labels = ["vehicle","engine_vehicle","license_plate","car","truck","bus","motorcycle","van","taxi","sportscar"]
        if classify.results?.contains(where:{ labels.contains($0.identifier) && $0.confidence >= 0.1 }) == true { vehicle = true }
        guard let barcodes = codes.results, !coverFaces || faces.results != nil else { throw ShieldReadError.unreadable }
        for code in barcodes { try result.add(code.boundingBox,.identity) }
        for face in faces.results ?? [] { try result.add(face.boundingBox,.person) }

        if vehicle {
            for (i,ranges) in plates.enumerated() {
                for range in ranges where pieces[i].insert(range).inserted { result.counts[.identity,default:0] += 1 }
            }
        }
        // A partial cover may break the original match (for example, just the first
        // half of a wrapped key disappeared). Check each previous piece at its location.
        for (i,s) in strings.enumerated() where !previous.isEmpty {
            for (word,range) in Self.words(s) {
                guard let boxes = previous[word] else { continue }
                guard let rect = try lines[i].boundingBox(for:range)?.boundingBox else { throw ShieldReadError.unreadable }
                if boxes.contains(where:{ $0.insetBy(dx:-0.005,dy:-0.005).intersects(rect) }) {
                    pieces[i].insert(NSRange(range,in:s))
                }
            }
        }
        let refine = pieces.indices.contains { i in
            pieces[i].contains { $0.length < strings[i].utf16.count }
        }
        let precise = Dictionary(grouping:refine ? Self.characterLines(image) : [],by:{ $0.string })
        for (i,line) in lines.enumerated() {
            for range in pieces[i] {
                guard let chars = Range(range,in:line.string),
                      let rect = try line.boundingBox(for:chars)?.boundingBox else { throw ShieldReadError.unreadable }
                var box = rect
                for candidate in precise[line.string] ?? [] where candidate.string.utf8.elementsEqual(line.string.utf8) {
                    if let match = Range(range,in:candidate.string), let exact = try? candidate.boundingBox(for:match)?.boundingBox,
                       rect.contains(CGPoint(x:exact.midX,y:exact.midY)), exact.height > rect.height/2 {
                        box = exact; break
                    }
                }
                try result.add(box,nil)
                let text = String(line.string[chars])
                for (word,_) in Self.words(text) { previous[word,default:[]].append(box) }
            }
        }
        return result
    }

    private static func words(_ text:String) -> [(String,Range<String.Index>)] {
        var words:[(String,Range<String.Index>)] = []
        text.enumerateSubstrings(in:text.startIndex...,options:.byWords) { word,range,_,_ in
            if let word { words.append((word.lowercased(),range)) }
        }
        return words
    }

    // Accurate recognition can return an entire word for a substring. The fast
    // detector supplies character geometry only when it agrees on the whole line.
    private static func characterLines(_ image:CGImage) -> [VNRecognizedText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        do {
            request.recognitionLanguages = try request.supportedRecognitionLanguages()
            try VNImageRequestHandler(cgImage:image).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first } ?? []
        } catch { return [] }
    }

    static func matches(_ strings:[String],_ job:ShieldMediaJob,_ document:ShieldKind?,
                        _ result:inout ShieldCovers) throws -> [Set<NSRange>] {
        // Keep one coordinate system without line separators for deduplication.
        var offsets:[Int] = [], total = 0
        for line in strings { offsets.append(total); total += line.utf16.count }
        var budget = 65536
        var spans = Set<Range<Int>>(), pieces = Array(repeating:Set<NSRange>(),count:strings.count)
        func take(_ range:Range<Int>,_ kind:ShieldKind,_ start:Int,_ end:Int,_ separator:Int) throws {
            guard range.lowerBound >= 0, !range.isEmpty, range.upperBound <= total + strings.count else {
                throw ShieldReadError.unreadable
            }
            var first:Int?, last = 0
            var low = start, high = end
            while low < high {
                let mid = (low+high)/2
                if offsets[mid] + separator*mid + strings[mid].utf16.count <= range.lowerBound { low = mid+1 }
                else { high = mid }
            }
            for i in low..<end {
                budget -= 1
                guard budget >= 0 else { throw ShieldReadError.unreadable }
                let base = offsets[i] + separator*i
                if base >= range.upperBound { break }
                let local = range.clamped(to:base..<(base + strings[i].utf16.count))
                if local.isEmpty { continue }
                pieces[i].insert(NSRange(location:local.lowerBound-base,length:local.count))
                first = first ?? local.lowerBound - separator*i
                last = local.upperBound - separator*i
            }
            if let first, spans.insert(first..<last).inserted { result.counts[kind,default:0] += 1 }
        }
        for (i,s) in strings.enumerated() {
            for f in job.find(s) {
                guard f.range.lowerBound >= 0, f.range.upperBound <= s.utf16.count else { throw ShieldReadError.unreadable }
                try take((offsets[i]+f.range.lowerBound)..<(offsets[i]+f.range.upperBound),f.kind,i,i+1,0)
            }
        }
        // A wrapped name needs a space. A wrapped email or key may need no separator.
        if strings.count > 1 {
            for join in ["\n"," ",""] {
                let joined = strings.joined(separator:join)
                for f in job.find(joined) {
                    guard f.range.upperBound <= joined.utf16.count else { throw ShieldReadError.unreadable }
                    try take(f.range,f.kind,0,strings.count,join.utf16.count)
                }
            }
        }
        result.document = document ?? [ShieldKind.identity,.card].first { result.counts[$0] != nil }
        if let kind = result.document {
            for (i,s) in strings.enumerated() {
                for r in try Self.ranges(#"\p{N}+"#,s) {
                    try take((offsets[i]+r.location)..<(offsets[i]+NSMaxRange(r)),kind,i,i+1,0)
                }
            }
        }
        return pieces
    }
}
