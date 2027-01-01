import XCTest
import CoreGraphics
import CoreText
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import Vision
@testable import Veloxity

final class ShieldMediaTests:XCTestCase {
    private func job(_ words:[String] = []) -> ShieldMediaJob {
        ShieldMediaJob(mode:.automatic,find:{ s in
            words.compactMap { word in
                guard let match = s.range(of:word,options:.caseInsensitive) else { return nil }
                let r = NSRange(match,in:s)
                return ShieldFinding(range:r.location..<NSMaxRange(r),kind:.custom,text:String(s[match]),sureness:1)
            }
        },faces:false)
    }
    private func draw(_ lines:[String],_ context:CGContext,_ size:CGFloat,_ height:CGFloat,_ font:String) {
        let face = CTFontCreateWithName(font as CFString,size,nil)
        for (i,text) in lines.enumerated() {
            let style:[NSAttributedString.Key:Any] = [NSAttributedString.Key(kCTFontAttributeName as String):face,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0,alpha:1)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:style))
            context.textPosition = CGPoint(x:size,y:height-size*(2+CGFloat(i)*1.8))
            CTLineDraw(line,context)
        }
    }
    private func picture(_ lines:[String],font:String = "Helvetica-Bold",large:Bool = false) throws -> CGImage {
        let w = large ? 4000 : 1600, h = large ? 3000 : 800
        let canvas = try XCTUnwrap(CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(red:0.83,green:0.94,blue:1,alpha:1)
        canvas.fill(CGRect(x:0,y:0,width:w,height:h))
        draw(lines,canvas,large ? 170 : 78,CGFloat(h),font)
        return try XCTUnwrap(canvas.makeImage())
    }
    private func encode(_ image:CGImage,_ type:UTType = .png,orientation:Int = 1) throws -> Data {
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output,type.identifier as CFString,1,nil))
        let tags:[CFString:Any] = [kCGImagePropertyOrientation:orientation,
            kCGImagePropertyExifDictionary:[kCGImagePropertyExifUserComment:"FAKE-EXIF-EMBER"],
            kCGImagePropertyGPSDictionary:[kCGImagePropertyGPSLatitude:11.125,kCGImagePropertyGPSLatitudeRef:"N",
                kCGImagePropertyGPSLongitude:22.75,kCGImagePropertyGPSLongitudeRef:"E"],
            kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFArtist:"FAKE-ARTIST-EMBER"],
            kCGImagePropertyIPTCDictionary:[kCGImagePropertyIPTCCaptionAbstract:"FAKE-IPTC-EMBER"],
            kCGImageDestinationEmbedThumbnail:true]
        CGImageDestinationAddImage(dest,image,tags as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return output as Data
    }
    private func source(_ data:Data) throws -> CGImageSource {
        try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil))
    }
    private func image(_ data:Data) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(source(data),0,nil))
    }
    private func properties(_ data:Data) throws -> [CFString:Any] {
        try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source(data),0,nil) as? [CFString:Any])
    }
    private func read(_ data:Data,_ language:String = "en-US") throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [language]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage:image(data)).perform([request])
        return try XCTUnwrap(request.results).compactMap { $0.topCandidates(1).first?.string }.joined(separator:" ")
    }
    private func clean(_ data:Data,_ words:[String],mime:String = "image/png") async throws -> (Data,[ShieldKind:Int]) {
        let media = AIMedia(.image,mime,data,name:"FAKE-PRIVATE.jpg")
        let result = await ShieldMediaCleaner().clean(media,job(words))
        guard case .clean(let output,let changed,let counts) = result else {
            XCTFail("Picture held"); throw ShieldReadError.unreadable
        }
        XCTAssertTrue(changed); XCTAssertEqual(output.mime,"image/png"); XCTAssertNil(output.name)
        return (output.data,counts)
    }

    // ImageIO returns the full 4000x3000 PNG as its own thumbnail. Check the actual
    // container instead: a single raster, no EXIF, preview chunks, or trailing bytes.
    private func assertNoThumbnail(_ data:Data) throws {
        XCTAssertEqual(CGImageSourceGetCount(try source(data)),1)
        XCTAssertEqual(Array(data.prefix(8)),[137,80,78,71,13,10,26,10])
        var cursor = 8, chunks:[String] = []
        while cursor+12 <= data.count {
            let n = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:cursor,as:UInt32.self).bigEndian }
            let type = String(decoding:data[cursor+4..<cursor+8],as:UTF8.self)
            XCTAssertTrue(["IHDR","IDAT","IEND","sRGB","gAMA","iCCP","cHRM","cICP"].contains(type),type)
            cursor += Int(n)+12; chunks.append(type)
            if type == "IEND" { break }
        }
        XCTAssertEqual(cursor,data.count)
        XCTAssertEqual(chunks.filter { $0 == "IHDR" }.count,1)
        XCTAssertTrue(chunks.contains("IDAT")); XCTAssertEqual(chunks.last,"IEND")
    }

    func testTwelveMegapixels() async throws {
        let jpeg = try encode(picture(["PUBLIC   EMBER   STORY","FOREST"],large:true),.jpeg)
        let tags = try properties(jpeg)
        XCTAssertNotNil(tags[kCGImagePropertyGPSDictionary]); XCTAssertNotNil(tags[kCGImagePropertyExifDictionary])
        XCTAssertTrue(try read(jpeg).contains("EMBER"))
        let start = ContinuousClock.now
        let (data,counts) = try await clean(jpeg,["EMBER"],mime:"image/jpeg")
        print("Shield 4000x3000 JPEG to PNG, including verification:",start.duration(to:.now))
        XCTAssertEqual(counts[.custom],1)
        let output = try image(data), after = try read(data)
        XCTAssertEqual(output.width,4000); XCTAssertEqual(output.height,3000)
        XCTAssertFalse(after.contains("EMBER"),after)
        for word in ["PUBLIC","STORY","FOREST"] { XCTAssertTrue(after.contains(word),after) }
        let props = try properties(data)
        for key in [kCGImagePropertyExifDictionary,kCGImagePropertyGPSDictionary,kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyTIFFDictionary,kCGImagePropertyMakerAppleDictionary] {
            XCTAssertNil(props[key],"\(key): \(String(describing:props[key]))")
        }
        for name in ["FAKE","Exif","GPSLatitude","xmpmeta","eXIf","iTXt","tEXt","zTXt"] {
            XCTAssertNil(data.range(of:Data(name.utf8)),name)
        }
        try assertNoThumbnail(data)
        // The middle of the redaction must be opaque and match the blue paper.
        let sample = try XCTUnwrap(output.cropping(to:CGRect(x:1120,y:240,width:300,height:90)))
        let check = try ShieldPicture.bitmap(sample.width,sample.height)
        check.draw(sample,in:CGRect(x:0,y:0,width:sample.width,height:sample.height))
        let pixels = try XCTUnwrap(check.data).assumingMemoryBound(to:UInt8.self)
        for i in 0..<(sample.width*sample.height) {
            guard (202...220).contains(pixels[4*i]), (229...248).contains(pixels[4*i+1]),
                  pixels[4*i+2] >= 246, pixels[4*i+3] == 255 else { return XCTFail("Unexpected fill at \(i)") }
        }
    }

    func testScriptsAndLineBreaks() async throws {
        for (font,language,secret,other) in [("PingFangTC-Semibold","zh-Hant","秘密花園","天空"),
            ("HiraginoSans-W6","ja-JP","ひまわり","あおぞら"),("AppleSDGothicNeo-Bold","ko-KR","비밀","하늘")] {
            let input = try encode(picture([secret,other],font:font))
            let before = try read(input,language)
            XCTAssertTrue(before.contains(secret),before)
            let (bytes,counts) = try await clean(input,[secret])
            let after = try read(bytes,language)
            XCTAssertEqual(counts[.custom],1,language)
            XCTAssertFalse(after.contains(secret),after); XCTAssertTrue(after.contains(other),after)
        }
        let wrapped = try encode(picture(["COPPER","FALCON","MEADOW"]))
        let (output,counts) = try await clean(wrapped,["COPPERFALCON"])
        let after = try read(output)
        XCTAssertEqual(counts[.custom],1)
        XCTAssertFalse(after.contains("COPPER") || after.contains("FALCON"),after)
        XCTAssertTrue(after.contains("MEADOW"),after)
    }

    func testHEIC() async throws {
        let data = try encode(picture(["SKY"]),.heic)
        let (bytes,_) = try await clean(data,[],mime:"image/heic")
        XCTAssertEqual(try image(bytes).width,1600)
        XCTAssertEqual(try image(bytes).height,800)
        XCTAssertEqual(CGImageSourceGetCount(try source(bytes)),1)
    }

    func testFormatsAndOrientation() async throws {
        let picture = try picture(["SKY"])
        for type in [UTType.png,.gif,.jpeg] {
            let data = try encode(picture,type,orientation:type == .jpeg ? 6 : 1)
            let (bytes,_) = try await clean(data,[],mime:type.preferredMIMEType ?? "")
            let decoded = try image(bytes)
            XCTAssertEqual(decoded.width,type == .jpeg ? 800 : 1600)
            XCTAssertEqual(decoded.height,type == .jpeg ? 1600 : 800)
            XCTAssertEqual(CGImageSourceGetCount(try source(bytes)),1)
        }
    }

    func testQRCode() async throws {
        let filter = try XCTUnwrap(CIFilter(name:"CIQRCodeGenerator"))
        filter.setValue(Data("FAKE-TICKET-7007".utf8),forKey:"inputMessage")
        let code = try XCTUnwrap(filter.outputImage?.cgImage)
        let canvas = try ShieldPicture.bitmap(640,640)
        canvas.interpolationQuality = .none
        canvas.draw(code,in:CGRect(x:90,y:90,width:460,height:460))
        let qr = try XCTUnwrap(canvas.makeImage())
        let input = try encode(qr)
        let (bytes,counts) = try await clean(input,[])
        XCTAssertEqual(counts[.identity],1)
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage:image(bytes)).perform([request])
        XCTAssertEqual(request.results?.count,0)
    }

    func testCardText() async throws {
        for heading in ["PASSPORT","CREDIT CARD"] {
            let (card,_) = try await clean(encode(picture([heading,"2468","SUNSHINE"])),[])
            let result = try read(card)
            XCTAssertFalse(result.contains(where:\.isNumber),result)
            XCTAssertTrue(result.contains("SUNSHINE"),result)
        }
    }

    func testPlateShapes() throws {
        for plate in ["ABC-1234","品川 330 あ 12-34","123가4567","京A12345","B-XY 1234","7XYZ123"] {
            XCTAssertFalse(try ShieldScene.plates(plate).isEmpty,plate)
        }
    }

    func testVehicleContext() async throws {
        for label in ["VEHICLE","PRODUCT"] {
            let (out,_) = try await clean(encode(picture([label,"ABC-1234"])),[])
            XCTAssertEqual(try read(out).contains("1234"),label == "PRODUCT")
        }
    }
}

