import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The moving pictures someone put into their keyboard. They lie in the folder the app and the keyboard share; nothing is
/// looked up anywhere.
enum GifShelf {
    static let limit = 120
    private static var folder:URL? {
        guard let folder = KeyboardShare.folder?.appending(path:"Gifs",directoryHint:.isDirectory) else { return nil }
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return folder
    }
    static func url(_ name:String) -> URL? { folder?.appending(path:name) }
    /// Newest, or used last, first.
    static var all:[String] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey]) else { return [] }
        return files.filter { $0.pathExtension == "gif" }.map { ($0.lastPathComponent,(try? $0.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }.sorted { $0.1 > $1.1 }.map(\.0)
    }
    static func used(_ name:String) { if let url = url(name) { try? FileManager.default.setAttributes([.modificationDate:Date()],ofItemAtPath:url.path) } }
    static func remove(_ name:String) { if let url = url(name) { try? FileManager.default.removeItem(at:url) } }
    static func clear() { if let folder { try? FileManager.default.removeItem(at:folder) } }

    /// Keeps a moving picture at a size that sends quickly. False for a still one, or something else.
    @discardableResult static func add(_ data:Data) -> Bool {
        guard all.count < limit, let small = fitting(data), let url = url(UUID().uuidString + ".gif") else { return false }
        return (try? small.write(to:url,options:.atomic)) != nil
    }
    static func fitting(_ data:Data,side:Int = 360,keep:Int = 3 << 20) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }
        let size = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any]
        let longest = max(size?[kCGImagePropertyPixelWidth] as? Int ?? 0,size?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        if CGImageSourceGetType(source) as String? == UTType.gif.identifier, longest <= side + 120, data.count < keep { return data }
        // Every frame, or every second or third one of a long clip.
        let step = max(1,Int((Double(count) / 90).rounded(.up))), picks = Array(stride(from:0,to:count,by:step)), out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out,UTType.gif.identifier as CFString,picks.count,nil) else { return nil }
        CGImageDestinationSetProperties(target,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        for index in picks {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source,index,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side] as CFDictionary) else { continue }
            CGImageDestinationAddImage(target,frame,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:delay(source,index) * Double(step)]] as CFDictionary)
        }
        return CGImageDestinationFinalize(target) ? out as Data : nil
    }
    private static func delay(_ source:CGImageSource,_ index:Int) -> Double {
        let all = CGImageSourceCopyPropertiesAtIndex(source,index,nil) as? [CFString:Any]
        for (group,exact,rough) in [(kCGImagePropertyGIFDictionary,kCGImagePropertyGIFUnclampedDelayTime,kCGImagePropertyGIFDelayTime),(kCGImagePropertyPNGDictionary,kCGImagePropertyAPNGUnclampedDelayTime,kCGImagePropertyAPNGDelayTime),(kCGImagePropertyWebPDictionary,kCGImagePropertyWebPUnclampedDelayTime,kCGImagePropertyWebPDelayTime)] {
            if let found = all?[group] as? [CFString:Any], let time = found[exact] as? Double ?? found[rough] as? Double, time > 0 { return max(0.02,time) }
        }
        return 0.1
    }
}
