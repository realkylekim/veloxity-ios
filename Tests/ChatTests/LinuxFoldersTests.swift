import CryptoKit
import ImageIO
import XCTest
@testable import Veloxity

final class LinuxFoldersTests:XCTestCase {
    private let home = "/home/dot"

    func testFoldersAcrossReadsAndBrokenLines() throws {
        let png = try preview(32), name = "-It's\nhere"
        let first:DotValue = ["name":.text(name),"icon":"","png":.text(png.base64EncodedString()),"hue":"lime","sign":"star","label":"Desk"]
        let next:DotValue = ["name":"Projects","icon":"folder-projects","png":.none,"label":"-"]
        var reader = FolderFace.Reader()
        let bytes = Data((first.line + "\n{bad\n{}\n{\"name\":\"../out\"}\n").utf8)
        reader.add(bytes.prefix(11)); reader.add(bytes.dropFirst(11))
        reader.add(Data(repeating:65,count:540_001))
        reader.add(Data(("\n" + next.line + "\n").utf8))
        XCTAssertEqual(reader.faces.count,2)
        XCTAssertEqual(reader.faces[name]?.look,FolderLook(hue:"lime",sign:"star",label:"Desk"))
        XCTAssertEqual(reader.faces[name]?.picture,png)
        XCTAssertEqual(reader.faces["Projects"]?.icon,"folder-projects")
        XCTAssertEqual(reader.faces["Projects"]?.look,FolderLook())
    }
    func testUntrustedFieldsStayOutOfThePicture() throws {
        let row:DotValue = ["name":"One","hue":"pink","sign":"../lock","icon":"/tmp/icon","png":"YWJj"]
        var reader = FolderFace.Reader()
        reader.add(Data((row.line + "\n").utf8))
        let face = try XCTUnwrap(reader.faces["One"])
        XCTAssertEqual(face.look,FolderLook()); XCTAssertEqual(face.icon,""); XCTAssertNil(face.picture)
        XCTAssertFalse(FolderFace.png(try preview(64),side:32))
    }
    func testANameIsOneArgument() throws {
        let folder = "-a 'quote'\n$(echo x); echo $HOME", label = "'; echo $HOME"
        let look = FolderLook(hue:"blue",sign:"game",label:label)
        for path in [folder,"~/" + folder,home + "/" + folder] {
            XCTAssertEqual(ShellWords.parts(try look.command(path,home:home)),[["dot-shell","folder",home + "/" + folder,"blue","game",label]])
        }
        XCTAssertEqual(ShellWords.parts(try FolderLook(label:"-").command("-",home:home)),[["dot-shell","folder",home + "/-","-","-","-"]])
        XCTAssertEqual(ShellWords.parts(try look.command("x\n",home:home)).first?[2],home + "/x\n/.")
        XCTAssertEqual(try LinuxLink.guestPath("~",home:home),home)
        XCTAssertThrowsError(try look.command("a\0b",home:home))
        XCTAssertThrowsError(try look.command(String(repeating:"x",count:4096),home:home))
    }
    func testAnApostropheWithAnAccentCannotEndTheArgument() {
        let word = "x'\u{301}; echo x"
        if let command = try? FolderLook(hue:"blue",label:word).command(word,home:home) {
            XCTAssertEqual(command,"dot-shell folder '/home/dot/x'\\''\u{301}; echo x' 'blue' '-' 'x'\\''\u{301}; echo x'")
        }
        if !ShellWords.quote(word).contains("'\\'") {
            XCTAssertThrowsError(try LinuxLink.guestPath(word,home:home))
            XCTAssertThrowsError(try FolderLook(hue:"blue",label:word).command("~",home:home))
        }
    }
    func testOnlyKnownColoursAndSignsCanBeSent() throws {
        for hue in FolderLook.hues { for sign in FolderLook.signs { XCTAssertNoThrow(try FolderLook(hue:hue,sign:sign).command("~",home:home)) } }
        XCTAssertThrowsError(try FolderLook(hue:"Blue").command("~",home:home))
        XCTAssertThrowsError(try FolderLook(hue:"lime",sign:"../star").command("~",home:home))
        XCTAssertEqual(FolderLook.read("wine","heart","a\nb").label,"ab")
        XCTAssertEqual(FolderLook.read("wine","heart",String(repeating:"字",count:30)).label.count,24)
    }
    func testOnlyChangedIconsTravel() throws {
        let one = try preview(32), two = try preview(64), id = "org.example_a-2"
        let before = try JSONEncoder().encode([id:Data(SHA256.hash(data:one)).base64EncodedString()])
        XCTAssertNil(try ProgramIcons.batch([id:one],previous:before))
        let batch = try XCTUnwrap(ProgramIcons.batch([id:one,"-new":two],previous:before))
        let text = String(decoding:batch,as:UTF8.self)
        XCTAssertFalse(text.contains(id + ".png")); XCTAssertTrue(text.contains("'./-new.png'"))
        XCTAssertTrue(text.contains("'./.manifest'")); XCTAssertTrue(text.contains("pkill -HUP -x dot-shell"))
        for bad in ["","a/b","..","x;y","a'b","a\nb","é"] { XCTAssertThrowsError(try ProgramIcons.batch([bad:one],previous:before)) }
    }
    func testPlacesOnlyAtHome() {
        let pairs = ["Projects":"projects","下載":"download","视频":"videos","ドキュメント":"documents","바탕화면":"desktop","Modèles":"templates","Öffentlich":"publicshare","Imágenes":"pictures","Scaricati":"download","Área de Trabalho":"desktop","Muziek":"music","المستندات":"documents","תמונות":"pictures","Shared":"publicshare","Remote":"remote","Locked":"locked","Other":"folder"]
        for (name,place) in pairs {
            XCTAssertEqual(FolderPlace.place(for:name,path:home + "/" + name,home:home),place,name)
            XCTAssertEqual(FolderPlace.place(for:name,path:"~",home:home),place,name)
            XCTAssertEqual(FolderPlace.place(for:name,path:"~/Other/" + name,home:home),"folder",name)
        }
        XCTAssertEqual(FolderPlace.place(for:"dot",path:home,home:home),"home")
    }
    func testFilePictures() {
        let names = ["a.PDF":"pdf","a.txt":"text","a.odt":"document","a.py":"code","a.sh":"script","a.HeIc":"image","a.mp4":"video","a.ogg":"audio","a.tar.gz":"archive","a.csv":"sheet","a.pptx":"slides","a.woff2":"font","a.html":"web","a.apk":"package","a.desktop":"program","a.iso":"disk","a.zzz":"unknown",".profile":"unknown"]
        for (file,kind) in names { XCTAssertEqual(FileKind.name(file),kind,file) }
    }
    @MainActor func testNobodyIsWatching() throws {
        let old = DeviceHelp.wish, id = UUID()
        defer { DeviceHelp.wish = old }
        DeviceHelp.wish = nil
        XCTAssertThrowsError(try DeviceHelp.show(DeviceWish(computer:id,kind:.style(home))))
        DeviceHelp.wish = { $0.computer == id }
        XCTAssertThrowsError(try DeviceHelp.show(DeviceWish(computer:UUID(),kind:.look(DeviceHelp.temporary("a.pdf")))))
        XCTAssertEqual(try DeviceHelp.show(DeviceWish(computer:id,kind:.style(home))),"ok")
    }
    func testASecondLookCannotQueueBehindTheFirst() {
        var gate = DeviceHelp.Looks()
        let now = ContinuousClock.now, shown = now + .seconds(3)
        XCTAssertTrue(gate.begin(now))
        XCTAssertFalse(gate.begin(now + .seconds(2)))
        gate.end(shown)
        XCTAssertFalse(gate.begin(shown + .milliseconds(699)))
        XCTAssertTrue(gate.begin(shown + .milliseconds(700)))
    }
    func testOnlyAnExtensionComesAlong() {
        XCTAssertEqual(DeviceHelp.temporary("../x\n/file.PDF").pathExtension,"PDF")
        XCTAssertTrue(DeviceHelp.temporary("file.pdf;ls").pathExtension.isEmpty)
        XCTAssertTrue(DeviceHelp.temporary("file." + String(repeating:"a",count:33)).pathExtension.isEmpty)
    }
    /// Noise forces a second pass even when the original already fits the requested dimensions.
    private func preview(_ size:Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data:nil,width:256,height:256,bitsPerComponent:8,bytesPerRow:1024,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        var value:UInt32 = 7
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to:UInt32.self)
        for i in 0..<65536 { value = value &* 1664525 &+ 1013904223; pixels[i] = value }
        let image = try XCTUnwrap(context.makeImage()), answer = try XCTUnwrap(DeviceThumbnail.fit(image,size:size))
        XCTAssertLessThan(answer.utf8.count,180_000)
        return try XCTUnwrap(Data(base64Encoded:answer))
    }
    func testThumbnailFitsInOneAnswer() throws {
        for size in [1,128,256,1000] {
            let data = try preview(size)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
            XCTAssertEqual(image.width,image.height)
            if size < 256 { XCTAssertEqual(image.width,max(32,size)) }
            else { XCTAssertLessThan(image.width,256) }
        }
    }
    func testTheLongSideSetsTheSize() throws {
        let context = try XCTUnwrap(CGContext(data:nil,width:120,height:360,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let answer = try XCTUnwrap(DeviceThumbnail.fit(try XCTUnwrap(context.makeImage()),size:96))
        let data = try XCTUnwrap(Data(base64Encoded:answer))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(image.width,32); XCTAssertEqual(image.height,96)
    }
}