extension ShieldMediaTests {
    func testUTF16AndWrappedRanges() throws {
        let texts = ["✨🟡 COPPER","FALCON 917","KEEP"]
        var covers = ShieldCovers()
        let parts = try ShieldScene.matches(texts,job(["COPPERFALCON","917"]),nil,&covers)
        XCTAssertEqual(parts[0],[NSRange(location:4,length:6)])
        XCTAssertEqual(parts[1],[NSRange(location:0,length:6),NSRange(location:7,length:3)])
        XCTAssertEqual(parts[2],[])
        XCTAssertEqual(covers.counts,[.custom:2])
        let invalid = ShieldMediaJob(mode:.strict,find:{ _ in
            [ShieldFinding(range:2..<Int.max,kind:.email,text:"",sureness:0)]
        },faces:false)
        XCTAssertThrowsError(try ShieldScene.matches(texts,invalid,nil,&covers))
        let card = try ShieldScene.matches(["FOO １２","1234 ٦۷"],job(),.card,&covers)
        XCTAssertEqual(card[0],[NSRange(location:4,length:2)])
        XCTAssertEqual(card[1].count,2)
        let id = ShieldMediaJob(mode:.automatic,find:{ text in
            text == "PROOF" ? [ShieldFinding(range:0..<5,kind:.identity,text:text,sureness:1)] : []
        },faces:false)
        var detected = ShieldCovers()
        let numbers = try ShieldScene.matches(["PROOF","1234"],id,nil,&detected)
        XCTAssertEqual(detected.document,.identity)
        XCTAssertEqual(numbers[1],[NSRange(location:0,length:4)])
    }

