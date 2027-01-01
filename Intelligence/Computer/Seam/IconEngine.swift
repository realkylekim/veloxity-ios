import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
import Compression

struct IconParts:Sendable {
    let subject:CGImage
    let ground:IconGrounds.Ground
    let mask:CGImage
    let whole:Bool
}

private typealias Pixel = SIMD4<UInt8>
private typealias Colour = SIMD3<Float>

/// Keep straight colours for measuring and mixing. Only the drawing buffers are premultiplied.
private enum Ink {
    static func rgb(_ p:Pixel) -> Colour {
        Colour(Float(p.x),Float(p.y),Float(p.z)) / Float(max(1,p.w))
    }
    static func lab(_ rgb:Colour) -> Colour {
        func linear(_ c:Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055,2.4) }
        let r = linear(rgb.x), g = linear(rgb.y), b = linear(rgb.z)
        let l = cbrtf(0.4122215*r + 0.5363325*g + 0.0514460*b)
        let m = cbrtf(0.2119035*r + 0.6806995*g + 0.1073970*b)
        let s = cbrtf(0.0883025*r + 0.2817188*g + 0.6299787*b)
        return Colour(0.2104543*l + 0.7936178*m - 0.0040720*s,
                      1.9779985*l - 2.4285922*m + 0.4505937*s,
                      0.0259040*l + 0.7827718*m - 0.8086758*s)
    }
    static func srgb(_ lab:Colour) -> Colour {
        func cube(_ x:Float) -> Float { x*x*x }
        func transfer(_ x:Float) -> Float { min(1,max(0,x <= 0.0031308 ? 12.92*x : 1.055*pow(x,1/2.4) - 0.055)) }
        let l = cube(lab.x + 0.3963378*lab.y + 0.2158038*lab.z)
        let m = cube(lab.x - 0.1055613*lab.y - 0.0638542*lab.z)
        let s = cube(lab.x - 0.0894842*lab.y - 1.2914855*lab.z)
        return Colour(transfer(4.076742*l - 3.307712*m + 0.230970*s),
                      transfer(-1.268438*l + 2.609757*m - 0.341319*s),
                      transfer(-0.004196*l - 0.703419*m + 1.707615*s))
    }
    static func length(_ v:Colour) -> Float { sqrt(v.x*v.x + v.y*v.y + v.z*v.z) }
    static func byte(_ x:Float) -> UInt8 { UInt8(clamping:Int((255*x).rounded())) }

    /// Shift a pair together so even the nearer end stands apart from the outline.
    static func ground(_ hue:Colour,rim:Float,plate:Bool = false) -> IconGrounds.Ground {
        let chroma = hypot(hue.y,hue.z)
        let tint = chroma < 0.025 ? Colour.zero : Colour(0,hue.y,hue.z) / chroma
        func colour(_ light:Float) -> UInt32 {
            let amount = min(chroma * (plate ? 0.75 : 0.52),plate ? 0.16 : 0.105,0.65*(1-light),0.32*light)
            let rgb = srgb(Colour(light,0,0) + tint * amount)
            return UInt32(byte(rgb.x)) << 16 | UInt32(byte(rgb.y)) << 8 | UInt32(byte(rgb.z))
        }
        let light = rim <= 0.62 ? min(0.98,max(0.91,rim + 0.36)) : min(rim - 0.25,plate ? max(0.44,hue.x + 0.05) : 0.61)
        let dark = rim >= 0.48 ? min(0.39,rim - 0.25) : max(0.62,rim + 0.36)
        return .init(colour(light),colour(light-0.11),colour(dark),colour(dark-0.11))
    }
    static func seeded(_ id:String) -> IconGrounds.Ground {
        let hues:[Float] = [17,42,75,119,152,186,223,257,294,337]
        let hash = id.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        let angle = hues[Int(hash % 10)] * .pi / 180
        return ground(Colour(0.55,0.20*cos(angle),0.20*sin(angle)),rim:1,plate:true)
    }
}

