import Foundation
import CoreGraphics
import ImageIO
import XCTest
@testable import Veloxity

final class GuestFilesTests:XCTestCase {
    func testPlaces() {
        let home = "/home/dot"
        let places:[String:GuestPlace] = [
            "/":.folder("/"),"~":.folder(home),"~/Downloads":.folder(home+"/Downloads"),"work/../a":.folder(home+"/a"),
            "file:///tmp/one%20two%0A%23%25":.folder("/tmp/one two\n#%"),"file://localhost/foo":.folder("/foo"),
            "menu://applications":.applications,"menu://applications/Office/":.applications,"trash:///":.trash,
            "recent://":.recent,"network://":.network,"smb://server/work":.network,"computer:///":.computer
        ]
        for (text,place) in places { XCTAssertEqual(GuestPlace.read(text,home:home),place,text) }
        for invalid in ["","file://server/other","https://server/","file:///a%00","file:///a%xx","/a\0b","menu://settings"] {
            XCTAssertNil(GuestPlace.read(invalid,home:home),invalid)
        }
        XCTAssertEqual(GuestPlace.folder("/a/b/").name,"b")
        XCTAssertEqual(GuestPlace.folder("/").name,"/")
    }
    func testOrderAndIdentity() {
        let dir = GuestItem(name:"Z",path:"/Z",kind:.folder)
        let one = GuestItem(name:"File 10.txt",path:"/File 10.txt",kind:.file,size:2,changed:Date(timeIntervalSince1970:12))
        let two = GuestItem(name:"File 2.png",path:"/File 2.png",kind:.file,size:3,changed:Date(timeIntervalSince1970:10))
        let items = [one,two,dir]
        XCTAssertEqual(GuestItem.sorted(items),[dir,two,one])
        XCTAssertEqual(GuestItem.sorted(items,by:.size),[dir,one,two])
        XCTAssertEqual(GuestItem.sorted(items,by:.date,ascending:false),[dir,one,two])
        XCTAssertEqual(GuestItem.sorted(items,by:.kind),[dir,two,one])
        XCTAssertEqual(two.mime,"image/png")
        XCTAssertNotEqual(GuestItem(name:"a",path:"/e\u{301}",kind:.file).id,GuestItem(name:"a",path:"/\u{e9}",kind:.file).id)
    }
    func testProgram() {
        let item = GuestItem(name:"Editor",path:nil,kind:.program,desktopID:"org.example.Editor.desktop",categories:["IDE"])
        XCTAssertEqual(item.program,"org.example.Editor")
        XCTAssertEqual(item.category,.code)
        XCTAssertNil(item.path)
    }
}

#if os(macOS)
/// A real shell in a disposable home. Short reads split names and metadata across callbacks.
private final class GuestShell:ComputerLink {
    let system = "Darwin", abilities:Set<ComputerAbility> = [.terminal,.files]
    let root = URL(fileURLWithPath:"/private/tmp").appending(path:UUID().uuidString)
    var home:String { root.appending(path:"home").path }
    func open() async throws { try FileManager.default.createDirectory(atPath:home,withIntermediateDirectories:true) }
    func close() async {}
    func run(_ command:String,input:Data?,seconds:Double,heard:@escaping @Sendable (Int,Data)->Void) async throws -> ComputerRun {
        let process = Process(), out = Pipe(), incoming = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath:"/bin/sh")
        process.arguments = ["-c",command]
        process.currentDirectoryURL = URL(fileURLWithPath:home)
        process.environment = ["HOME":home,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","XDG_CURRENT_DESKTOP":"Dot"]
        process.standardInput = incoming; process.standardOutput = out; process.standardError = err
        try process.run()
        return try await withTaskCancellationHandler {
            if let input { try incoming.fileHandleForWriting.write(contentsOf:input) }
            try incoming.fileHandleForWriting.close()
            var result = ComputerRun()
            while let data = try out.fileHandleForReading.read(upToCount:23), !data.isEmpty {
                result.out.append(data); heard(1,data)
            }
            result.err = try err.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            try Task.checkCancellation()
            result.status = process.terminationStatus
            return result
        } onCancel:{ if process.isRunning { process.interrupt() } }
    }
    func fetch(_ path:String,to file:URL,most:Int64,moved:@escaping @Sendable (Double)->Bool) async throws {
        let data = try Data(contentsOf:URL(fileURLWithPath:path))
        try data.prefix(Int(most)).write(to:file)
        if !moved(1) { throw CancellationError() }
    }
}
private final class GuestProgress:@unchecked Sendable {
    private let lock = NSLock()
    private var values = [Double]()
    func add(_ value:Double) { lock.withLock { values.append(value) } }
    var steps:[Double] { lock.withLock { values } }
}