    func testRasterAndMetadataWithoutVision() throws {
        let input = try encode(picture(["PUBLIC   EMBER   STORY","FOREST"],large:true),.jpeg)
        let props = try properties(input)
        XCTAssertNotNil(props[kCGImagePropertyGPSDictionary]); XCTAssertNotNil(props[kCGImagePropertyExifDictionary])
        XCTAssertNotNil(input.range(of:Data("FAKE".utf8)))
        var passes = 0
        let start = ContinuousClock.now
        let result = try ShieldPicture.render(input) { image in
            passes += 1
            var covers = ShieldCovers()
            if passes == 1 {
                try covers.add(CGRect(x:0.23,y:0.877,width:0.18,height:0.06),.custom)
            }
            return covers
        }
        print("Shield 12 MP raster only, supplied box, no Vision:",start.duration(to:.now))
        XCTAssertEqual(passes,2)
        guard case .clean(let output,true,let counts) = result else { return XCTFail("Expected raster") }
        XCTAssertEqual(counts,[.custom:1])
        let data = output.data, decoded = try image(data)
        XCTAssertEqual(decoded.width,4000); XCTAssertEqual(decoded.height,3000)
        let tags = try properties(data)
        for key in [kCGImagePropertyExifDictionary,kCGImagePropertyGPSDictionary,kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyTIFFDictionary,kCGImagePropertyMakerAppleDictionary] {
            XCTAssertNil(tags[key],"\(key)")
        }
        for marker in ["FAKE","eXIf","Exif","xmpmeta","iTXt","tEXt","zTXt"] {
            XCTAssertNil(data.range(of:Data(marker.utf8)),marker)
        }
        try assertNoThumbnail(data)
        let region = CGRect(x:960,y:210,width:640,height:135)
        func darkPixels(_ raster:CGImage) throws -> Int {
            let crop = try XCTUnwrap(raster.cropping(to:region))
            let context = try ShieldPicture.bitmap(crop.width,crop.height)
            context.draw(crop,in:CGRect(origin:.zero,size:region.size))
            let buffer = try XCTUnwrap(context.data).assumingMemoryBound(to:UInt8.self)
            return (0..<(crop.width*crop.height)).filter { buffer[$0*4] < 160 }.count
        }
        XCTAssertGreaterThan(try darkPixels(image(input)),5000)
        XCTAssertEqual(try darkPixels(decoded),0)
    }