enum IconEngine {
    fileprivate static let space = CGColorSpace(name:CGColorSpace.sRGB)!
    fileprivate static func canvas(_ w:Int = 512,_ h:Int = 512,alpha:Bool = false) -> CGContext {
        let format = alpha ? CGImageAlphaInfo.alphaOnly : .premultipliedLast
        return CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w * (alpha ? 1 : 4),
                         space:alpha ? CGColorSpaceCreateDeviceGray() : space,bitmapInfo:format.rawValue)!
    }

    /// Read the header first. Even a tiny PNG can ask for gigabytes of pixels.
    fileprivate static func decode(_ data:Data,chosen:Bool = false) -> CGImage? {
        let side = chosen ? 12_000 : 1024, pixels = chosen ? 50_000_000 : 1024*1024
        guard !data.isEmpty, data.count <= (chosen ? 25_000_000 : 5_000_000),
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png","public.jpeg","public.heic","public.heif","public.tiff","com.compuserve.gif","org.webmproject.webp","com.microsoft.bmp"].contains(type),
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...side).contains(w), (1...side).contains(h), w*h <= pixels else { return nil }
        let limit = chosen ? 1024 : 256
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                                      kCGImageSourceThumbnailMaxPixelSize:limit,kCGImageSourceShouldCacheImmediately:true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              (1...limit).contains(image.width), (1...limit).contains(image.height),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete else { return nil }
        return image
    }
    fileprivate static func png(_ data:Data) throws -> Data {
        let bytes = NSMutableData()
        guard let image = decode(data,chosen:true),
              let out = CGImageDestinationCreateWithData(bytes,"public.png" as CFString,1,nil) else { throw CocoaError(.fileReadCorruptFile) }
        let context = canvas(image.width,image.height)
        context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        CGImageDestinationAddImage(out,context.makeImage()!,nil)
        guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }

    static func adapt(_ data:Data) -> IconParts? {
        guard let image = decode(data) else { return nil }
        return Drawing(image).parts()
    }
    static func shape(_ data:Data,seed:String) -> IconParts? {
        guard let image = decode(data) else { return nil }
        return Drawing(image).parts(seed:seed)
    }

    /// Font glyphs are drawn into the same small working space as symbolic icons.
    static func letter(_ name:String,seed:String) -> IconParts {
        let text = String(name.unicodeScalars.prefix(32))
        let latin = (text.applyingTransform(.toLatin,reverse:false) ?? text).folding(options:.diacriticInsensitive,locale:nil)
        let letter = latin.uppercased().first { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let digits = ["zero","one","two","three","four","five","six","seven","eight","nine"]
        let glyph = letter?.wholeNumberValue.map { digits[$0] } ?? letter.map(String.init) ?? "question"
        let context = canvas(256,256)
        context.setFillColor(red:1,green:1,blue:1,alpha:1)
        if let font = CGFont("Helvetica-Bold" as CFString) {
            context.setFont(font); context.setFontSize(202)
            context.showGlyphs([font.getGlyphWithGlyphName(name:glyph as CFString)],at:[CGPoint(x:24,y:48)])
        }
        if let parts = Drawing(context.makeImage()!).parts(seed:seed) { return parts }
        context.fillEllipse(in:CGRect(x:60,y:60,width:136,height:136))
        return Drawing(context.makeImage()!).parts(seed:seed)!
    }
}

private struct Drawing {
    let w:Int, h:Int
    let pixels:[Pixel], labs:[Colour]

    init(_ image:CGImage) {
        w = image.width; h = image.height
        let context = IconEngine.canvas(w,h)
        context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        pixels = Array(UnsafeBufferPointer(start:context.data!.assumingMemoryBound(to:Pixel.self),count:w*h))
        labs = pixels.map { $0.w == 0 ? .zero : Ink.lab(Ink.rgb($0)) }
    }

