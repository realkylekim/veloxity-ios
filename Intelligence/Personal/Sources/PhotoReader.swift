import AVFoundation
import CoreLocation
import Foundation
import Photos
import SensitiveContentAnalysis
import UIKit
import Vision

/// Looks at one picture on the device: its words, what is in it, and what kind of paper it is.
enum PhotoReader {
    struct Seen:Sendable, Equatable {
        var words:[String] = []
        var labels:[String] = []
        var paper:Paper?
        var dates:[Date] = []
        var addresses:[String] = []
        var faces = 0
        /// Cards, passports and the like. Their words are never kept.
        var withheld = false
    }
    enum Paper:String,CaseIterable,Codable,Sendable { case receipt, ticket, flight, hotel, timetable, meeting, document, code }

    static func words(_ image:CGImage) async -> [String] {
        await Task.detached(priority:.utility) {
            let ask = VNRecognizeTextRequest()
            ask.recognitionLevel = .accurate
            ask.automaticallyDetectsLanguage = true
            ask.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage:image).perform([ask])
            return (ask.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string)
        }.value
    }
    static func look(_ image:CGImage) async -> Seen {
        await Task.detached(priority:.utility) {
            let text = VNRecognizeTextRequest(), scene = VNClassifyImageRequest(), codes = VNDetectBarcodesRequest(), animals = VNRecognizeAnimalsRequest(), faces = VNDetectFaceRectanglesRequest()
            text.recognitionLevel = .accurate
            text.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage:image)
            // One request that a device cannot run must not lose the others.
            for request in [text,scene,codes,animals,faces] as [VNRequest] { try? handler.perform([request]) }
            var seen = Seen()
            seen.words = (text.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string)
            seen.labels = (scene.results ?? []).filter { $0.hasMinimumPrecision(0.7,forRecall:0.2) }.prefix(14).map { $0.identifier.replacingOccurrences(of:"_",with:" ") }
            seen.labels += (animals.results ?? []).flatMap(\.labels).filter { $0.confidence > 0.6 }.map { $0.identifier.lowercased() }
            seen.labels = seen.labels.reduce(into:[]) { if !$0.contains($1) { $0.append($1) } }
            seen.faces = faces.results?.count ?? 0
            understand(&seen,codes:(codes.results ?? []).map(\.symbology))
            return seen
        }.value
    }

    /// Works from the shape of the text, so it holds in any language.
    static func understand(_ seen:inout Seen,codes:[VNBarcodeSymbology] = [],now:Date = Date()) {
        let text = seen.words.joined(separator:"\n")
        if isPrivate(text) { seen.words = []; seen.withheld = true; return }
        if let find = try? NSDataDetector(types:(NSTextCheckingResult.CheckingType.date.rawValue | NSTextCheckingResult.CheckingType.address.rawValue | NSTextCheckingResult.CheckingType.transitInformation.rawValue)) {
            for match in find.matches(in:text,range:NSRange(text.startIndex...,in:text)).prefix(24) {
                if let date = match.date { seen.dates.append(date) }
                if match.resultType == .address, let range = Range(match.range,in:text) { seen.addresses.append(text[range].replacingOccurrences(of:"\n",with:" ")) }
                if match.resultType == .transitInformation { seen.paper = .flight }
            }
        }
        func has(_ pattern:String) -> Int { (try? NSRegularExpression(pattern:pattern))?.numberOfMatches(in:text,range:NSRange(text.startIndex...,in:text)) ?? 0 }
        let money = has(#"(?m)(?:[$€£¥₩]|NT\$|USD|EUR|JPY|TWD|CNY|元|円)\s?\d[\d,.]*|\d[\d,]*[.,]\d{2}\s*$"#), clocks = has(#"\b\d{1,2}:\d{2}\b"#)
        let flight = has(#"\b(?:[A-Z]{2}|[A-Z]\d|\d[A-Z])\s?\d{2,4}\b"#) > 0 && has(#"\b[A-Z]{3}\b\s*(?:-|–|→|➔|>|✈|\n|\s)+\s*\b[A-Z]{3}\b"#) > 0
        let links = has(#"https?://\S*(?:zoom|meet|teams|webex)\S*"#), label = Set(seen.labels)
        if seen.paper == nil {
            if flight { seen.paper = .flight }
            else if label.contains("receipt") || money >= 4 && seen.words.count > 6 { seen.paper = .receipt }
            else if links > 0 && clocks > 0 { seen.paper = .meeting }
            else if seen.dates.count >= 2 && money >= 1 && !seen.addresses.isEmpty { seen.paper = .hotel }
            else if label.contains("ticket") || !codes.isEmpty && clocks > 0 && !seen.dates.isEmpty { seen.paper = .ticket }
            else if clocks >= 8 && seen.words.count > 14 { seen.paper = .timetable }
            else if codes.contains(.qr) && seen.words.count < 6 { seen.paper = .code }
            else if text.count > 420 { seen.paper = .document }
        }
        seen.dates = Array(Set(seen.dates)).sorted().filter { abs($0.timeIntervalSince(now)) < 3 * 365 * 86400 }
    }
    /// Payment cards, passports, and codes that open something.
    static func isPrivate(_ text:String) -> Bool {
        if text.range(of:#"[A-Z0-9<]{30,}"#,options:.regularExpression) != nil && text.contains("<<") { return true }
        let form = try! NSRegularExpression(pattern:#"(?:\d[ -]?){13,19}"#)
        for match in form.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            let digits = text[Range(match.range,in:text)!].compactMap(\.wholeNumberValue)
            guard (13...19).contains(digits.count), Set(digits).count > 2 else { continue }
            let sum = digits.reversed().enumerated().reduce(0) { $0 + ($1.offset % 2 == 1 ? ($1.element * 2 > 9 ? $1.element * 2 - 9 : $1.element * 2) : $1.element) }
            if sum % 10 == 0 { return true }
        }
        return false
    }

    static func image(_ asset:PHAsset,side:CGFloat = 1280) async -> CGImage? {
        let options = PHImageRequestOptions()
        // What is only in iCloud stays there until the phone has it.
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isSynchronous = false
        return await withCheckedContinuation { next in
            var open = true
            PHImageManager.default().requestImage(for:asset,targetSize:CGSize(width:side,height:side),contentMode:.aspectFit,options:options) { image,info in
                guard open, (info?[PHImageResultIsDegradedKey] as? Bool) != true else { return }
                open = false
                next.resume(returning:image?.cgImage)
            }
        }
    }
    /// A few moments of a video.
    static func frames(_ asset:PHAsset) async -> [CGImage] {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        let film = await withCheckedContinuation { next in
            PHImageManager.default().requestAVAsset(forVideo:asset,options:options) { film,_,_ in nonisolated(unsafe) let film = film; next.resume(returning:film) }
        }
        guard let film else { return [] }
        let maker = AVAssetImageGenerator(asset:film)
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width:1024,height:1024)
        var frames:[CGImage] = []
        for part in [0.1,0.5,0.9] {
            if let frame = try? await maker.image(at:CMTime(seconds:asset.duration * part,preferredTimescale:600)).image { frames.append(frame) }
        }
        return frames
    }
    /// True when the system considers the picture sensitive and the person has that check on.
    static func isSensitive(_ image:CGImage) async -> Bool {
        let check = SCSensitivityAnalyzer()
        guard check.analysisPolicy != .disabled else { return false }
        return (try? await check.analyzeImage(image).isSensitive) ?? false
    }

    static func fact(_ asset:PHAsset,_ seen:Seen) -> PersonalFact {
        let text = seen.words.joined(separator:"\n"), shot = asset.mediaSubtypes.contains(.photoScreenshot)
        let title = seen.paper != nil || shot ? seen.words.first { $0.count > 3 } ?? seen.labels.first ?? "" : seen.labels.prefix(3).joined(separator:", ")
        var fact = PersonalFact(id:"photo-" + asset.localIdentifier,kind:.photo,title:String(title.prefix(80)),detail:String(text.prefix(1500)),source:.photos)
        fact.made = asset.creationDate ?? Date(); fact.changed = asset.modificationDate ?? fact.made
        fact.starts = asset.creationDate; fact.ref = asset.localIdentifier
        if let place = asset.location?.coordinate { fact.spot = .init(name:"",latitude:place.latitude,longitude:place.longitude) }
        fact.tags = seen.labels + [asset.mediaType == .video ? "video" : "photo"] + (shot ? ["screenshot"] : []) + (seen.paper.map { [$0.rawValue] } ?? []) + (seen.faces > 0 ? ["people",seen.faces == 1 ? "portrait" : "group"] : [])
        if seen.withheld { fact.tags.append("private document"); fact.title = "" }
        return fact
    }
    /// A date in a screenshot or paper that is still to come may be something to do. It is a guess until confirmed.
    static func hints(_ photo:PersonalFact,_ seen:Seen,now:Date = Date()) -> [PersonalFact] {
        guard !seen.withheld, seen.paper != nil || photo.tags.contains("screenshot"), seen.paper != .receipt else { return [] }
        return seen.dates.filter { $0 > now }.prefix(2).enumerated().map { index,date in
            var hint = PersonalFact(id:photo.id + "-hint-\(index)",kind:[.ticket,.flight,.hotel,.meeting].contains(seen.paper) ? .event : .task,title:photo.title,detail:String(photo.detail.prefix(400)),source:.photos,standing:.guess,confidence:0.5)
            hint.starts = date; hint.ref = photo.ref; hint.tags = seen.paper.map { [$0.rawValue] } ?? []
            hint.links = [.init(to:photo.id,relation:.from)]
            if let place = seen.addresses.first { hint.tags.append(place) }
            return hint
        }
    }
}

struct PhotoSource:PersonalProvider {
    let source = PersonalSource.photos
    static func grant(_ status:PHAuthorizationStatus) -> PersonalGrant {
        switch status {
        case .authorized: .granted
        case .limited: .limited
        case .notDetermined: .notAsked
        default: .refused
        }
    }
    func grant() async -> PersonalGrant { Self.grant(PHPhotoLibrary.authorizationStatus(for:.readWrite)) }
    func ask() async -> PersonalGrant { Self.grant(await PHPhotoLibrary.requestAuthorization(for:.readWrite)) }

    /// Everything the person's choices allow, newest first.
    static func assets(_ rules:PersonalSettings.Photos) -> [PHAsset] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = rules.hidden
        options.sortDescriptors = [NSSortDescriptor(key:"creationDate",ascending:false)]
        var parts:[String] = [], values:[Any] = []
        if let since = rules.since { parts.append("creationDate >= %@"); values.append(since as NSDate) }
        if let until = rules.until { parts.append("creationDate <= %@"); values.append(until as NSDate) }
        if !rules.videos { parts.append("mediaType == %d"); values.append(PHAssetMediaType.image.rawValue) }
        if !parts.isEmpty { options.predicate = NSPredicate(format:parts.joined(separator:" AND "),argumentArray:values) }
        func list(_ result:PHFetchResult<PHAsset>) -> [PHAsset] { var all:[PHAsset] = []; all.reserveCapacity(result.count); result.enumerateObjects { asset,_,_ in all.append(asset) }; return all }
        func albums(_ ids:[String]) -> [PHAsset] {
            var all:[PHAsset] = []
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers:ids,options:nil).enumerateObjects { album,_,_ in all += list(PHAsset.fetchAssets(in:album,options:options)) }
            return all
        }
        let left = Set(rules.excluded.isEmpty ? [] : albums(rules.excluded).map(\.localIdentifier))
        var seen = Set<String>()
        return (rules.albums.isEmpty ? list(PHAsset.fetchAssets(with:options)) : albums(rules.albums)).filter { !left.contains($0.localIdentifier) && seen.insert($0.localIdentifier).inserted }
    }
    static func albums() -> [(id:String,name:String,count:Int)] {
        var found:[(String,String,Int)] = []
        for kind in [PHAssetCollectionType.smartAlbum,.album] {
            PHAssetCollection.fetchAssetCollections(with:kind,subtype:.any,options:nil).enumerateObjects { album,_,_ in
                guard album.assetCollectionSubtype != .smartAlbumAllHidden else { return }
                let count = PHAsset.fetchAssets(in:album,options:nil).count
                if count > 0 { found.append((album.localIdentifier,album.localizedTitle ?? "",count)) }
            }
        }
        return found.map { (id:$0.0,name:$0.1,count:$0.2) }
    }
}