    func testLargerMarginAndRefusal() throws {
        let input = try encode(picture(["SUNSHINE"]))
        var calls = 0
        let box = CGRect(x:0.05,y:0.79,width:0.03,height:0.08)
        func count(_ image:CGImage) throws -> Int {
            let crop = try XCTUnwrap(image.cropping(to:CGRect(x:137,y:110,width:16,height:46)))
            let c = try ShieldPicture.bitmap(16,46)
            c.draw(crop,in:CGRect(x:0,y:0,width:16,height:46))
            let pixels = try XCTUnwrap(c.data).assumingMemoryBound(to:UInt8.self)
            return (0..<736).filter { pixels[$0*4] < 100 }.count
        }
        XCTAssertThrowsError(try ShieldPicture.render(input) { image in
            calls += 1
            if calls == 2 { XCTAssertGreaterThan(try count(image),0) }
            if calls == 3 { XCTAssertEqual(try count(image),0) }
            return ShieldCovers(boxes:[box],counts:[.custom:1])
        })
        XCTAssertEqual(calls,3)
    }

    func testRotatedAndAnimatedPixels() throws {
        let raster = try picture(["BLUE"])
        let gif = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(gif,UTType.gif.identifier as CFString,2,nil))
        CGImageDestinationAddImage(dest,raster,nil)
        CGImageDestinationAddImage(dest,try picture(["SECOND"]),nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertEqual(CGImageSourceGetCount(try source(gif as Data)),2)
        for (bytes,rotate) in [(gif as Data,false),(try encode(raster,.jpeg,orientation:6),true),(try encode(raster),false)] {
            let result = try ShieldPicture.render(bytes) { _ in ShieldCovers() }
            guard case .clean(let out,true,_) = result else { return XCTFail("No output") }
            XCTAssertEqual(CGImageSourceGetCount(try source(out.data)),1)
            XCTAssertEqual(try image(out.data).width,rotate ? 800 : 1600)
            XCTAssertEqual(try image(out.data).height,rotate ? 1600 : 800)
        }
    }

    func testBadAndHugeImages() async throws {
        let canvas = try XCTUnwrap(CGContext(data:nil,width:9000,height:4500,bitsPerComponent:8,bytesPerRow:9000,
            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue))
        let huge = try encode(XCTUnwrap(canvas.makeImage()))
        XCTAssertEqual(try properties(huge)[kCGImagePropertyPixelWidth] as? Int,9000)
        for bytes in [Data(),Data("broken".utf8),huge,huge.prefix(28)] {
            XCTAssertThrowsError(try ShieldPicture.render(bytes) { _ in XCTFail("Unexpected decode"); return ShieldCovers() })
            let result = await ShieldMediaCleaner().clean(AIMedia(.image,"image/png",bytes),job())
            guard case .unsafe(.picture) = result else { return XCTFail("Accepted bad image") }
        }
    }