    private struct Bounds {
        var left = 256, right = -1, top = 256, bottom = -1
        var area = 0.0, x = 0.0, y = 0.0
        var width:Int { right-left+1 }
        var height:Int { bottom-top+1 }
    }
    private func bounds(_ ink:[Pixel]) -> Bounds? {
        var box = Bounds()
        for i in ink.indices where ink[i].w >= 40 {
            let x = i % w, y = i / w, weight = Double(ink[i].w)/255
            box.left = min(box.left,x); box.right = max(box.right,x)
            box.top = min(box.top,y); box.bottom = max(box.bottom,y)
            box.area += weight; box.x += (Double(x)+0.5)*weight; box.y += (Double(y)+0.5)*weight
        }
        return box.area > 0 ? box : nil
    }
    private func rim(_ ink:[Pixel],_ threshold:UInt8) -> [Int] {
        ink.indices.filter { i in
            ink[i].w >= threshold && (i < w || i >= w*(h-1) || i % w == 0 || i % w == w-1 ||
                ink[i-1].w < threshold || ink[i+1].w < threshold || ink[i-w].w < threshold || ink[i+w].w < threshold)
        }
    }

    private struct Plate {
        let centre:Colour, slope:Colour, row:Float
        func at(_ y:Int) -> Colour { centre + slope * (Float(y)-row) }
    }
    /// Fit the outer colour by row so a shaded tile does not leave a stripe behind.
    private func plate(_ box:Bounds,_ edge:[Int]) -> Plate? {
        let ratio = Double(box.width)/Double(box.height), fill = box.area / Double(box.width*box.height)
        guard box.width >= 8, (0.86...1.16).contains(ratio), box.width*5 >= 4*w, box.height*5 >= 4*h,
              edge.count >= 8 else { return nil }
        if fill <= 0.82 {
            // A disc only occupies pi/4 of its box. Check its outline before allowing it.
            guard fill > 0.74, edge.allSatisfy({ i in
                let x = Double(i%w-box.left)+0.5, y = Double(i/w-box.top)+0.5
                return abs(hypot(2*x/Double(box.width)-1,2*y/Double(box.height)-1)-1) < 0.14
            }) else { return nil }
        }
        let row = Float(edge.reduce(0) { $0 + $1/w }) / Float(edge.count)
        var average = Colour.zero, moment = Colour.zero, variance:Float = 0
        for i in edge {
            let offset = Float(i/w)-row
            average += labs[i]; moment += labs[i]*offset; variance += offset*offset
        }
        let fit = Plate(centre:average/Float(edge.count),slope:moment/max(1,variance),row:row)
        let good = edge.filter { Ink.length(labs[$0]-fit.at($0/w)) < 0.055 }
        return good.count*10 >= edge.count*9 ? fit : nil
    }

    /// Start in the known background. Estimate edge coverage against nearby solid ink
    /// in the space in which the two colours were composited.
    private func separate(_ plate:Plate,_ edge:[Int],_ box:Bounds) -> [Pixel]? {
        let rows = (0..<h).map { plate.at($0) }, colours = rows.map(Ink.srgb)
        let distance = labs.indices.map { Ink.length(labs[$0]-rows[$0/w]) }
        var removed = [Bool](repeating:false,count:w*h), queue:[Int] = []
        func grow(_ i:Int) {
            guard !removed[i], pixels[i].w > 0, distance[i] <= 0.035 else { return }
            removed[i] = true; queue.append(i)
        }
        for i in edge { grow(i) }
        // The same colour inside a closed loop cannot be reached from the rim.
        for i in pixels.indices where distance[i] < 0.018 { grow(i) }
        var at = 0
        while at < queue.count {
            let i = queue[at]
            if i >= w { grow(i-w) }; if i+w < w*h { grow(i+w) }
            if i % w > 0 { grow(i-1) }; if i % w < w-1 { grow(i+1) }
            at += 1
        }
        var ink = pixels
        for i in ink.indices where pixels[i].w > 0 {
            if removed[i] { ink[i] = .zero; continue }
            let xs = max(0,i%w-2)...min(w-1,i%w+2), ys = max(0,i/w-2)...min(h-1,i/w+2)
            guard ys.contains(where:{ y in xs.contains(where:{ removed[y*w+$0] }) }) else { continue }
            let bg = colours[i/w], delta = Ink.rgb(pixels[i])-bg
            let length = Ink.length(delta)
            var solid = delta, far = length
            for y in ys {
                for x in xs where pixels[y*w+x].w >= 160 && !removed[y*w+x] {
                    let other = Ink.rgb(pixels[y*w+x])-bg, d = Ink.length(other)
                    if d > far, Ink.length(delta-other*(length/d)) < 0.065 { solid = other; far = d }
                }
            }
            let alpha = Float(pixels[i].w)/255 * length/max(0.001,far)
            let rgb = (bg+solid)*alpha
            ink[i] = Pixel(Ink.byte(rgb.x),Ink.byte(rgb.y),Ink.byte(rgb.z),Ink.byte(alpha))
        }
        guard let left = bounds(ink), left.area > box.area*0.008, left.area < box.area*0.76 else { return nil }
        return ink
    }

