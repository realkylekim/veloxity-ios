import SwiftUI
import XCTest
@testable import Veloxity

/// The controls over programs: what they do, and what they look like. A picture that differs from the kept one is attached to
/// the result. Delete a kept picture to have a new one made.
@MainActor final class KitTests:XCTestCase {
    private var window:UIWindow!
    override func setUp() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        window = UIWindow(windowScene:scene); window.frame = CGRect(x:0,y:0,width:390,height:700); window.rootViewController = UIViewController(); window.isHidden = false
    }
    override func tearDown() async throws { KitMenu.now?.close(false); window.isHidden = true; window = nil }

    // MARK: Looks

    private static let kept = URL(filePath:#filePath).deletingLastPathComponent().appending(path:"Snapshots",directoryHint:.isDirectory)
    private func picture(_ view:UIView,_ size:CGSize) -> UIImage {
        let form = UIGraphicsImageRendererFormat(); form.scale = 1; form.opaque = true; form.preferredRange = .standard
        return UIGraphicsImageRenderer(size:size,format:form).image { _ in view.drawHierarchy(in:CGRect(origin:.zero,size:size),afterScreenUpdates:true) }
    }
    private func bytes(_ image:UIImage) -> (all:[UInt8],wide:Int,high:Int) {
        let wide = image.cgImage!.width, high = image.cgImage!.height; var all = [UInt8](repeating:0,count:wide * high * 4)
        let room = CGContext(data:&all,width:wide,height:high,bitsPerComponent:8,bytesPerRow:wide * 4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        room.draw(image.cgImage!,in:CGRect(x:0,y:0,width:wide,height:high)); return (all,wide,high)
    }
    /// The largest difference of any field of 8 by 8 points. Edges may be a little different, a missing line may not.
    private func far(_ a:UIImage,_ b:UIImage) -> Double {
        let x = bytes(a), y = bytes(b); guard x.wide == y.wide, x.high == y.high else { return 255 }
        var most = 0.0
        for top in stride(from:0,to:x.high - 7,by:8) { for left in stride(from:0,to:x.wide - 7,by:8) {
            var sum = 0
            for row in top..<top + 8 { for at in stride(from:(row * x.wide + left) * 4,to:(row * x.wide + left + 8) * 4,by:1) where at % 4 != 3 { sum += abs(Int(x.all[at]) - Int(y.all[at])) } }
            most = max(most,Double(sum) / 192)
        } }
        return most
    }
    private func check(_ image:UIImage,_ name:String) throws {
        let file = Self.kept.appending(path:name + ".png")
        guard let old = UIImage(contentsOfFile:file.path) else {
            try FileManager.default.createDirectory(at:Self.kept,withIntermediateDirectories:true); try image.pngData()!.write(to:file); throw XCTSkip("\(name) was drawn for the first time.")
        }
        let off = far(image,UIImage(cgImage:old.cgImage!))
        if off > 24 { let one = XCTAttachment(image:image); one.name = name; one.lifetime = .keepAlways; add(one) }
        XCTAssertLessThanOrEqual(off,24,name)
    }
    private func draw(_ part:KitGallery.Part,_ dark:Bool,_ right:Bool = false) throws {
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView:KitGallery(parts:[part]).environment(\.layoutDirection,right ? .rightToLeft : .leftToRight).environment(\.locale,Locale(identifier:"en_US")).dynamicTypeSize(.large))
        window.traitOverrides.layoutDirection = right ? .rightToLeft : .leftToRight; window.rootViewController = host; host.safeAreaRegions = []
        let size = CGSize(width:390,height:min(700,ceil(host.sizeThatFits(in:CGSize(width:390,height:700)).height))); window.frame.size = size; host.view.frame = window.bounds; window.layoutIfNeeded()
        RunLoop.main.run(until:.now + 0.15)
        try check(picture(host.view,size),"kit-\(part.rawValue)-\(dark ? "dark" : "light")\(right ? "-rtl" : "")")
    }
    /// A program that asks something must not lock the person out of the computer.
    func testAQuestionOfAProgramHoldsUpOnlyThatProgram() {
        let host = UIView(frame:CGRect(x:0,y:0,width:900,height:1200)), its = CGRect(x:40,y:40,width:300,height:200)
        let ask = KitAsk.open(host,title:"Restore?",text:"",answers:[.init(title:"Yes",look:.main),.init(title:"No")],waits:{ [its] })
        ask.layoutIfNeeded()
        XCTAssertFalse(ask.accessibilityViewIsModal)
        XCTAssertNil(ask.hitTest(CGPoint(x:880,y:800),with:nil),"The controls of the computer stay in reach")
        XCTAssertNotNil(ask.hitTest(CGPoint(x:60,y:60),with:nil)); XCTAssertNotNil(ask.hitTest(CGPoint(x:450,y:600),with:nil))
        ask.close()
        let own = KitAsk.open(host,title:"Delete?",text:"",answers:[.init(title:"Yes",look:.main)]); own.layoutIfNeeded()
        XCTAssertTrue(own.accessibilityViewIsModal); XCTAssertNotNil(own.hitTest(CGPoint(x:880,y:800),with:nil)); own.close()
    }
    func testButtonsLight() throws { try draw(.buttons,false) }
    func testButtonsDark() throws { try draw(.buttons,true) }
    func testChoicesLight() throws { try draw(.choices,false) }
    func testChoicesDark() throws { try draw(.choices,true) }
    func testChoicesFromTheRight() throws { try draw(.choices,false,true) }
    func testNumbersLight() throws { try draw(.numbers,false) }
    func testNumbersDark() throws { try draw(.numbers,true) }
    func testPlacesLight() throws { try draw(.places,false) }
    func testPlacesFromTheRight() throws { try draw(.places,false,true) }
    func testWellsLight() throws { try draw(.wells,false) }
    func testWellsDark() throws { try draw(.wells,true) }
    private func list(_ dark:Bool) throws {
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let room = UIView(frame:window.bounds); window.addSubview(room)
        let page = KitMenuPage(KitGallery.menu,back:false,waits:false,most:CGSize(width:360,height:640)); page.frame = CGRect(origin:.zero,size:page.full); page.backgroundColor = TideTheme.floating.color
        room.addSubview(page); window.layoutIfNeeded(); defer { room.removeFromSuperview() }
        try check(picture(page,page.full),"kit-menu-\(dark ? "dark" : "light")")
    }
    func testMenuLight() throws { try list(false) }
    func testMenuDark() throws { try list(true) }

    // MARK: Menus

    private func open(_ page:KitPage,at from:CGRect = CGRect(x:180,y:200,width:10,height:10)) async throws -> KitMenu {
        KitMenu.open(window.rootViewController!.view,from) { page }
        try await Task.sleep(for:.milliseconds(600))
        return try XCTUnwrap(KitMenu.now)
    }
    /// The glass of a menu, where it lies in the window.
    private func glass(_ menu:KitMenu) throws -> CGRect { try XCTUnwrap(menu.subviews.first { $0 is UIVisualEffectView }).frame }
    func testAMenuStaysOnTheScreenFromEveryCorner() async throws {
        let long = KitPage(groups:[(0..<40).map { KitItem(title:"A rather long name for the line number \($0)",icon:"folder",keys:"⌃⇧\($0)") {} }])
        for at in [CGPoint(x:0,y:0),CGPoint(x:389,y:0),CGPoint(x:0,y:699),CGPoint(x:389,y:699),CGPoint(x:195,y:350)] {
            for page in [long,KitGallery.menu] {
                let menu = try await open(page,at:CGRect(origin:at,size:CGSize(width:1,height:1)))
                XCTAssertTrue(window.bounds.insetBy(dx:-0.5,dy:-0.5).contains(try glass(menu)),"\(at)"); menu.close(false)
            }
        }
    }
    func testTitlesAreNotCut() {
        let page = KitMenuPage(KitGallery.menu,back:false,waits:false,most:CGSize(width:370,height:680)); page.frame = CGRect(origin:.zero,size:page.full); page.layoutIfNeeded()
        func labels(_ view:UIView) -> [UILabel] { view.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? labels($0) } }
        let all = labels(page); XCTAssertGreaterThan(all.count,6)
        for one in all where one.numberOfLines == 1 { XCTAssertGreaterThanOrEqual(one.bounds.width + 0.5,one.sizeThatFits(CGSize(width:1000,height:100)).width,one.text ?? "") }
    }
    func testAnItemRunsOnceAndClosesTheMenu() async throws {
        var ran = 0
        let page = KitPage(groups:[[KitItem(title:"Run") { ran += 1 },KitItem(title:"Not now",off:true) { ran += 100 }]])
        var menu = try await open(page), lines = found(menu,"Run")
        XCTAssertTrue(try XCTUnwrap(lines.first).accessibilityActivate()); try await Task.sleep(for:.milliseconds(500))
        XCTAssertEqual(ran,1); XCTAssertNil(KitMenu.now)
        menu = try await open(page); lines = found(menu,"Not now"); _ = lines.first?.accessibilityActivate(); try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(ran,1)
    }
    func testWhatLiesBehindAnItemOpensInTheSamePieceAndGoesBack() async throws {
        let menu = try await open(KitGallery.menu), before = try glass(menu)
        _ = try XCTUnwrap(found(menu,"Sort by").first).accessibilityActivate(); try await Task.sleep(for:.milliseconds(700))
        XCTAssertTrue(KitMenu.now === menu); XCTAssertNotEqual(try glass(menu).size,before.size); XCTAssertFalse(found(menu,"Date").isEmpty)
        // The new page lies exactly in the glass, not where it came flying from.
        let page = try XCTUnwrap(pages(menu).last); XCTAssertEqual(page.convert(page.bounds.offsetBy(dx:-page.bounds.minX,dy:-page.bounds.minY),to:menu).minX,try glass(menu).minX,accuracy:1)
        XCTAssertTrue(menu.accessibilityPerformEscape()); try await Task.sleep(for:.milliseconds(700))
        XCTAssertTrue(KitMenu.now === menu); XCTAssertEqual(try glass(menu).width,before.width,accuracy:1)
        XCTAssertTrue(menu.accessibilityPerformEscape()); try await Task.sleep(for:.milliseconds(500)); XCTAssertNil(KitMenu.now)
    }
    private func pages(_ view:UIView) -> [KitMenuPage] { view.subviews.flatMap { ($0 as? KitMenuPage).map { [$0] } ?? pages($0) } }
    private func found(_ view:UIView,_ name:String) -> [UIView] { view.subviews.flatMap { ($0.isAccessibilityElement && $0.accessibilityLabel?.hasPrefix(name) == true ? [$0] : []) + found($0,name) } }
}
