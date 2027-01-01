import ImageIO
import os
import UIKit
import Vision

/// Reads a picture of a conversation on the device, and keeps who said what by where the words stand.
enum ChatReader {
    struct Line:Equatable { var text:String, box:CGRect }
    /// A keyboard that uses too much memory is closed by iOS. Reading a picture needs about this much.
    static var fits:Bool { os_proc_available_memory() == 0 || os_proc_available_memory() > 90 << 20 }

    /// Decoded straight to the size that is needed, so a large screenshot is never whole in memory.
    static func small(_ data:Data,side:CGFloat = 1500) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side,kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
    }
    static func read(_ data:Data) async -> String {
        await Task.detached(priority:.userInitiated) {
            autoreleasepool {
                guard let image = small(data) else { return "" }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.automaticallyDetectsLanguage = true
                request.usesLanguageCorrection = true
                try? VNImageRequestHandler(cgImage:image).perform([request])
                // Vision counts from the bottom.
                let lines = (request.results ?? []).compactMap { found in found.topCandidates(1).first.map { Line(text:$0.string,box:CGRect(x:found.boundingBox.minX,y:1 - found.boundingBox.maxY,width:found.boundingBox.width,height:found.boundingBox.height)) } }
                return transcript(lines)
            }
        }.value
    }
    /// Messages on the right are the person's own. The clock at the top and the field at the bottom are left out.
    static func transcript(_ lines:[Line]) -> String {
        let body = lines.filter { $0.box.midY > 0.055 && $0.box.midY < 0.93 }.sorted { abs($0.box.midY - $1.box.midY) < 0.006 ? $0.box.minX < $1.box.minX : $0.box.midY < $1.box.midY }
        guard !body.isEmpty else { return "" }
        enum Side { case me, them, middle }
        func side(_ box:CGRect) -> Side {
            let left = box.minX, right = 1 - box.maxX
            if left > 0.3, right < 0.16 { return .me }
            if left < 0.24, right > 0.12 || box.width > 0.6 { return .them }
            if abs(left - right) < 0.08 { return .middle }
            return left > right ? .me : .them
        }
        var out:[(side:Side,text:String,end:CGFloat)] = []
        for line in body {
            let here = side(line.box)
            // The next line of the same bubble starts right under the one before.
            if let last = out.last, last.side == here, here != .middle, line.box.minY - last.end < line.box.height * 0.75 { out[out.count - 1].text += " " + line.text; out[out.count - 1].end = line.box.maxY }
            else { out.append((here,line.text,line.box.maxY)) }
        }
        return out.map { ($0.side == .me ? "Me: " : $0.side == .them ? "Them: " : "(") + $0.text + ($0.side == .middle ? ")" : "") }.joined(separator:"\n")
    }
    /// A picture for the app to read, removed as soon as it has.
    static var file:URL? { KeyboardShare.folder?.appending(path:"shared.jpg") }
    static func leave(_ data:Data) -> Bool {
        guard let file, let image = small(data,side:2000), let jpeg = UIImage(cgImage:image).jpegData(compressionQuality:0.8) else { return false }
        return (try? jpeg.write(to:file,options:[.atomic,.completeFileProtection])) != nil
    }
    static func take() -> Data? { defer { drop() }; return file.flatMap { try? Data(contentsOf:$0) } }
    static func drop(if really:Bool) { if really { drop() } }
    static func drop() { if let file { try? FileManager.default.removeItem(at:file) } }
}