    /// Vote by hue and lightness. A large white wordmark should not outvote the brand colour.
    private func brand(_ ink:[Pixel]) -> Colour {
        var votes = [Float](repeating:0,count:24*5), sums = [Colour](repeating:.zero,count:votes.count)
        for i in ink.indices where ink[i].w >= 40 {
            let lab = labs[i], chroma = hypot(lab.y,lab.z)
            guard chroma > 0.025 else { continue }
            let hue = Int((atan2(lab.z,lab.y) + .pi)*12 / .pi + 0.5) % 24
            let bin = hue*5 + min(4,max(0,Int(lab.x*5))), weight = chroma * Float(ink[i].w)
            votes[bin] += weight; sums[bin] += lab*weight
        }
        let best = votes.indices.max { votes[$0] < votes[$1] }!
        return votes[best] > 0 ? sums[best]/votes[best] : .zero
    }

    func parts(seed:String? = nil) -> IconParts? {
        var ink = pixels
        for i in ink.indices where ink[i].w < 10 || (ink[i].w < 88 && labs[i].x < 0.34) { ink[i] = .zero }
        guard let original = bounds(ink) else { return nil }
        let edge = rim(ink,190)
        let base = seed == nil ? plate(original,edge) : nil
        let foreground = base.flatMap { separate($0,edge,original) }
        if let foreground { ink = foreground }
        let ground:IconGrounds.Ground
        if let seed {
            ground = Ink.seeded(seed)
            for i in ink.indices { ink[i] = Pixel(repeating:ink[i].w) }
        } else {
            let outline = rim(ink,100)
            let light = outline.reduce(Float(0)) { $0 + Ink.lab(Ink.rgb(ink[$1])).x } / Float(max(1,outline.count))
            ground = Ink.ground(base?.centre ?? brand(ink),rim:light,plate:base != nil)
        }
        // A full-bleed photo can have no single rim colour worth separating.
        let opaque = original.area >= Double(w*h)*0.98 && min(w,h)*5 >= max(w,h)*4
        let whole = base != nil || (seed == nil && opaque)
        let box = bounds(ink) ?? original, fill = whole && foreground == nil
        let rect = placement(box,fill:fill)
        let subject = render(ink,rect,fill:fill,alpha:false)
        let mask = render(seed == nil ? relief(ink,box) : ink,rect,fill:fill,alpha:true)
        return IconParts(subject:subject,ground:ground,mask:mask,whole:whole)
    }

    private func placement(_ box:Bounds,fill:Bool) -> CGRect {
        let width = Double(box.width), height = Double(box.height), side = max(width,height)
        let density = sqrt(box.area)/side
        let scale = fill ? 448/min(width,height) : min(370,389-120*density)/side
        func origin(_ centre:Double,_ low:Int,_ length:Double) -> Double {
            let middle = Double(low)+length/2
            let weight = fill ? middle : min(middle+length*0.09,max(middle-length*0.09,centre/box.area))
            return 256-weight*scale
        }
        // The first row in memory is the top of the image, the first row in Quartz is the bottom.
        return CGRect(x:origin(box.x,box.left,width),y:512-origin(box.y,box.top,height)-Double(h)*scale,
                      width:Double(w)*scale,height:Double(h)*scale)
    }