@MainActor final class GuestShellTests:XCTestCase {
    private let shell = GuestShell()
    private var files:GuestFiles { GuestFiles(shell) }
    private var home:String { shell.home }
    private let fm = FileManager.default
    override func setUp() async throws { try await shell.open() }
    override func tearDown() async throws { try fm.removeItem(at:shell.root) }
    private func problem(_ kind:GuestProblem.Kind,_ body:() async throws -> Void) async {
        do { try await body(); XCTFail("Expected \(kind)") }
        catch let error as GuestProblem { XCTAssertEqual(error.kind,kind,error.detail) }
        catch { XCTFail(error.localizedDescription) }
    }
    func testHostileNamesAndConflicts() async throws {
        let files = files, folder = home+"/-dir'\n"
        try await files.makeFolder(folder)
        let names = ["-x","'\u{301}; touch BAD; #","a\n|\nb","a \t ",#"$(touch BAD)"#,".hidden","*?[abc]","end\n"]
        for name in names { try await files.makeFile(folder+"/"+name) }
        let items = try await files.list(.folder(folder))
        XCTAssertEqual(Set(items.map(\.name)),Set(names))
        XCTAssertEqual(items.filter(\.hidden).map(\.name),[".hidden"])
        XCTAssertFalse(fm.fileExists(atPath:home+"/BAD"))
        let path = try await files.rename(folder+"/-x",to:"-a\n.txt")
        try await files.makeFile(path,collision:.keepBoth)
        let copies = try await files.copy([path],to:folder)
        XCTAssertEqual(copies,[folder+"/-a\n 3.txt"])
        await problem(.exists) { try await files.makeFile(path) }
        await problem(.other) { try await files.rename(path,to:"../BAD") }
        await problem(.other) { try await files.makeFile(path+"\0BAD") }
        await problem(.exists) { try await files.copy([path],to:folder,collision:.error) }
        await problem(.notFolder) { _ = try await files.list(.folder(path)) }
        await problem(.missing) { _ = try await files.list(.folder(home+"/missing")) }
        let moved = try await files.move(copies,to:home)
        XCTAssertEqual(moved,[home+"/-a\n 3.txt"])
    }
    func testTrashRestoreAndLinks() async throws {
        let files = files, path = home+"/- a'\n%#?.txt", safe = home+"/keep"
        try "before".write(toFile:path,atomically:false,encoding:.utf8)
        try await files.trash([path])
        try "after".write(toFile:path,atomically:false,encoding:.utf8)
        let items = try await files.list(.trash)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.trash?.original,path)
        XCTAssertNotNil(item.trash?.deleted)
        let info = try String(contentsOfFile:XCTUnwrap(item.trash?.info),encoding:.utf8)
        XCTAssertTrue(info.contains("%0A%25%23%3F.txt"))
        await problem(.exists) { try await files.restore(item) }
        XCTAssertEqual(try String(contentsOfFile:path,encoding:.utf8),"after")
        try await files.trash([path])
        try await files.restore(item)
        XCTAssertEqual(try String(contentsOfFile:path,encoding:.utf8),"before")
        try await files.makeFolder(safe)
        try await files.makeFile(safe+"/child")
        let tree = home+"/tree"
        try await files.makeFolder(tree)
        try fm.createSymbolicLink(atPath:tree+"/link",withDestinationPath:safe)
        try fm.createSymbolicLink(atPath:tree+"/broken",withDestinationPath:home+"/missing")
        let links = try await files.list(.folder(tree))
        XCTAssertEqual(links.first(where:\.broken)?.name,"broken")
        XCTAssertEqual(links.first(where:{ !$0.broken })?.target,safe)
        await problem(.denied) { try await files.erase([tree+"/link/child"]) }
        await problem(.exists) { try await files.makeFile(tree+"/broken") }
        XCTAssertFalse(fm.fileExists(atPath:home+"/missing"))
        await problem(.other) { try await files.copy([tree],to:tree) }
        let copies = try await files.copy([tree],to:home)
        let copy = try XCTUnwrap(copies.first)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath:copy+"/link"),safe)
        try await files.erase(copies)
        try await files.trash([tree])
        try await files.empty()
        let after = try await files.list(.trash)
        XCTAssertTrue(after.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath:safe+"/child"))
    }
    func testUntrustedTrashMetadata() async throws {
        let files = files, path = home+"/a"
        try await files.makeFile(path)
        try await files.trash([path])
        let items = try await files.list(.trash), item = try XCTUnwrap(items.first)
        let info = try XCTUnwrap(item.trash?.info)
        try "[Trash Info]\nPath=../elsewhere\nDeletionDate=2023-01-02T03:04:05\n".write(toFile:info,atomically:true,encoding:.utf8)
        await problem(.other) { try await files.restore(item) }
        let orphans = try await files.list(.trash)
        XCTAssertNil(orphans.first?.trash?.original)
        try await files.erase(item)
        XCTAssertFalse(fm.fileExists(atPath:info))
    }
    func testPrograms() async throws {
        let folder = home+"/.local/share/applications"
        try fm.createDirectory(atPath:folder,withIntermediateDirectories:true)
        for (name,extra) in ["visible":"OnlyShowIn=Dot;\nTryExec=sh","hidden":"Hidden=true","private":"NoDisplay=true","else":"OnlyShowIn=Else;","missing":"TryExec=no-such-command-ever","not":"NotShowIn=Dot;"] {
            let text = "[Desktop Entry]\nType=Application\nName=Tool\nName[en]=English\nName[en_GB]=Local\nComment=Test\\sapp\nIcon=tool\nExec=true\nCategories=Office;\n"+extra+"\n[Desktop Action Test]\nName=Wrong"
            try text.write(toFile:folder+"/"+name+".desktop",atomically:false,encoding:.utf8)
        }
        var launched = ""
        let files = GuestFiles(shell,language:"en_GB",start:{ launched = $0 })
        try (Data("[Desktop Entry]\nName=".utf8)+Data([255])).write(to:URL(fileURLWithPath:folder+"/invalid.desktop"))
        let programs = try await files.list(.applications)
        XCTAssertEqual(programs.map(\.name),["Local"])
        let warning = await files.lastProblem
        XCTAssertTrue(warning?.detail.contains("invalid.desktop") == true)
        let app = try XCTUnwrap(programs.first)
        XCTAssertEqual(app.summary,"Test app")
        XCTAssertEqual(app.icon,"tool")
        XCTAssertEqual(app.category,.office)
        try await files.launch(app)
        XCTAssertEqual(launched,"visible")
    }
    func testRecentAndNetwork() async throws {
        let files = files, folder = home+"/.local/share", path = home+"/file #"
        try fm.createDirectory(atPath:folder,withIntermediateDirectories:true)
        try await files.makeFile(path)
        let xbel = folder+"/recently-used.xbel"
        let line = #"<bookmark href="\#(URL(fileURLWithPath:path).absoluteString)"/>"#
        try ("<xbel>"+line+line+#"<bookmark href="file:///missing"/><bookmark href="file://remote/etc/hosts"/></xbel>"#).write(toFile:xbel,atomically:false,encoding:.utf8)
        let found = try await files.list(.recent)
        XCTAssertEqual(found.compactMap(\.path),[path])
        try #"<!DOCTYPE xbel [<!ENTITY x SYSTEM "file:///etc/hosts">]><xbel>&x;</xbel>"#.write(toFile:xbel,atomically:false,encoding:.utf8)
        await problem(.other) { _ = try await files.list(.recent) }
        await problem(.unsupported) { _ = try await files.list(.network) }
        let space = try await files.usage(home)
        XCTAssertGreaterThan(space.total,0)
        let volumes = try await files.list(.computer)
        XCTAssertEqual(volumes.first?.kind,.volume)
    }
    func testProgressSearchAndPreview() async throws {
        let files = files, out = home+"/out", paths = [home+"/x[*]'\n.txt",home+"/y[*].txt"]
        try await files.makeFolder(out)
        for path in paths { try Data(repeating:65,count:1<<20).write(to:URL(fileURLWithPath:path)) }
        let values = GuestProgress()
        try await files.copy(paths,to:out,progress:{ values.add($0) })
        XCTAssertTrue(values.steps.contains(where:{ $0 > 0 && $0 < 1 }))
        XCTAssertEqual(values.steps.last,1)
        XCTAssertEqual(values.steps,values.steps.sorted())
        var results = [GuestItem]()
        for try await item in files.search("[*]",in:home,limit:3) { results.append(item) }
        XCTAssertEqual(results.count,3)
        let preview = try await files.preview(XCTUnwrap(results.first))
        XCTAssertEqual(preview?.count,1024)
        for try await _ in files.search("???",in:home) { XCTFail("Search treated the query as a glob") }
        let cancelled = Task { try await files.copy(paths,to:out) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Expected cancellation") } catch is CancellationError {}
    }
    func testImageSizeCacheAndHostilePath() async throws {
        let files = files
        let context = try XCTUnwrap(CGContext(data:nil,width:120,height:60,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray:0.3,alpha:1)
        context.fill(CGRect(x:0,y:0,width:120,height:60))
        let image = try XCTUnwrap(context.makeImage())
        for name in ["image.png","-'\u{301}\n.png"] {
            let url = URL(fileURLWithPath:home+"/"+name)
            let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil))
            CGImageDestinationAddImage(output,image,nil)
            XCTAssertTrue(CGImageDestinationFinalize(output))
            let items = try await files.list(.folder(home))
            var item = try XCTUnwrap(items.first { $0.name == name })
            let data = try await files.thumbnailData(item,pixels:40)
            let thumb = try XCTUnwrap(data)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(thumb as CFData,nil))
            let small = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
            XCTAssertEqual(small.width,40)
            XCTAssertEqual(small.height,20)
            try fm.removeItem(at:url)
            let cached = await files.thumbnail(item,pixels:40)
            XCTAssertEqual(cached,data)
            item.size = (20<<20)+1
            let tooLarge = try await files.thumbnailData(item,pixels:40)
            XCTAssertNil(tooLarge)
        }
    }
    func testCancelDuringCopy() async throws {
        let files = files, out = home+"/out", path = home+"/large"
        try await files.makeFolder(out)
        try Data(repeating:9,count:16<<20).write(to:URL(fileURLWithPath:path))
        let steps = AsyncStream<Double>.makeStream()
        let task = Task {
            defer { steps.continuation.finish() }
            try await files.copy([path],to:out,progress:{ steps.continuation.yield($0) })
        }
        for await value in steps.stream where value > 0 && value < 1 { task.cancel(); break }
        do { try await task.value; XCTFail("Expected cancellation during copy") } catch is CancellationError {}
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:out),[])
        XCTAssertTrue(fm.fileExists(atPath:path))
    }
    func testWatch() async throws {
        let files = files, path = home+"/-x'\n"
        try await files.makeFolder(path)
        let changed = Task { () -> Bool in
            for await _ in files.watch(.folder(path)) { return true }
            return false
        }
        try await Task.sleep(for:.milliseconds(300))
        try await files.makeFile(path+"/a")
        let timeout = Task { try await Task.sleep(for:.seconds(6)); changed.cancel() }
        defer { timeout.cancel() }
        let event = await changed.value, failure = await files.lastProblem
        XCTAssertTrue(event)
        XCTAssertNil(failure)
    }
}
#endif

