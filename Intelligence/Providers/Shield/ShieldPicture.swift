import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum ShieldPicture {
    static func clean(_ bytes:Data,_ job:ShieldMediaJob) throws -> ShieldMediaResult {
        var context = ShieldScene()
        return try render(bytes) { try context.inspect($0,job) }
    }

    static func render(_ bytes:Data,inspect:(CGImage)throws -> ShieldCovers) throws -> ShieldMediaResult {
        let canvas = try autoreleasepool { try decode(bytes) }
        var counts:[ShieldKind:Int] = [:]
        for pass in 0...2 {
            try Task.checkCancellation()
            let covers = try autoreleasepool {
                guard let image = canvas.makeImage() else { throw ShieldReadError.unreadable }
                return try inspect(image)
            }
            if pass > 0, covers.boxes.isEmpty {
                // The PNG is lossless. Encode only the verified, opaque pixels.
                let data = NSMutableData()
                guard let image = canvas.makeImage(),
                      let dest = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil)
                else { throw ShieldReadError.unreadable }
                CGImageDestinationAddImage(dest,image,[kCGImageDestinationEmbedThumbnail:false] as CFDictionary)
                guard CGImageDestinationFinalize(dest) else { throw ShieldReadError.unreadable }
                return .clean(AIMedia(.image,"image/png",try pixelsOnly(data as Data)),changed:true,counts:counts)
            }
            guard pass < 2 else { throw ShieldReadError.unreadable }
            counts.merge(covers.counts,uniquingKeysWith:max)
            for box in covers.boxes { try paint(box,on:canvas,retry:pass == 1) }
        }
        throw ShieldReadError.unreadable
    }

    // Even from a new bitmap ImageIO can synthesize eXIf. Keep only pixels and colour.
    private static func pixelsOnly(_ png:Data) throws -> Data {
        var p = 8, out = Data(png.prefix(8))
        while p+12 <= png.count {
            let length = png[p..<p+4].reduce(0) { ($0 << 8) | Int($1) }
            let tag = String(decoding:png[p+4..<p+8],as:UTF8.self)
            let end = p+12+length
            guard end <= png.count else { throw ShieldReadError.unreadable }
            if ["IHDR","IDAT","IEND","PLTE","tRNS","iCCP","sRGB","cHRM","gAMA","cICP"].contains(tag) {
                out.append(png[p..<end])
            }
            if tag == "IEND" { return out }
            p = end
        }
        throw ShieldReadError.unreadable
    }

    private static func decode(_ bytes:Data) throws -> CGContext {
        guard !bytes.isEmpty, bytes.count <= 128 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.jpeg,.png,.heic,.heif,.webP,.gif].contains(where:{ $0.identifier == type }),
              CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...32768).contains(w), (1...32768).contains(h), w*h <= 40_000_000
        else { throw ShieldReadError.unreadable }
        // Never trust an embedded thumbnail. ImageIO applies mirrored orientations too.
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:max(w,h),
            kCGImageSourceShouldCacheImmediately:true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              (image.width == w && image.height == h) || (image.width == h && image.height == w)
        else { throw ShieldReadError.unreadable }
        let canvas = try bitmap(image.width,image.height,wide:image.colorSpace?.isWideGamutRGB == true)
        canvas.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        return canvas
    }

    static func bitmap(_ w:Int,_ h:Int,wide:Bool = false) throws -> CGContext {
        // A known profile keeps colour without carrying an arbitrary input ICC payload.
        guard let space = CGColorSpace(name:wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
              let canvas = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:space,
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw ShieldReadError.unreadable }
        canvas.setFillColor(red:1,green:1,blue:1,alpha:1)
        canvas.fill(CGRect(x:0,y:0,width:w,height:h))
        return canvas
    }

    private static func paint(_ box:CGRect,on canvas:CGContext,retry:Bool) throws {
        let w = canvas.width, h = canvas.height
        let rect = VNImageRectForNormalizedRect(box,w,h)
        let pad = max(4,rect.height * (retry ? 0.45 : 0.14))
        let area = rect.insetBy(dx:-pad,dy:-pad).integral.intersection(CGRect(x:0,y:0,width:w,height:h))
        guard !area.isEmpty, let data = canvas.data else { throw ShieldReadError.unreadable }
        // Sample just outside the cover. Bitmap memory starts at the top, Vision starts at the bottom.
        var r = 0, g = 0, b = 0, n = 0
        func sample(_ x:Int,_ y:Int) {
            guard (0..<w).contains(x), (0..<h).contains(y) else { return }
            let pixel = data.advanced(by:(h-1-y)*canvas.bytesPerRow + 4*x).assumingMemoryBound(to:UInt8.self)
            r += Int(pixel[0]); g += Int(pixel[1]); b += Int(pixel[2]); n += 1
        }
        for i in 0..<24 {
            let x = Int(area.minX + area.width*CGFloat(i)/24), y = Int(area.minY + area.height*CGFloat(i)/24)
            sample(x,Int(area.minY)-1); sample(x,Int(area.maxY))
            sample(Int(area.minX)-1,y); sample(Int(area.maxX),y)
        }
        let scale = CGFloat(max(n,1)*255)
        canvas.setFillColor(red:CGFloat(r)/scale,green:CGFloat(g)/scale,blue:CGFloat(b)/scale,alpha:1)
        canvas.fill(area)
    }

    static func read(_ image:CGImage) throws -> [VNRecognizedText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let wanted = ["zh-Hant","zh-Hans","ja","ko","en","fr","de","es","it","pt","nl","ar","he"]
        request.recognitionLanguages = wanted.compactMap { key in
            supported.first { $0 == key || $0.hasPrefix(key + "-") }
        }
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.005
        try VNImageRequestHandler(cgImage:image).perform([request])
        guard let results = request.results, results.count <= 4096 else { throw ShieldReadError.unreadable }
        return try results.map {
            guard let text = $0.topCandidates(1).first else { throw ShieldReadError.unreadable }
            return text
        }
    }
}