    /// Compare each pixel to the opaque ink nearby. Flat areas retain a solid silhouette.
    private func relief(_ ink:[Pixel],_ box:Bounds) -> [Pixel] {
        let stride = w+1, radius = max(2,max(box.width,box.height)/10)
        var sum = [SIMD2<Float>](repeating:.zero,count:stride*(h+1)), out = ink
        for i in ink.indices {
            let n = i + i/w + stride+1, a = Float(ink[i].w)/255
            sum[n] = SIMD2(labs[i].x*a,a) + sum[n-1] + sum[n-stride] - sum[n-stride-1]
        }
        for i in ink.indices where ink[i].w > 0 {
            let l = max(0,i%w-radius), r = min(w,i%w+radius+1)
            let t = max(0,i/w-radius)*stride, b = min(h,i/w+radius+1)*stride
            let local = sum[b+r] - sum[b+l] - sum[t+r] + sum[t+l]
            let contrast = labs[i].x - local.x/max(0.01,local.y)
            let alpha = Float(ink[i].w)/255 * max(0.16,min(1,0.94+contrast*1.8))
            out[i] = Pixel(repeating:Ink.byte(alpha))
        }
        return out
    }
    private func render(_ ink:[Pixel],_ rect:CGRect,fill:Bool,alpha:Bool) -> CGImage {
        let source = IconEngine.canvas(w,h), dest = IconEngine.canvas(alpha:alpha)
        ink.withUnsafeBytes { source.data!.copyMemory(from:$0.baseAddress!,byteCount:$0.count) }
        if fill {
            func coord(_ x:Double) -> Double { 256 + 224*copysign(pow(abs(x),2/4.8),x) }
            for n in 0..<256 {
                let angle = Double(n)*Double.pi/128, p = CGPoint(x:coord(cos(angle)),y:coord(sin(angle)))
                if n == 0 { dest.move(to:p) } else { dest.addLine(to:p) }
            }
            dest.closePath(); dest.clip()
        }
        dest.interpolationQuality = .high
        dest.draw(source.makeImage()!,in:rect)
        return dest.makeImage()!
    }
}

enum IconSource:Sendable { case pack(String), made(IconParts) }
enum IconChoice:Codable,Equatable,Sendable { case auto, pack(String), adapt, picture(String) }

/// One entry holds both layers so an interrupted write cannot mix two drawings.
private struct IconCache {
    let folder:URL
    private static let size = 17 + 512*512*5
    private static let limit = 40*1024*1024

