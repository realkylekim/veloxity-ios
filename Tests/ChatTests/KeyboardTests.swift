import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Veloxity

@MainActor final class KeyboardTests:XCTestCase {
    private final class Field:TextTarget {
        var before = "", after = "", selected = "", marked = ""
        var capitals:UITextAutocapitalizationType = .none
        var corrects = true, sensitive = false
        func insert(_ text:String) { before += text; marked = "" }
        func deleteBackward() { if !before.isEmpty { before.removeLast() } }
        func mark(_ text:String) { marked = text }
        func unmark() { before += marked; marked = "" }
        func move(_ offset:Int) {}
        func unselect() { selected = "" }
    }
    private func words(_ mode:String,_ typed:String) throws -> [String] {
        let slang = Slang(try XCTUnwrap(KeyboardCatalog.mode(mode)))
        return slang.merge([],typed:typed).map(\.text)
    }

    func testSlangIsReadInEveryLanguage() throws {
        for language in KeyboardCatalog.languages {
            let mode = try XCTUnwrap(KeyboardCatalog.modes(language).first)
            XCTAssertTrue(Slang.languages.contains(mode.language),language)
        }
        XCTAssertTrue(Slang(try XCTUnwrap(KeyboardCatalog.mode("en-US/qwerty"))).has("LOL"))
        XCTAssertFalse(Slang(try XCTUnwrap(KeyboardCatalog.mode("en-US/qwerty")),on:false).has("lol"))
    }
    func testSlangFollowsHowEachLanguageIsTyped() throws {
        XCTAssertTrue(try words("zh-Hans-CN/pinyin","zhanv").contains("渣女"))
        // ㄓㄚ ㄋㄩˇ, the way it is typed on a Bopomofo keyboard. A vowel that is spelled two ways must not get lost.
        XCTAssertTrue(try words("zh-Hans-CN/bopomofo","ㄓㄚㄋㄩ").contains("渣女"))
        XCTAssertEqual(Slang(try XCTUnwrap(KeyboardCatalog.mode("zh-Hant-TW/cangjie"))).merge([],typed:"abcde"),[])
    }

    func testToolsFollowWhatIsThere() {
        var place = QuickTool.Place(chosen:true,text:"I will be there at noon",asks:true,access:true)
        XCTAssertEqual(QuickTool.offered(place).prefix(4),[.fix,.rewrite,.shorter,.translate])
        XCTAssertEqual(QuickTool.offered(place).last,.copy)
        place.text = "noon"
        XCTAssertEqual(QuickTool.offered(place).first,.translate)
        place.asks = false; place.access = false
        XCTAssertEqual(QuickTool.offered(place),[.letters])
        XCTAssertEqual(QuickTool.offered(.init()),[])
        XCTAssertEqual(QuickTool.offered(.init(asks:true,access:true,calendar:true,phrases:true,voice:true)),[.reply,.free,.phrases,.dictate])
    }
    func testCapitalsGoRound() {
        let en = Locale(identifier:"en")
        XCTAssertEqual(QuickTool.recase("see you",locale:en),"See You")
        XCTAssertEqual(QuickTool.recase("See You",locale:en),"SEE YOU")
        XCTAssertEqual(QuickTool.recase("SEE YOU",locale:en),"see you")
    }

    func testBalloonStaysWhereTheSystemDrawsIt() {
        let metrics = KeyMetrics(), area = CGRect(x:0,y:0,width:390,height:216)
        for x in [CGFloat(4),180,352] {
            let key = CGRect(x:x,y:3,width:34,height:44)
            let balloon = KeyBalloon(["e","è","é","ê","ë","ē"],over:key,in:area,metrics:metrics,choosing:true)
            XCTAssertGreaterThanOrEqual(balloon.frame.minY,2 - metrics.bar)
            XCTAssertGreaterThanOrEqual(balloon.frame.minX,0)
            XCTAssertLessThanOrEqual(balloon.frame.maxX,area.maxX)
            XCTAssertEqual(balloon.frame.maxY,key.maxY,accuracy:0.5)
        }
    }

