import MapKit
import UIKit
import XCTest
@testable import Veloxity

@MainActor final class RichAnswerTests:XCTestCase {
    /// The answer as the chat draws it.
    private func draw(_ source:String,_ name:String,style:UIUserInterfaceStyle = .light,wait:Double = 0.6) async throws -> NSAttributedString {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene), host = UIViewController(), scroll = UIScrollView(), view = AnswerTextView()
        window.overrideUserInterfaceStyle = style
        window.frame = CGRect(x:0,y:0,width:412,height:900)
        window.rootViewController = host
        window.isHidden = false
        scroll.frame = window.bounds
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = TideTheme.paper.color
        host.view.addSubview(scroll)
        view.isEditable = false; view.isScrollEnabled = false; view.backgroundColor = .clear; view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        let text = MessageMarkdown.attributed(source,font:.reply(),ink:TideTheme.ink.color,mathWidth:372)
        view.attributedText = text
        scroll.addSubview(view)
        func fit() { let size = view.sizeThatFits(CGSize(width:372,height:CGFloat.infinity)); view.frame = CGRect(x:20,y:70,width:372,height:size.height); scroll.contentSize = CGSize(width:412,height:size.height + 140); window.layoutIfNeeded() }
        fit(); try await Task.sleep(for:.seconds(wait)); fit()
        // Live cards are only made for what is on screen, so it is read a page at a time.
        XCTAssertNotNil(view.textLayoutManager)
        var live = Set<String>()
        func note(_ node:UIView) { live.insert(String(describing:type(of:node))); node.subviews.forEach(note) }
        var pages:[UIImage] = [], y:CGFloat = 0
        while y < scroll.contentSize.height {
            scroll.contentOffset.y = y; window.layoutIfNeeded()
            try await Task.sleep(for:.seconds(wait)); fit()
            pages.append(UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) })
            note(view)
            y += 740
        }
        if let folder = ProcessInfo.processInfo.environment["RICH_SHOTS"] {
            let sheet = UIGraphicsImageRenderer(size:CGSize(width:420 * pages.count,height:900)).image { _ in for (index,page) in pages.enumerated() { page.draw(at:CGPoint(x:420 * index,y:0)) } }
            try sheet.pngData()?.write(to:URL(filePath:folder).appending(path:name + ".png"))
        }
        XCTAssertGreaterThan(view.frame.height,40)
        for (mark,kind) in [("```swift","CodeCard"),("\n| ","TableScroll"),("geo:","MapCard"),("wikimedia","PictureBoard"),("```chart","ChartCard"),("```mermaid","DiagramCard")] where source.contains(mark) {
            XCTAssertTrue(live.contains(kind),"\(kind) is not live: \(live.sorted())")
        }
        window.isHidden = true
        return text
    }

    func testAMisspelledTempleIsNotPutInAnotherTown() async throws {
        XCTAssertFalse(AnswerArt.fits("Kiyosu","Kiyosu Temple"))
        XCTAssertTrue(AnswerArt.fits("Beverly Hills, California","Beverly Hills"))
        let text = "Start at Kiyosu Temple (清水寺) and walk to **Gyodaiji**（高台寺） in Kyoto. " + String(repeating:"It takes one day. ",count:10)
        XCTAssertEqual(AnswerArt.original("Kiyosu Temple",in:text),"清水寺")
        XCTAssertEqual(AnswerArt.original("Gyodaiji",in:text),"高台寺")
        XCTAssertEqual(AnswerArt.original("Kyoto",in:text),"Kyoto")
        let open:(String) async -> Bool = { _ in false }
        let wrong = await AnswerArt.settle("A\n[[map: Kiyosu Temple]]",question:"",leaks:open,aside:nil)
        XCTAssertEqual(wrong,"A")
        let right = await AnswerArt.settle(text,question:"Temples in Kyoto?",leaks:open) { _ in "map: Kiyosu Temple; Gyodaiji\ncity: Kyoto" }
        let points = right.matches(of:/geo:([0-9.]+),([0-9.]+)/).map { (Double($0.1)!,Double($0.2)!) }
        print("WHOLE",right)
        for point in points { XCTAssertEqual(point.0,35.0,accuracy:0.3); XCTAssertEqual(point.1,135.77,accuracy:0.3) }
        try XCTSkipIf(points.isEmpty,"Wikipedia did not answer")
    }

    func testPicturedPlacesAreWhatTheMapShows() async throws {
        let text = "Kinkaku-ji and Fushimi Inari-taisha are both in Kyoto. " + String(repeating:"Many people visit. ",count:10)
        let whole = await AnswerArt.settle(text,question:"Where are they?",leaks:{ _ in false }) { _ in "photos: Kinkaku-ji; Fushimi Inari-taisha\nmap: Kyoto\ncity: Kyoto" }
        let points = whole.matches(of:/geo:([0-9.]+),/)
        try XCTSkipIf(points.isEmpty || AnswerArt.resting,"Wikipedia did not answer")
        print("WHOLE",whole)
        XCTAssertEqual(points.count,2)
        XCTAssertFalse(whole.contains("![Kyoto]"))
    }

    func testChineseEmphasisBesideBracketsAndPunctuation() {
        for source in ["**比弗利山莊（Beverly Hills，又譯比佛利山莊）**是洛杉磯的城市。","这是**“重点”**内容。","**注意：**請先存檔","*強調。*然後"] {
            let text = String(MessageMarkdown.render(source).characters)
            XCTAssertFalse(text.contains("*"),text)
            XCTAssertFalse(text.contains("\u{E000}"))
        }
    }
    func testWeightReachesChineseLetters() throws {
        let text = MessageMarkdown.attributed("一般 **粗體** 简体 **粗体**",font:.reply(),ink:.label), string = text.string as NSString
        func width(_ part:String,_ font:UIFont) -> CGFloat { (part as NSString).size(withAttributes:[.font:font]).width }
        let bold = try XCTUnwrap(text.attribute(.font,at:string.range(of:"粗體").location,effectiveRange:nil) as? UIFont), plain = try XCTUnwrap(text.attribute(.font,at:0,effectiveRange:nil) as? UIFont)
        func weight(_ font:UIFont,_ text:String) -> CGFloat {
            // The font that really draws the letters, after the fallback.
            let real = CTFontCreateForString(font,text as CFString,CFRange(location:0,length:(text as NSString).length))
            let traits = CTFontCopyTraits(real) as NSDictionary
            print("FONT",CTFontCopyPostScriptName(real),traits[kCTFontWeightTrait] ?? 0,CTFontCopyVariation(real) ?? [:] as CFDictionary)
            return ink(text,font)
        }
        XCTAssertGreaterThan(weight(bold,"粗體"),weight(plain,"粗體") * 1.12)
        XCTAssertGreaterThan(weight(bold,"粗体"),weight(plain,"粗体") * 1.12)
    }
    private func ink(_ text:String,_ font:UIFont) -> CGFloat {
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true; format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size:CGSize(width:90,height:40),format:format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x:0,y:0,width:90,height:40))
            (text as NSString).draw(at:CGPoint(x:4,y:4),withAttributes:[.font:font,.foregroundColor:UIColor.black])
        }
        guard let data = image.cgImage?.dataProvider?.data as Data? else { return 0 }
        return data.reduce(CGFloat(0)) { $0 + CGFloat(255 - $1) }
    }
    func testEveryFormatDraws() async throws {
        let source = """
            # 標題一 Heading
            ## 標題二 Heading
            ### 標題三 Heading
            #### 標題四
            ##### 標題五
            ###### 標題六

            **比弗利山莊（Beverly Hills）**是城市，*斜體 italic*，***粗斜***，~~刪除~~，==標記==，++底線++，H~2~O，x^2^，`code`，<kbd>⌘ K</kbd>，[連結](https://example.org)，:rocket:。

            - 第一項，這一行很長，用來看看折行之後的第二行是不是和文字對齊而不是和圓點對齊
              - 第二層 **粗**
                - 第三層
            - [x] 完成
            - [ ] 未完成

            1. 一
            2. 二
               1. 二之一

            > 引用的一段話
            > > 裡面的引用

            > [!TIP]
            > 提示內容

            > [!WARNING]
            > 警告內容

            名詞
            : 解釋

            | 名稱 | 數量 | 價格 |
            |:-----|:----:|-----:|
            | 蘋果 | 3 | $12 |
            | **香蕉** | 12 | $5 |

            公式 $E=mc^2$，以及：

            $$\\int_0^1 x^2 dx = \\frac{1}{3}$$

            ```swift
            func greet(_ name: String) -> String {
                // 註解
                return "Hello, \\(name)" + String(42)
            }
            ```

            <details><summary>更多內容</summary>

            裡面有 **Markdown**

            </details>

            ---

            有註腳的句子[^1]。

            [^1]: 註腳的內容
            """
        let text = try await draw(source,"formats")
        for mark in ["**","==","++","~~","[^","[!","<kbd>",":rocket:","<details>"] { XCTAssertFalse(text.string.contains(mark),mark) }
        _ = try await draw(source,"formats-dark",style:.dark)
    }
    func testChartsAndDiagramsDraw() async throws {
        let source = """
            ```chart
            {"type":"line","title":"Visitors","unit":"M","labels":["2021","2022","2023","2024"],"series":[{"name":"台北","values":[1.2,2.5,4.1,5.0]},{"name":"東京","values":[2.0,3.9,6.2,7.4]}]}
            ```

            ```chart
            type: pie
            title: 時間分配
            睡覺: 8
            工作: 9
            其他: 7
            ```

            ```mermaid
            flowchart TD
              A[開始] --> B{有網路?}
              B -->|有| C[搜尋]
              B -->|沒有| D[離線資料]
              C --> E[回答]
              D --> E
            ```

            ```mermaid
            sequenceDiagram
              participant U as 使用者
              participant D as Dot
              U->>D: 問題
              D-->>U: 答案
            ```
            """
        let text = try await draw(source,"charts",wait:1)
        XCTAssertFalse(text.string.contains("flowchart"))
        XCTAssertFalse(text.string.contains("series"))
    }
    func testHalfADrawingIsNotShown() {
        for part in ["Text\n\n```chart\n{\"type\":\"li","Text\n\n```mermaid\nflow"] {
            let text = MessageMarkdown.attributed(part,font:.reply(),ink:.label).string
            XCTAssertFalse(text.contains("type"),text); XCTAssertFalse(text.contains("flow"),text); XCTAssertTrue(text.contains("Text"))
        }
        for part in ["A\n[[","A\n[[pic","A\n[[pictures: Bev","A\n[[map: X]]"] { XCTAssertFalse(MessageMarkdown.attributed(part,font:.reply(),ink:.label).string.contains("["),part) }
        XCTAssertTrue(MessageMarkdown.attributed("[[Some page]]",font:.reply(),ink:.label).string.contains("Some page"))
    }
    func testWishesAreReadOutsideCodeOnly() {
        let found = AnswerArt.wishes("A\n[[pictures: Beverly Hills, California]]\n```\n[[map: X, Y]]\n```\n[[map: Getty Center, Los Angeles; Griffith Observatory]]")
        XCTAssertEqual(found.map(\.kind),[.pictures,.map])
        XCTAssertEqual(found[1].names,["Getty Center, Los Angeles","Griffith Observatory"])
        XCTAssertFalse(AnswerArt.photo("Seal of Beverly Hills.png")); XCTAssertFalse(AnswerArt.photo("A.svg")); XCTAssertTrue(AnswerArt.photo("Rodeo Drive.jpg"))
    }
    /// Uses the network: Wikipedia, Wikimedia Commons and Apple's places.
    func testRealPicturesAndPlaces() async throws {
        let source = """
            **比弗利山莊（Beverly Hills，又譯比佛利山莊）**是美國加州洛杉磯縣的一座獨立城市。

            [[pictures: Beverly Hills, California]]

            這裡有：

            - **豪宅與名人住宅**：很多演員、導演與企業家曾在這裡居住
            - **Rodeo Drive（羅迪歐大道）**：全球知名的精品購物街

            [[map: Rodeo Drive, Beverly Hills; Greystone Mansion, Beverly Hills]]

            位置就在洛杉磯西側。
            """
        let whole = await AnswerArt.settle(source,question:"比弗利山莊",leaks:{ _ in false },aside:nil)
        print("WHOLE",whole)
        try XCTSkipIf(!whole.contains("wikimedia.org"),"No connection")
        XCTAssertFalse(whole.contains("[["))
        XCTAssertTrue(whole.contains("](geo:34.0"))
        XCTAssertTrue(whole.contains("#credit="))
        _ = try await draw(whole,"rich",wait:5)
    }
    func testNothingIsPutInPlaceOfAnUnknownName() async {
        let whole = await AnswerArt.settle("Hello\n\n[[pictures: Qzxv Plonkerwitz the Ninth]]\n\nBye",question:"",leaks:{ _ in false },aside:nil)
        XCTAssertEqual(whole,"Hello\n\nBye")
        let held = await AnswerArt.settle("Hello\n[[pictures: Beverly Hills, California]]",question:"",leaks:{ _ in true },aside:nil)
        XCTAssertEqual(held,"Hello")
    }
    func testSmallModelMayOnlyNameWhatTheTextNames() async {
        let text = String(repeating:"Griffith Observatory stands above the city. ",count:6)
        let whole = await AnswerArt.settle(text,question:"Where?",leaks:{ _ in true },aside:{ _ in "photos: Eiffel Tower; Griffith Observatory\nmap: none" })
        XCTAssertFalse(whole.contains("Eiffel")); XCTAssertFalse(whole.contains("[["))
    }

    // MARK: Search engines

    func testEnginesOpenTheirResultsPage() {
        XCTAssertEqual(BrowserEngine.allCases.map(\.name),["Google","DuckDuckGo","DuckDuckGo HTML","DuckDuckGo (.onion)","Startpage","Startpage (.onion)"])
        XCTAssertEqual(BrowserEngine.google.address(for:"C++ & 咖啡").absoluteString,"https://www.google.com/search?q=C%2B%2B%20%26%20%E5%92%96%E5%95%A1")
        XCTAssertEqual(BrowserEngine.duckduckgoHTML.address(for:"a b").absoluteString,"https://html.duckduckgo.com/html/?q=a%20b")
        for engine in BrowserEngine.allCases { XCTAssertEqual(engine.onion,engine.home.host()!.hasSuffix(".onion")); XCTAssertFalse(engine.others(tor:false).contains(where:\.onion)); XCTAssertFalse(engine.others(tor:true).contains(.google)) }
    }
    func testOldSettingsKeepEverythingElse() throws {
        let old = #"{"mode":2,"allow":["a.org"],"block":[],"onlyAllowed":true,"secret":false,"keeps":true,"cookies":true,"scripts":true,"scriptless":[],"downloads":"never","engine":"bing","dots":{},"seconds":120,"steps":20}"#
        var set = try JSONDecoder().decode(BrowserSettings.self,from:Data(old.utf8))
        XCTAssertEqual(set.engine,.duckduckgo); XCTAssertEqual(set.allow,["a.org"]); XCTAssertEqual(set.steps,20); XCTAssertEqual(set.downloads,.never); XCTAssertFalse(set.throughTor)
        set.engine = .startpageOnion
        XCTAssertTrue(set.throughTor)
        XCTAssertEqual(try JSONDecoder().decode(BrowserSettings.self,from:JSONEncoder().encode(set)),set)
    }
    func testNothingLoadsBeforeTorIsReady() async throws {
        let set = URLSessionConfiguration.ephemeral
        set.proxyConfigurations = NetGate.shared.proxies(for:"test",tor:true)
        try XCTSkipIf(TorLink.shared.phase == .ready)
        do { _ = try await URLSession(configuration:set).data(from:URL(string:"https://example.org")!); XCTFail("It went out without Tor.") } catch {}
        XCTAssertEqual(TorLine.progress("250-status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=45 TAG=x"),45)
        XCTAssertEqual(TorLine.port("250-net/listeners/socks=\"127.0.0.1:53211\""),53211)
    }
}