#if os(iOS)
/// Check the guest kernel itself. A Mac shell enforces different link flags.
@MainActor final class GuestDotOSTests:XCTestCase {
    private let id = UUID()
    private var linux:LinuxLink?
    override func tearDown() async throws {
        await linux?.close()
        await LinuxDisk.shared.remove(id)
    }
    func testGuestLinksAndTrash() async throws {
        try await LinuxDisk.shared.make(id) { _ in }
        let link = LinuxLink(id)
        linux = link
        try await link.open()
        let files = GuestFiles(link), home = link.home
        let setup = try await link.run("""
        set -e
        mkdir "$HOME/check" "$HOME/kept"
        printf "original" > "$HOME/kept/probe"
        ln -s ../kept "$HOME/check/link"
        ln -s ../absent "$HOME/check/broken"
        """,input:nil,seconds:30) { _,_ in }
        guard !setup.cut, setup.status == 0 else { return XCTFail(String(decoding:setup.err,as:UTF8.self)) }
        let folder = home+"/check", hostile = folder+"/-a'\n%.txt"
        do { try await files.erase([folder+"/link/probe"]); XCTFail("Deleted through a link") }
        catch let error as GuestProblem { XCTAssertEqual(error.kind,.denied,error.detail) }
        do { try await files.makeFile(folder+"/broken"); XCTFail("Created through a dangling link") }
        catch let error as GuestProblem { XCTAssertEqual(error.kind,.exists,error.detail) }
        try await files.makeFile(hostile)
        try await files.trash([hostile])
        let trash = try await files.list(.trash)
        let item = try XCTUnwrap(trash.first { $0.trash?.original == hostile })
        try await files.restore(item)
        let contents = try await files.list(.folder(folder))
        XCTAssertTrue(contents.contains { $0.path == hostile })
        XCTAssertTrue(contents.contains { $0.name == "broken" && $0.broken })
        try await files.erase([folder])
        let kept = try await files.list(.folder(home+"/kept"))
        let text = try await files.preview(XCTUnwrap(kept.first))
        XCTAssertEqual(text,"original")
    }
}
#endif