    private func pdf(_ count:Int,scan:Bool = false,locked:Bool = false) throws -> Data {
        var page = CGRect(x:0,y:0,width:800,height:400)
        let output = NSMutableData(), consumer = try XCTUnwrap(CGDataConsumer(data:output))
        let options:[CFString:Any] = locked ? [kCGPDFContextOwnerPassword:"invented",kCGPDFContextUserPassword:"sample"] : [:]
        let context = try XCTUnwrap(CGContext(consumer:consumer,mediaBox:&page,options as CFDictionary))
        for i in 0..<count {
            context.beginPDFPage(nil)
            if scan && i == 1 { context.draw(try picture(["EMBER"]),in:page) }
            else { draw(["COLUMN \(i)","秘密花園"],context,40,400,"PingFangTC-Semibold") }
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    func testPDFPagesAndEncryption() async throws {
        let cleaner = ShieldMediaCleaner()
        let result = await cleaner.clean(AIMedia(.document,"application/pdf",try pdf(3)),job(["COLUMN"]))
        guard case .text(let s,let counts) = result else { return XCTFail("Expected PDF text") }
        XCTAssertTrue(counts.isEmpty)
        for i in 0...2 { XCTAssertTrue(s.contains("[Page \(i+1)]") && s.contains("COLUMN \(i)"),s) }
        XCTAssertTrue(s.contains("秘密花園"),s)
        for data in [try pdf(201),try pdf(1,locked:true),Data("%PDF-".utf8)] {
            guard case .unsafe(.document) = await cleaner.clean(AIMedia(.document,"application/pdf",data),job())
            else { return XCTFail("Accepted invalid document") }
        }
    }

    func testScannedPDF() throws {
        let data = try pdf(2,scan:true)
        XCTAssertTrue(PDFDocument(data:data)?.page(at:1)?.string?.isEmpty ?? true)
        let text = try ShieldDocument.read(AIMedia(.document,"application/pdf",data))
        XCTAssertTrue(text.contains("COLUMN 0") && text.contains("[Page 2]") && text.contains("EMBER"),text)
    }
}

extension ShieldMediaTests {
    func testWebPPixels() throws {
        // A one-colour VP8L stream. Each of the five Huffman trees has a single symbol.
        let bytes = Data([82,73,70,70,26,0,0,0,87,69,66,80,86,80,56,76,13,0,0,0,
                          47,31,195,149,0,40,96,129,10,223,255,2,0,0])
        let output = try ShieldPicture.render(bytes) { _ in ShieldCovers() }
        guard case .clean(let media,true,_) = output else { return XCTFail() }
        let decoded = try image(media.data)
        XCTAssertEqual(decoded.width,800); XCTAssertEqual(decoded.height,600)
        try assertNoThumbnail(media.data)
        let sample = try ShieldPicture.bitmap(1,1)
        sample.draw(decoded,in:CGRect(x:0,y:0,width:1,height:1))
        let pixel = try XCTUnwrap(sample.data).assumingMemoryBound(to:UInt8.self)
        for (i,value) in [64,128,240,255].enumerated() { XCTAssertEqual(Int(pixel[i]),value,accuracy:1) }
    }

    func testDocumentHints() {
        for id in ["ID CARD","駕駛執照","運転免許証","PASSPORT","여권","P<ZZZFAKE"] {
            XCTAssertEqual(ShieldScene.documentKind(id),.identity)
        }
        for card in ["CREDIT CARD","信用卡","Valid thru","0000 0000 0000 0000"] {
            XCTAssertEqual(ShieldScene.documentKind(card),.card)
        }
        XCTAssertNil(ShieldScene.documentKind("SUNSHINE 1234"))
    }

    func testInspectionFailureNeverReturnsPixels() throws {
        let data = try encode(picture(["SAMPLE"]))
        for errorAt in 1...3 {
            var calls = 0
            XCTAssertThrowsError(try ShieldPicture.render(data) { _ in
                calls += 1
                if calls == errorAt { throw ShieldReadError.unreadable }
                return ShieldCovers(boxes:[CGRect(x:0.2,y:0.5,width:0.3,height:0.2)])
            })
            XCTAssertEqual(calls,errorAt)
        }
    }
}