    static func read(_ file:URL,limit:Int) -> Data? {
        guard let info = try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0, size <= limit,
              let handle = try? FileHandle(forReadingFrom:file) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount:size), bytes.count == size else { return nil }
        return bytes
    }

    /// Bound expansion to exactly two fixed-size bitmaps, even on a corrupt cache hit.
    func load(_ key:String) -> IconParts? {
        guard let file = Self.read(folder.appendingPathComponent(key),limit:Self.size+4096), file.count > 32,
              SHA256.hash(data:file.dropFirst(32)).elementsEqual(file.prefix(32)) else { return nil }
        var raw = Data(count:Self.size+1)
        let count = raw.withUnsafeMutableBytes { dst in file.withUnsafeBytes { src in
            compression_decode_buffer(dst.bindMemory(to:UInt8.self).baseAddress!,dst.count,
                                      src.bindMemory(to:UInt8.self).baseAddress!+32,src.count-32,nil,COMPRESSION_LZFSE)
        } }
        guard count == Self.size, raw[16] <= 1 else { return nil }
        let subject = IconEngine.canvas(), mask = IconEngine.canvas(alpha:true)
        let ground = raw.withUnsafeBytes { bytes in
            func colour(_ offset:Int) -> UInt32 { UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:offset,as:UInt32.self)) }
            subject.data!.copyMemory(from:bytes.baseAddress!+17,byteCount:512*512*4)
            mask.data!.copyMemory(from:bytes.baseAddress!+17+512*512*4,byteCount:512*512)
            return IconGrounds.Ground(colour(0),colour(4),colour(8),colour(12))
        }
        return IconParts(subject:subject.makeImage()!,ground:ground,mask:mask.makeImage()!,whole:raw[16] == 1)
    }
    func save(_ parts:IconParts,_ key:String) throws {
        let ground = parts.ground
        var raw = Data()
        for colour in [ground.top,ground.low,ground.darkTop,ground.darkLow] {
            withUnsafeBytes(of:colour.littleEndian) { raw.append(contentsOf:$0) }
        }
        raw.append(parts.whole ? 1 : 0)
        guard let subject = parts.subject.dataProvider?.data, let mask = parts.mask.dataProvider?.data else { return }
        raw.append(subject as Data); raw.append(mask as Data)
        guard raw.count == Self.size else { return }
        var file = Data(count:Self.size+4096)
        let count = file.withUnsafeMutableBytes { dst in raw.withUnsafeBytes { src in
            compression_encode_buffer(dst.bindMemory(to:UInt8.self).baseAddress!+32,dst.count-32,
                                      src.bindMemory(to:UInt8.self).baseAddress!,src.count,nil,COMPRESSION_LZFSE)
        } }
        guard count > 0 else { return }
        file.count = count+32
        file.replaceSubrange(0..<32,with:Data(SHA256.hash(data:file.dropFirst(32))))
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try file.write(to:folder.appendingPathComponent(key),options:.atomic)
        try trim()
    }
    private func trim() throws {
        let manager = FileManager.default, keys:Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
        let urls = try manager.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))
        var total = 0, files:[(URL,Date,Int)] = []
        for url in urls {
            guard let info = try? url.resourceValues(forKeys:keys), info.isRegularFile == true, let size = info.fileSize else { continue }
            total += size; files.append((url,info.contentModificationDate ?? .distantPast,size))
        }
        guard total > Self.limit else { return }
        for (url,_,size) in files.sorted(by:{ $0.1 < $1.1 }) {
            try manager.removeItem(at:url); total -= size
            if total <= Self.limit { break }
        }
    }
}