@MainActor final class LongPressTests:XCTestCase {
    /// The lifted copy is made by a factory that runs no Swift initialiser. It once crashed on a stored list.
    func testLiftedAnswerLaysOutWithQuotes() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene); window.isHidden = false
        for text in ["Plain answer","> A quote\n\n> [!TIP]\n> A note\n\nand more","**粗體** text\n\n```swift\nlet a = 1\n```"] {
            let lifted = LiftedMessage(turn:LocalTurn(role:"assistant",content:text),size:CGSize(width:320,height:200))
            window.addSubview(lifted)
            lifted.frame = CGRect(x:20,y:120,width:320,height:200)
            lifted.setNeedsLayout(); window.layoutIfNeeded()
            lifted.removeFromSuperview()
        }
        window.isHidden = true
    }
    /// The page can be pushed aside by the sidebar. The menu stays beside what was pressed.
    func testMenuStaysWithItsSourceWhenThePageIsMoved() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene), host = UIViewController(), row = UIView()
        window.rootViewController = host; window.isHidden = false; window.layoutIfNeeded()
        host.view.addSubview(row)
        row.frame = CGRect(x:-280,y:300,width:260,height:44)
        host.view.transform = CGAffineTransform(translationX:300,y:0)
        let menu = try XCTUnwrap(PeekMenu.present(.init(source:row,items:[PaletteItem("Pin"){}])))
        XCTAssertTrue(menu.superview === window)
        XCTAssertEqual(menu.frame,window.bounds)
        menu.removeFromSuperview(); window.isHidden = true
    }
}