    @MainActor func testPastedPictureStaysTheFileItWas() async throws {
        let still = UIGraphicsImageRenderer(size:CGSize(width:40,height:30)).image { UIColor.red.setFill(); $0.fill(CGRect(x:0,y:0,width:40,height:30)) }
        let out = NSMutableData(), target = try XCTUnwrap(CGImageDestinationCreateWithData(out,UTType.gif.identifier as CFString,3,nil))
        for _ in 0..<3 { CGImageDestinationAddImage(target,try XCTUnwrap(still.cgImage),nil) }
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for:.png,visibility:.all) { $0(still.pngData(),nil); return nil }
        provider.registerDataRepresentation(for:.gif,visibility:.all) { $0(out as Data,nil); return nil }
        let arrived = expectation(description:"file"); var file:DraftFile?
        PastedMedia.read([provider]) { file = $0; arrived.fulfill() }
        await fulfillment(of:[arrived],timeout:5)
        XCTAssertEqual(file?.mime,"image/gif")
        XCTAssertEqual(file?.bytes,out as Data)
        // Copied the way the keyboard does it, the composer offers to paste. Words stay words.
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName:board.name) }
        XCTAssertFalse(PastedMedia.waiting(board))
        board.setData(out as Data,forPasteboardType:"com.compuserve.gif")
        XCTAssertTrue(PastedMedia.waiting(board))
        board.string = "words"
        XCTAssertFalse(PastedMedia.waiting(board))
        // Sent over StarMesh it still moves; a still picture takes the usual way.
        let sent = try XCTUnwrap(MeshPhoto.moving(out as Data)), source = try XCTUnwrap(CGImageSourceCreateWithData(sent as CFData,nil))
        XCTAssertEqual(CGImageSourceGetCount(source),3)
        XCTAssertNil(MeshPhoto.moving(try XCTUnwrap(still.pngData())))
    }
    func testGiphyRequestsCarryNothingElse() throws {
        let url = try XCTUnwrap(Giphy.request(" cats & dogs + more ",from:24,language:"zh-Hant",key:"test").url)
        XCTAssertTrue(Giphy.allows(url))
        XCTAssertEqual(url.path(),"/v1/gifs/search")
        let parts = Dictionary(uniqueKeysWithValues:try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems).map { ($0.name,$0.value ?? "") })
        XCTAssertEqual(Set(parts.keys),["api_key","q","lang","limit","offset","rating","fields"])
        XCTAssertEqual(parts["q"],"cats & dogs + more")
        XCTAssertFalse(url.query(percentEncoded:true)?.contains("+") ?? true)
        XCTAssertEqual(["zh-Hant","zh-Hans","yue-Hant","pt-BR","he","fil","ka"].map(Giphy.code),["zh-TW","zh-CN","zh-TW","pt","he","tl",nil])
        XCTAssertEqual(Giphy.request("",from:0,language:"en",key:"test").url?.path(),"/v1/gifs/trending")
        XCTAssertFalse(Giphy.allows(try XCTUnwrap(URL(string:"https://giphy.com.example.org/a.gif"))))
        XCTAssertFalse(Giphy.allows(try XCTUnwrap(URL(string:"http://media.giphy.com/a.gif"))))
    }
    func testGiphyAnswersAreRead() throws {
        let item = { (id:String,host:String) in "{\"id\":\"\(id)\",\"title\":\"A cat\",\"images\":{\"fixed_width\":{\"url\":\"https://\(host)/\(id).gif\",\"webp\":\"https://\(host)/\(id).webp\",\"width\":\"200\",\"height\":\"150\"},\"downsized\":{\"url\":\"https://\(host)/\(id)-big.gif\"}}}" }
        let page = try Giphy.read(Data("{\"data\":[\(item("a","media0.giphy.com")),\(item("b","elsewhere.org"))],\"pagination\":{\"total_count\":90,\"count\":2,\"offset\":0}}".utf8),from:0)
        XCTAssertEqual(page.pictures.map(\.id),["a"])
        XCTAssertEqual(page.pictures.first?.full.lastPathComponent,"a-big.gif")
        XCTAssertEqual(page.pictures.first?.shape,CGSize(width:200,height:150))
        XCTAssertEqual(page.next,2)
        XCTAssertNil(try Giphy.read(Data("{\"data\":[],\"pagination\":{\"total_count\":0,\"count\":0}}".utf8),from:0).next)
        XCTAssertThrowsError(try Giphy.read(Data("oops".utf8),from:0))
        XCTAssertFalse(KeyboardSettings().giphy)
    }
    @MainActor func testToolsShareTheRow() {
        let strip = QuickStrip(frame:CGRect(x:0,y:0,width:300,height:38))
        strip.show([.reply,.dictate])
        XCTAssertLessThan(strip.need,300)
        strip.show([.fix,.rewrite,.shorter,.translate,.warmer,.formal,.longer])
        XCTAssertGreaterThan(strip.need,300)
    }

    func testVariantsStartByTheFinger() {
        let area = CGRect(x:0,y:0,width:390,height:216)
        for x in [CGFloat(80),316] {
            let balloon = KeyBalloon(["o","ò","ó","ô","ö","õ","ø","œ","ō"],over:CGRect(x:x,y:3,width:34,height:44),in:area,metrics:KeyMetrics(),choosing:true)
            let finger = x + 17 - balloon.frame.minX, way:CGFloat = x < 195 ? 1 : -1
            XCTAssertEqual(balloon.chosen,"ò")
            XCTAssertFalse(balloon.select(at:finger + 6))
            XCTAssertFalse(balloon.select(at:finger - 6))
            XCTAssertTrue(balloon.select(at:finger + 40 * way))
            XCTAssertEqual(balloon.chosen,"ó")
            XCTAssertTrue(balloon.select(at:finger - 40 * way))
            XCTAssertEqual(balloon.chosen,"o")
        }
        // Every letter can be reached without leaving the screen, from every key.
        for x in stride(from:CGFloat(2),through:354,by:39) {
            let list = ["u","ù","ú","û","ü","ũ","ū","ŭ","ů"], balloon = KeyBalloon(list,over:CGRect(x:x,y:3,width:34,height:44),in:area,metrics:KeyMetrics(),choosing:true)
            var met:Set<String> = [balloon.chosen ?? ""]
            for finger in stride(from:CGFloat(8),through:382,by:2) { _ = balloon.select(at:finger - balloon.frame.minX); met.insert(balloon.chosen ?? "") }
            XCTAssertTrue(met.isSuperset(of:list.dropFirst()),"\(x)")
        }
    }
    func testSpacePutsInTheMarkedWordAndNothingElse() async throws {
        var settings = KeyboardSettings(); settings.learns = false; settings.autoSwitch = false; settings.phrases = []
        for typed in ["teh","dont","becuase","tomorow","Òè","café","iPhnoe","house","oe","hel"] {
            let field = Field(), session = InputSession(mode:try XCTUnwrap(KeyboardCatalog.mode("en-US/qwerty")),settings:settings,habits:Habits(nil))
            session.target = field
            for c in typed { session.type(String(c)) }
            for _ in 0..<200 where !session.candidates.contains(where:{ $0.consumed == typed.count }) { try await Task.sleep(for:.milliseconds(10)) }
            let marked = session.candidates.first { $0.kind == .correction }?.text
            session.space()
            XCTAssertEqual(field.before,(marked ?? typed) + " ",typed)
            print("marked",typed,marked ?? "-")
            if ["Òè","café","house"].contains(typed) { XCTAssertNil(marked,typed) }
            if typed == "teh" { XCTAssertEqual(marked,"the") }
            if typed == "dont" { XCTAssertEqual(marked,"don't") }
        }
    }

    private func moving(_ frames:Int,side:Int) throws -> Data {
        let out = NSMutableData()
        let file = try XCTUnwrap(CGImageDestinationCreateWithData(out,UTType.gif.identifier as CFString,frames,nil))
        for at in 0..<frames {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let image = UIGraphicsImageRenderer(size:CGSize(width:side,height:side),format:format).image { UIColor(hue:CGFloat(at) / CGFloat(frames),saturation:1,brightness:1,alpha:1).setFill(); $0.fill(CGRect(x:0,y:0,width:side,height:side)) }
            CGImageDestinationAddImage(file,try XCTUnwrap(image.cgImage),[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:0.05]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(file))
        return out as Data
    }
    func testGifsAreKeptSmallAndMoving() throws {
        XCTAssertNil(GifShelf.fitting(try moving(1,side:80)))
        XCTAssertNil(GifShelf.fitting(Data("no picture".utf8)))
        let small = try moving(3,side:120)
        XCTAssertEqual(GifShelf.fitting(small),small)
        let made = try XCTUnwrap(GifShelf.fitting(try moving(200,side:900)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(made as CFData,nil)), count = CGImageSourceGetCount(source)
        XCTAssertLessThanOrEqual(count,90)
        XCTAssertGreaterThan(count,30)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source,0,nil)?.width,360)
        // It lasts as long as before.
        let wait = (0..<count).reduce(0.0) { sum,at in
            let all = CGImageSourceCopyPropertiesAtIndex(source,at,nil) as? [CFString:Any], gif = all?[kCGImagePropertyGIFDictionary] as? [CFString:Any]
            return sum + (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0)
        }
        XCTAssertEqual(wait,10,accuracy:1)
    }

    func testCompletionKeepsToWhatThisPersonWrites() {
        let past = ["Could you send me the slides before Monday","could you send me the slides before lunch","See you at the station"]
        XCTAssertEqual(DraftCompletion.phrase("Could you send me",past)?.hasPrefix(" the slides before"),true)
        XCTAssertNil(DraftCompletion.phrase("Tomorrow I would",past))
        XCTAssertNil(DraftCompletion.phrase("Co",past))
    }
    func testCompletionNeverTalksBack() {
        XCTAssertFalse(DraftCompletion.continues("I understand the request. I can help","Explain gravity and "))
        XCTAssertFalse(DraftCompletion.continues("how can I help you","hello "))
        XCTAssertFalse(DraftCompletion.continues("the slides","Send me the slides"))
        XCTAssertTrue(DraftCompletion.continues("the slides before Monday","Could you send me "))
        XCTAssertFalse(DraftCompletion.begun("hello"))
        XCTAssertTrue(DraftCompletion.begun("could you send "))
    }
    func testWordCompletionLeavesWholeWordsAlone() async throws {
        let decoder = WordDecoder(file:try XCTUnwrap(LexiconStore.file("en-US")),language:"en")
        XCTAssertNil(DraftCompletion.word("house",decoder))
        XCTAssertNil(DraftCompletion.word("zzqx",decoder))
        XCTAssertEqual(DraftCompletion.word("tomorr",decoder),"ow")
        let board = WordDecoder.Board(try XCTUnwrap(KeyboardCatalog.mode("en-US/qwerty")?.input.rows))
        XCTAssertNil(DraftCompletion.word("Teh",decoder,board))
        for (typed,rest) in ["tomorr":"ow","diffe":"rent","restaur":"ant","Wednes":"day","peop":"le"] {
            print("ghost",typed,DraftCompletion.word(typed,decoder,board) ?? "-",decoder.corrections(typed,board:board,previous:nil,preference:NoPreference(),limit:1).map { "\($0.text) \($0.cost)" },decoder.completions(typed,previous:nil,preference:NoPreference(),limit:1).map { "\($0.text) \($0.cost)" })
            XCTAssertEqual(DraftCompletion.word(typed,decoder,board),rest,typed)
        }
    }

    func testVoiceBarsShowTheRecording() throws {
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at:url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:16_000,channels:1))
        do {
            let file = try AVAudioFile(forWriting:url,settings:format.settings), buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16_000))
            buffer.frameLength = 16_000
            for at in 0..<16_000 { buffer.floatChannelData![0][at] = at < 8_000 ? 0 : sin(Float(at) * 0.2) * 0.5 }
            try file.write(from:buffer)
        }
        let bars = try XCTUnwrap(VoiceNote.levels(url,20))
        XCTAssertEqual(bars.count,20)
        XCTAssertLessThan(bars[..<9].max() ?? 1,0.05)
        XCTAssertGreaterThan(bars[11...].min() ?? 0,0.8)
    }

    func testTabsMoveWithTheFingerAndSettle() {
        let window = UIWindow(frame:CGRect(x:0,y:0,width:390,height:200)), tabs = GlassTabs(["One","Two","Three"])
        tabs.frame = CGRect(x:20,y:20,width:350,height:48)
        window.addSubview(tabs)
        window.isHidden = false
        tabs.layoutIfNeeded()
        var told:[Int] = []
        tabs.changed = { told.append($0) }
        tabs.buttons[2].sendActions(for:.touchUpInside)
        XCTAssertEqual(tabs.selected,2)
        XCTAssertEqual(told,[2])
        tabs.select(0,animated:true)
        XCTAssertEqual(told,[2],"Only a person's choice is reported")
        let done = expectation(description:"settled")
        DispatchQueue.main.asyncAfter(deadline:.now() + 1.6) { done.fulfill() }
        wait(for:[done],timeout:4)
        XCTAssertFalse(tabs.isMoving)
    }
}
