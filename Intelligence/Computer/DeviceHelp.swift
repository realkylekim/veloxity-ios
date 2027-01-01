import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct DeviceWish:Sendable {
    enum Kind:Sendable { case look(URL), style(String) }
    let computer:UUID
    let kind:Kind
    /// What the person knows the file by. Its copy here has a name of its own.
    var name = ""
}

/// Only reading words and asking the model need permission. The file manager works on its own files.
actor DeviceHelp {
    static let shared = DeviceHelp()
    @MainActor static var wish:((DeviceWish)->Bool)?
    private var last:Task<Void,Never>?
    private var looks = Looks()

    struct Looks {
        private var fetching = false
        private var ready:ContinuousClock.Instant?
        mutating func begin(_ now:ContinuousClock.Instant) -> Bool {
            guard !fetching, now >= (ready ?? now) else { return false }
            fetching = true
            return true
        }
        mutating func end(_ now:ContinuousClock.Instant) { fetching = false; ready = now + .milliseconds(700) }
    }

    /// Reserve a look on arrival so a second tap cannot open the file again after a slow transfer.
    func take(_ id:UUID,_ link:LinuxLink,_ agent:DotAgent,_ value:DotValue) {
        let before = last, method = value["method"].string
        let refused = method == "look" && !looks.begin(.now)
        last = Task {
            await before?.value
            var back:[String:DotValue] = ["id":value["id"]]
            do {
                guard !refused else { throw AgentProblem("Wait a moment before opening another file.") }
                defer { if method == "look" { looks.end(.now) } }
                if !["look","style","thumb"].contains(method) {
                    guard await MainActor.run(body:{ ComputerBook.shared[id]?.helped == true }) else { throw AgentProblem("The person has not allowed this. It can be turned on in Settings, Intelligence, Computer.") }
                }
                back["result"] = .text(String(try await work(id,link,method,value["params"]).prefix(200_000)))
            } catch { back["error"] = .text((error as? AgentProblem)?.text ?? "It did not work.") }
            _ = try? await agent.call("host.answer",.object(back))
        }
    }
    @MainActor static func show(_ request:DeviceWish) throws -> String {
        guard wish?(request) == true else { throw AgentProblem("Nobody is looking at this computer.") }
        return "ok"
    }
    private func work(_ id:UUID,_ link:LinuxLink,_ method:String,_ params:DotValue) async throws -> String {
        switch method {
        case "look":
            return try await with(link,params["path"].string,forLook:true) { file in
                try await Self.show(DeviceWish(computer:id,kind:.look(file),name:(params["path"].string as NSString).lastPathComponent))
            }
        case "style":
            let path = try LinuxLink.guestPath(params["path"].string,home:link.home)
            guard try await link.look(path)?.kind == .folder else { throw AgentProblem("This is not a folder.") }
            return try await Self.show(DeviceWish(computer:id,kind:.style(path)))
        case "thumb":
            let size = params["size"].isNone ? 128 : min(256,max(32,params["size"].int))
            return try await with(link,params["path"].string) { file in
                try await DeviceThumbnail.make(file,size:size)
            }
        case "ocr":
            return try await with(link,params["path"].string) { file in
                // Larger than this brings no more words and only costs memory.
                let form = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:4096] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(file as CFURL,nil), let image = CGImageSourceCreateThumbnailAtIndex(source,0,form) else { throw AgentProblem("This is not a picture that can be read.") }
                return await PhotoReader.words(image).joined(separator:"\n")
            }
        case "pdf":
            return try await with(link,params["path"].string) { file in
                guard let paper = PDFDocument(url:file) else { throw AgentProblem("This is not a PDF.") }
                guard !paper.isLocked else { throw AgentProblem("This PDF is locked with a password.") }
                return (0..<min(paper.pageCount,500)).compactMap { paper.page(at:$0)?.string }.joined(separator:"\n\n")
            }
        case "ask":
            let question = params["question"].string, text = params["text"].string
            guard !(question + text).isEmpty else { throw AgentProblem("Ask something.") }
            guard let answer = await HybridRuntime.aside(text.isEmpty ? question : question + "\n\n" + String(text.prefix(12_000)),limit:700), !answer.isEmpty else { throw AgentProblem("There is no model on this device that can answer now.") }
            return answer
        default: throw AgentProblem("This device does not know '\(method)'.")
        }
    }
    private func with(_ link:LinuxLink,_ path:String,forLook:Bool = false,_ body:(URL) async throws -> String) async throws -> String {
        let path = try LinuxLink.guestPath(path,home:link.home), limit:Int64 = (forLook ? 200 : 40) << 20
        guard let there = try await link.look(path), there.kind == .file else { throw AgentProblem("There is no such file.") }
        guard (0...limit).contains(there.size) else { throw AgentProblem("The file is larger than \(limit >> 20) MB.") }
        let file = Self.temporary(path)
        var handedOver = false
        defer { if !handedOver { try? FileManager.default.removeItem(at:file) } }
        try await link.fetch(path,to:file,most:limit) { _ in !Task.isCancelled }
        guard try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(there.size) else { throw AgentProblem("The file changed while it was being read.") }
        try DeviceThumbnail.check(file)
        let answer = try await body(file)
        handedOver = forLook
        return answer
    }
    /// Quick Look needs the extension. No other part of a guest name belongs in a local path.
    static func temporary(_ path:String) -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        let end = (path as NSString).pathExtension
        guard (1...32).contains(end.utf8.count), end.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return file }
        return file.appendingPathExtension(end)
    }
}

