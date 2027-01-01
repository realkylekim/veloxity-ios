import XCTest
import CoreGraphics
import ImageIO
@testable import Veloxity

final class IconEngineTests:XCTestCase {
    private func picture(_ side:Int = 128,_ draw:(CGContext)->Void) -> Data {
        let context = CGContext(data:nil,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,
                                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context)
        let bytes = NSMutableData(), out = CGImageDestinationCreateWithData(bytes,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(out,context.makeImage()!,nil)
        XCTAssertTrue(CGImageDestinationFinalize(out))
        return bytes as Data
    }
    private func dot(_ red:Bool = true) -> Data {
        picture { c in
            c.setFillColor(red:red ? 1 : 0,green:0,blue:red ? 0 : 1,alpha:1)
            c.fillEllipse(in:CGRect(x:78,y:14,width:28,height:28))
        }
    }
    private func bytes(_ image:CGImage) -> Data { image.dataProvider!.data! as Data }
    private func pixels(_ image:CGImage) -> [SIMD4<UInt8>] {
        bytes(image).withUnsafeBytes { Array($0.bindMemory(to:SIMD4<UInt8>.self)) }
    }
    private func store(_ root:URL) -> IconStore { IconStore(support:root,caches:root) }
    private var root:URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testProgramAndPackOrder() throws {
        var one = try XCTUnwrap(SeamProgram(.object(["id":"org.xfce.mousepad","class":"XTerm","program":"/bin/htop-3.2",
                                                   "icon":"/usr/share/pcmanfm.svg","groups":["System","Calculator"],"types":["image/png"]])))
        XCTAssertEqual(one.iconName,"/usr/share/pcmanfm.svg"); XCTAssertEqual(one.program,"/bin/htop-3.2")
        XCTAssertEqual(one.groups,["System","Calculator"]); XCTAssertEqual(one.types,["image/png"])
        XCTAssertEqual(IconPack.name(for:one),"editor")
        one = try XCTUnwrap(SeamProgram(.object(["id":"other","class":"XTerm","program":"/bin/htop-3.2","icon":"/usr/share/pcmanfm.svg"])))
        XCTAssertEqual(IconPack.name(for:one),"terminal")
        one = try XCTUnwrap(SeamProgram(.object(["id":"other","program":"htop","icon":"pcmanfm.png"])))
        XCTAssertEqual(IconPack.name(for:one),"files")
        one.classes = []; one.iconName = ""; one.program = "/bin/htop-3.2"
        XCTAssertEqual(IconPack.name(for:one),"monitor")
        one.program = #"C:\Tools\PowerShell.EXE"#
        XCTAssertEqual(IconPack.name(for:one),"terminal")
        XCTAssertEqual(IconPack.name(for:SeamProgram(id:"explorer.exe")),"files")
        XCTAssertNil(IconPack.name(for:SeamProgram(id:"notepad-plus.exe")))
        one.groups = ["Graphics","WebBrowser"]; one.types = ["application/pdf"]
        XCTAssertEqual(IconPack.kind(of:one),"browser")
        one.groups = []; XCTAssertEqual(IconPack.kind(of:one),"reader")
    }
    func testBrandKeepsItsOwnPicture() async {
        let folder = root, computer = UUID(), store = store(folder)
        var one = SeamProgram(id:"org.mozilla.firefox")
        one.icon = dot(); one.groups = ["WebBrowser"]; one.iconName = "utilities-terminal"
        XCTAssertNil(IconPack.name(for:one)); XCTAssertNil(IconPack.kind(of:one))
        guard case .made = await store.source(one,computer:computer) else { return XCTFail() }
        one.iconName = "firefox"; one.shape = true
        guard case .pack("browser") = await store.source(one,computer:computer) else { return XCTFail() }
        one.shape = false; one.icon = nil
        guard case .pack("browser") = await store.source(one,computer:computer) else { return XCTFail() }
    }
    func testWhiteInkComesOffRedPlate() throws {
        let data = picture { c in
            c.setFillColor(red:1,green:0,blue:0,alpha:1)
            c.addPath(CGPath(roundedRect:CGRect(x:4,y:4,width:120,height:120),cornerWidth:26,cornerHeight:26,transform:nil)); c.fillPath()
            c.setStrokeColor(gray:1,alpha:1); c.setLineWidth(13)
            c.move(to:CGPoint(x:36,y:62)); c.addLine(to:CGPoint(x:56,y:41)); c.addLine(to:CGPoint(x:93,y:88)); c.strokePath()
        }
        let parts = try XCTUnwrap(IconEngine.adapt(data)), top = parts.ground.top
        XCTAssertTrue(parts.whole); XCTAssertGreaterThan(top >> 16,(top >> 8 & 255)+50)
        let ink = pixels(parts.subject).filter { $0.w > 20 }
        XCTAssertGreaterThan(ink.count,10_000); XCTAssertLessThan(ink.count,90_000)
        XCTAssertTrue(ink.contains { $0.y > 248 && $0.z > 248 })
        let fringe = ink.map { Int($0.x)-Int(min($0.y,$0.z)) }.max() ?? 255
        XCTAssertLessThan(fringe,12)
    }
    func testWholePictureGetsTileCut() throws {
        for shade in [0.4,0.9] {
            let data = picture { c in
                c.setFillColor(gray:0.4,alpha:1); c.fill(CGRect(x:0,y:0,width:128,height:128))
                c.setFillColor(gray:shade,alpha:1); c.fill(CGRect(x:64,y:0,width:64,height:128))
            }
            let parts = try XCTUnwrap(IconEngine.adapt(data)), ink = pixels(parts.subject)
            XCTAssertTrue(parts.whole); XCTAssertEqual(ink[40*512+40].w,0)
            XCTAssertEqual(ink[256*512+33].w,255); XCTAssertEqual(ink[256*512+30].w,0)
        }
    }
    func testShadedPlateLeavesTheHoleInARing() throws {
        let data = picture(512) { c in
            for y in 0..<512 {
                c.setFillColor(red:0.70+CGFloat(y)/2048,green:0.06,blue:0.12,alpha:1)
                c.fill(CGRect(x:0,y:y,width:512,height:1))
            }
            c.setStrokeColor(gray:1,alpha:1); c.setLineWidth(60)
            c.strokeEllipse(in:CGRect(x:122,y:122,width:268,height:268))
        }
        let parts = try XCTUnwrap(IconEngine.adapt(data)), ink = pixels(parts.subject)
        XCTAssertTrue(parts.whole); XCTAssertEqual(ink[256*512+256].w,0)
        let ring = ink.filter { $0.w > 32 }
        XCTAssertGreaterThan(ring.count,25_000)
        XCTAssertLessThan(ring.map { Int($0.x)-Int($0.y) }.max() ?? 255,16)
    }
    func testThinInkGetsMoreRoomThanASquare() throws {
        func width(_ height:Int) throws -> Int {
            let data = picture { c in
                c.setFillColor(gray:0,alpha:0.18); c.fill(CGRect(x:0,y:0,width:125,height:115))
                c.setFillColor(gray:0,alpha:1); c.fill(CGRect(x:12,y:24,width:68,height:height))
            }
            let ink = pixels(try XCTUnwrap(IconEngine.adapt(data)).subject)
            let xs = ink.indices.filter { ink[$0].w > 128 }.map { $0%512 }
            return try XCTUnwrap(xs.max()) - XCTUnwrap(xs.min())
        }
        let compact = try width(68), thin = try width(9)
        XCTAssertTrue((250...290).contains(compact)); XCTAssertGreaterThan(thin,compact+45)
    }
    func testDrawingFindsItsOwnCentreAndSize() throws {
        let parts = try XCTUnwrap(IconEngine.adapt(dot())), ink = pixels(parts.subject)
        XCTAssertFalse(parts.whole); XCTAssertEqual(parts.subject.width,512); XCTAssertEqual(parts.subject.height,512)
        XCTAssertEqual(parts.subject.alphaInfo,.premultipliedLast); XCTAssertEqual(parts.subject.colorSpace?.name,CGColorSpace.sRGB)
        let at = ink.indices.filter { ink[$0].w > 128 }, xs = at.map { $0%512 }, ys = at.map { $0/512 }
        for axis in [xs,ys] {
            let low = try XCTUnwrap(axis.min()), high = try XCTUnwrap(axis.max())
            XCTAssertEqual((low+high)/2,255,accuracy:2); XCTAssertTrue((260...320).contains(high-low))
        }
        let blue = try XCTUnwrap(IconEngine.adapt(dot(false)))
        XCTAssertNotEqual(parts.ground.top,blue.ground.top); XCTAssertNotEqual(parts.ground.darkLow,blue.ground.darkLow)
    }
    func testShapeAndMask() throws {
        let data = picture { c in
            c.setFillColor(gray:0,alpha:1); c.fill(CGRect(x:22,y:22,width:84,height:84))
            c.setFillColor(gray:1,alpha:1); c.fill(CGRect(x:64,y:22,width:42,height:84))
        }
        let parts = try XCTUnwrap(IconEngine.adapt(data)), mask = bytes(parts.mask)
        XCTAssertEqual(parts.mask.bitsPerPixel,8); XCTAssertEqual(mask.count,512*512)
        XCTAssertGreaterThan(Int(mask[256*512+260])-Int(mask[256*512+252]),90)
        let shape = try XCTUnwrap(IconEngine.shape(data,seed:"one"))
        XCTAssertFalse(shape.whole); XCTAssertEqual(shape.ground.top,IconEngine.letter("A",seed:"one").ground.top)
        XCTAssertEqual(pixels(shape.subject)[256*512+200],SIMD4(repeating:255))
        XCTAssertEqual(bytes(shape.mask)[256*512+256],255); XCTAssertEqual(bytes(shape.mask)[0],0)
    }
    func testBadInputBecomesALetter() async {
        let store = store(root), letter = IconEngine.letter("Test",seed:"Test")
        let big = picture(1025) { $0.fill(CGRect(x:0,y:0,width:1025,height:1025)) }
        XCTAssertNotEqual(bytes(letter.mask),bytes(IconEngine.letter("B",seed:"Test").mask))
        for data in [Data(),Data([0,1,2]),big,Data(repeating:1,count:5_000_001),picture { _ in }] {
            XCTAssertNil(IconEngine.adapt(data))
            guard case .made(let parts) = await store.source(window:data,program:"Test") else { return XCTFail() }
            XCTAssertEqual(bytes(parts.subject),bytes(letter.subject)); XCTAssertEqual(parts.ground.low,letter.ground.low)
        }
    }

    func testDiskHitAndRepair() async throws {
        let folder = root, data = dot(), first = store(folder)
        async let a = first.source(window:data,program:"A")
        async let b = first.source(window:data,program:"A")
        guard case .made(let one) = await a, case .made(let two) = await b else { return XCTFail() }
        XCTAssertTrue(one.subject === two.subject)
        let manager = FileManager.default, cache = folder.appendingPathComponent("DotIcons")
        let entries = try manager.subpathsOfDirectory(atPath:cache.path).filter { $0.split(separator:"/").count == 2 }
        XCTAssertEqual(entries.count,1)
        let file = cache.appendingPathComponent(try XCTUnwrap(entries.first)), stamp = Date(timeIntervalSince1970:100)
        try manager.setAttributes([.modificationDate:stamp],ofItemAtPath:file.path)
        guard case .made(let hit) = await store(folder).source(window:data,program:"A") else { return XCTFail() }
        XCTAssertEqual(bytes(hit.subject),bytes(one.subject)); XCTAssertEqual(bytes(hit.mask),bytes(one.mask))
        XCTAssertEqual(try manager.attributesOfItem(atPath:file.path)[.modificationDate] as? Date,stamp)
        var broken = try Data(contentsOf:file); broken[broken.count-1] ^= 1; try broken.write(to:file)
        guard case .made(let repaired) = await store(folder).source(window:data,program:"A") else { return XCTFail() }
        XCTAssertEqual(bytes(repaired.subject),bytes(one.subject)); XCTAssertNotEqual(try Data(contentsOf:file),broken)
    }
    func testOldestEntryGoesFirst() async throws {
        let folder = root, manager = FileManager.default, store = store(folder)
        _ = await store.source(window:dot(),program:"A")
        let cache = folder.appendingPathComponent("DotIcons")
        let version = try XCTUnwrap(manager.contentsOfDirectory(at:cache,includingPropertiesForKeys:nil).first)
        let kept = try XCTUnwrap(manager.contentsOfDirectory(at:version,includingPropertiesForKeys:nil).first)
        let old = version.appendingPathComponent("old")
        try Data([0]).write(to:old)
        let file = try FileHandle(forWritingTo:old)
        try file.truncate(atOffset:40*1024*1024); try file.close()
        try manager.setAttributes([.modificationDate:Date(timeIntervalSince1970:100)],ofItemAtPath:old.path)
        _ = await store.source(window:dot(false),program:"A")
        XCTAssertFalse(manager.fileExists(atPath:old.path)); XCTAssertTrue(manager.fileExists(atPath:kept.path))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath:version.path).count,2)
    }
    func testChoiceAnnouncedOnMainActor() async throws {
        let changed = expectation(description:"Icon changed"), id = UUID().uuidString
        let observer = NotificationCenter.default.addObserver(forName:IconStore.changed,object:nil,queue:nil) { note in
            guard note.object as? String == id else { return }
            MainActor.assertIsolated()
            changed.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try await store(root).choose(.pack("files"),for:id,computer:UUID())
        await fulfillment(of:[changed],timeout:2)
    }
    func testOverridesStayWithTheirComputer() async throws {
        let folder = root, computer = UUID(), first = store(folder)
        var one = SeamProgram(id:"notepad.exe"); one.icon = dot()
        try await first.choose(.pack("music"),for:one.id,computer:computer)
        let second = store(folder), other = await second.choice(one.id,computer:UUID())
        XCTAssertEqual(other,.auto)
        guard case .pack("music") = await second.source(one,computer:computer) else { return XCTFail() }
        try await second.choose(.adapt,for:one.id,computer:computer)
        guard case .made = await second.source(one,computer:computer) else { return XCTFail() }
        let custom = picture(1200) { $0.fillEllipse(in:CGRect(x:200,y:200,width:800,height:800)) }
        try await second.choose(picture:custom,for:one.id,computer:computer)
        let third = store(folder)
        guard case .picture(let name) = await third.choice(one.id,computer:computer) else { return XCTFail() }
        let saved = folder.appending(path:"Computer/Icons/\(computer.uuidString)/\(name)")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(saved as CFURL,nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?,"public.png")
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source,0,nil)?.width,1024)
        do { try await third.choose(.picture("../outside.png"),for:one.id,computer:computer); XCTFail() } catch {}
        do { try await third.choose(picture:Data(),for:one.id,computer:computer); XCTFail() } catch {}
        let kept = await third.choice(one.id,computer:computer)
        XCTAssertEqual(kept,.picture(name))
        await third.forget(computer:computer)
        XCTAssertFalse(FileManager.default.fileExists(atPath:saved.path))
        let forgotten = await store(folder).choice(one.id,computer:computer)
        XCTAssertEqual(forgotten,.auto)
    }
}