actor IconStore {
    static let shared = IconStore()
    static let changed = Notification.Name("IconStore.changed")
    private let home:URL, cache:IconCache
    private var memory:[String:IconParts] = [:], order:[String] = []
    private var choices:[UUID:[String:IconChoice]] = [:]

    init(support:URL = .applicationSupportDirectory,caches:URL = .cachesDirectory) {
        home = support.appending(path:"Computer/Icons",directoryHint:.isDirectory)
        cache = IconCache(folder:caches.appending(path:"DotIcons/1",directoryHint:.isDirectory))
    }
    private func folder(_ computer:UUID) -> URL { home.appendingPathComponent(computer.uuidString,isDirectory:true) }
    private func manifest(_ computer:UUID) -> URL { folder(computer).appendingPathComponent("choices.json") }
    private func picture(_ name:String,_ computer:UUID) -> URL? {
        guard let uuid = UUID(uuidString:String(name.dropLast(4))), name == uuid.uuidString + ".png" else { return nil }
        return folder(computer).appendingPathComponent(name)
    }
    func choice(_ id:String,computer:UUID) -> IconChoice {
        if choices[computer] == nil {
            let data = IconCache.read(manifest(computer),limit:4_194_304)
            choices[computer] = data.flatMap { try? JSONDecoder().decode([String:IconChoice].self,from:$0) } ?? [:]
        }
        return choices[computer]?[id] ?? .auto
    }
    func choose(_ choice:IconChoice,for id:String,computer:UUID) throws {
        let old = self.choice(id,computer:computer)
        guard old != choice else { return }
        switch choice {
        case .pack(let name):
            guard IconGrounds.all[name] != nil else { throw CocoaError(.fileReadInvalidFileName) }
        case .picture(let name):
            guard let url = picture(name,computer), let bytes = IconCache.read(url,limit:5_000_000),
                  IconEngine.decode(bytes) != nil else { throw CocoaError(.fileReadCorruptFile) }
        case .auto,.adapt: break
        }
        var next = choices[computer] ?? [:]
        next[id] = choice == .auto ? nil : choice
        let bytes = try JSONEncoder().encode(next)
        guard bytes.count <= 4_194_304 else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at:folder(computer),withIntermediateDirectories:true)
        try bytes.write(to:manifest(computer),options:.atomic)
        choices[computer] = next
        if case .picture(let name) = old, !next.values.contains(old), let file = picture(name,computer) {
            try? FileManager.default.removeItem(at:file)
        }
        notify(id)
    }
    func choose(picture data:Data,for id:String,computer:UUID) throws {
        let bytes = try IconEngine.png(data), name = UUID().uuidString + ".png"
        let url = folder(computer).appendingPathComponent(name)
        try FileManager.default.createDirectory(at:folder(computer),withIntermediateDirectories:true)
        try bytes.write(to:url,options:.atomic)
        do { try choose(.picture(name),for:id,computer:computer) }
        catch { try? FileManager.default.removeItem(at:url); throw error }
    }
    private func notify(_ id:String) {
        Task { @MainActor in NotificationCenter.default.post(name:Self.changed,object:id) }
    }
    func forget(computer:UUID) {
        _ = choice("",computer:computer)
        let old = choices.removeValue(forKey:computer) ?? [:]
        try? FileManager.default.removeItem(at:folder(computer))
        for id in old.keys { notify(id) }
    }

    func source(_ one:SeamProgram,computer:UUID) async -> IconSource {
        switch choice(one.id,computer:computer) {
        case .pack(let name) where IconGrounds.all[name] != nil: return .pack(name)
        case .picture(let name):
            if let url = picture(name,computer), let bytes = IconCache.read(url,limit:5_000_000) {
                return made(bytes,shape:false,name:one.name,id:one.id)
            }
        case .auto:
            if let name = IconPack.name(for:one) ?? IconPack.kind(of:one) { return .pack(name) }
        default: break
        }
        return made(one.icon ?? Data(),shape:one.shape,name:one.name,id:one.id)
    }
    func source(window data:Data,program:String) async -> IconSource {
        var one = SeamProgram(id:program); one.icon = data
        if let name = IconPack.name(for:one) { return .pack(name) }
        return made(data,shape:false,name:program,id:program)
    }

    /// Stay on this actor through insertion. A second request for the same picture then sees the first result.
    private func made(_ data:Data,shape:Bool,name:String,id:String) -> IconSource {
        let letter = data.isEmpty || data.count > 5_000_000
        var hash = SHA256()
        hash.update(data:[letter ? UInt8(2) : shape ? 1 : 0])
        if !letter { hash.update(data:data) }
        if shape || letter { hash.update(data:Data(id.utf8)) }
        if letter { hash.update(data:[UInt8(0)]); hash.update(data:Data(name.utf8)) }
        let key = hash.finalize().map { String(format:"%02x",$0) }.joined()
        if let hit = memory[key] { return .made(hit) }
        let parts:IconParts
        if let hit = cache.load(key) { parts = hit }
        else {
            if letter { parts = IconEngine.letter(name.isEmpty ? id : name,seed:id) }
            else if let drawing = shape ? IconEngine.shape(data,seed:id) : IconEngine.adapt(data) { parts = drawing }
            else { return made(Data(),shape:false,name:name,id:id) }
            try? cache.save(parts,key)
        }
        if order.count >= 16 { memory.removeValue(forKey:order.removeFirst()) }
        memory[key] = parts; order.append(key)
        return .made(parts)
    }
}