enum DeviceThumbnail {
    /// Check the original dimensions before even asking for a smaller image.
    static func check(_ file:URL) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary), let type = CGImageSourceGetType(source),
              UTType(type as String)?.conforms(to:.image) == true else { return }
        let count = CGImageSourceGetCount(source), problem = AgentProblem("This picture is too large or cannot be read.")
        guard (1...1024).contains(count) else { throw problem }
        var left = 64_000_000
        for index in 0..<count {
            guard let info = CGImageSourceCopyPropertiesAtIndex(source,index,nil) as? [CFString:Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
                  (1...32768).contains(width), (1...32768).contains(height), width * height <= left else { throw problem }
            left -= width * height
        }
    }
    static func make(_ file:URL,size:Int) async throws -> String {
        var image = await quick(file,size)
        if image == nil {
            switch FileKind.name(file.lastPathComponent) {
            case "pdf": image = page(file,size)
            case "video":
                let asset = AVURLAsset(url:file,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
                let maker = AVAssetImageGenerator(asset:asset)
                maker.appliesPreferredTrackTransform = true
                maker.maximumSize = CGSize(width:size,height:size)
                image = try? await maker.image(at:.zero).image
            default: break
            }
        }
        guard let image, let answer = fit(image,size:size) else { throw AgentProblem("There is no preview of this file.") }
        return answer
    }
    /// A late reply after cancellation must not resume a waiter twice.
    private static func quick(_ file:URL,_ size:Int) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt:file,size:CGSize(width:size,height:size),scale:1,representationTypes:.thumbnail)
        let (stream,reply) = AsyncStream<CGImage>.makeStream()
        QLThumbnailGenerator.shared.generateRepresentations(for:request) { picture,_,_ in
            if let picture, picture.type == .thumbnail { reply.yield(picture.cgImage) }
            reply.finish()
        }
        let timer = Task { try await Task.sleep(for:.seconds(12)); reply.finish() }
        defer { timer.cancel(); QLThumbnailGenerator.shared.cancel(request) }
        var next = stream.makeAsyncIterator()
        return await next.next()
    }
    private static func page(_ file:URL,_ size:Int) -> CGImage? {
        guard let paper = CGPDFDocument(file as CFURL), let page = paper.page(at:1) else { return nil }
        let box = page.getBoxRect(.cropBox), turned = page.rotationAngle % 180 != 0
        guard box.origin.x.isFinite, box.origin.y.isFinite, box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
        return draw(turned ? box.height : box.width,turned ? box.width : box.height,size) { context,rect in
            context.setFillColor(gray:1,alpha:1); context.fill(rect)
            context.concatenate(page.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true))
            context.drawPDFPage(page)
        }
    }
    private static func draw(_ width:CGFloat,_ height:CGFloat,_ size:Int,_ body:(CGContext,CGRect)->Void) -> CGImage? {
        let side = max(width,height), w = max(1,Int(width / side * CGFloat(size))), h = max(1,Int(height / side * CGFloat(size)))
        guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(context,CGRect(x:0,y:0,width:w,height:h))
        return context.makeImage()
    }
    /// Shrink noisy pictures until the whole PNG fits through the socket.
    static func fit(_ image:CGImage,size:Int) -> String? {
        var side = min(256,max(32,size),max(image.width,image.height))
        while side > 0 {
            guard let small = draw(CGFloat(image.width),CGFloat(image.height),side,{ context,rect in
                context.interpolationQuality = .high; context.draw(image,in:rect)
            }) else { return nil }
            let data = NSMutableData()
            guard let out = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { return nil }
            CGImageDestinationAddImage(out,small,nil)
            guard CGImageDestinationFinalize(out) else { return nil }
            if (data.length + 2) / 3 * 4 < 180_000 { return data.base64EncodedString() }
            side = side * 3 / 4
        }
        return nil
    }
}
