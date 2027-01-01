import CryptoKit
import XCTest
#if canImport(Mesh)
@testable import Mesh
#else
@testable import Veloxity
#endif

final class TorrentTests:XCTestCase {
    func testLinks() throws {
        let hex = "0123456789abcdef0123456789abcdef01234567"
        let one = try Magnet("magnet:?xt=urn:btih:\(hex)&dn=Tiny+Model&tr=udp%3A%2F%2Ft.example%3A80&x.pe=8.8.8.8:6881")
        XCTAssertEqual(one.id,hex); XCTAssertEqual(one.name,"Tiny Model"); XCTAssertEqual(one.trackers,["udp://t.example:80"]); XCTAssertEqual(one.peers,["8.8.8.8:6881"])
        XCTAssertEqual(try Magnet("magnet:?xt=urn:btih:AERUKZ4JVPG66AJDIVTYTK6N54ASGRLH").id,hex)
        XCTAssertThrowsError(try Magnet("magnet:?xt=urn:btmh:1220abcd")) { XCTAssertEqual($0 as? TorrentFault,.newer) }
        XCTAssertThrowsError(try Magnet("https://example.com"))
    }
    func testStrangersCannotBreakTheReader() {
        for bad in ["","i","ie","i--1e","5:abc","99999999999999999999:a","l","d1:a","di1ei2ee",String(repeating:"l",count:9000)] { XCTAssertNil(Bencode.read(Data(bad.utf8)),bad.prefix(20).description) }
        for _ in 0..<2000 { _ = Bencode.read(Data((0..<40).map { _ in "deil0123456789:-".utf8.randomElement()! })) }
        let sum = String(repeating:"x",count:20)
        for path in ["2:..","1:.","3:a/b","0:"] { XCTAssertThrowsError(try TorrentInfo(Data("d5:filesld6:lengthi5e4:pathl\(path)eee4:name1:n12:piece lengthi16384e6:pieces20:\(sum)e".utf8)),path) }
        XCTAssertNoThrow(try TorrentInfo(Data("d6:lengthi5e4:name1:n12:piece lengthi16384e6:pieces20:\(sum)e".utf8)))
        XCTAssertThrowsError(try TorrentInfo(Data("d6:lengthi50000e4:name1:n12:piece lengthi16384e6:pieces20:\(sum)e".utf8)))
    }
    func testNobodyIsSentHome() {
        for host in ["127.0.0.1","10.1.1.1","192.168.0.4","172.20.0.1","169.254.1.1","0.0.0.0","224.0.0.1","::1","fe80::1","fd00::1","::ffff:10.0.0.1","home.local"] { XCTAssertFalse(TorrentPeer(host,1).open,host) }
        XCTAssertTrue(TorrentPeer("8.8.8.8",1).open); XCTAssertTrue(TorrentPeer("2001:4860:4860::8888",1).open)
    }
    /// The other side is aria2, a program that knows nothing of this app. Its address comes in from the script that starts it.
    func testGetsAModelFromAnotherProgram() async throws {
        guard let link = ProcessInfo.processInfo.environment["TORRENT_LINK"], let sum = ProcessInfo.processInfo.environment["TORRENT_SUM"] else { throw XCTSkip("needs a seeder") }
        let folder = FileManager.default.temporaryDirectory.appending(path:"torrent-" + UUID().uuidString)
        // Stopped half way, and gone on with.
        let first = TorrentFetch(try Magnet(link),folder:folder,home:true) { _,_ in }
        let task = Task { try await first.run() }
        let end = Date() + 20
        while (try? Data(contentsOf:folder.appending(path:"bits"))) == nil, Date() < end { try await Task.sleep(for:.milliseconds(5)) }
        task.cancel(); _ = try? await task.value
        let kept = try JSONDecoder().decode([Int].self,from:Data(contentsOf:folder.appending(path:"bits"))); print("DBG kept",kept.count)
        XCTAssertGreaterThan(kept.count,0)
        // One piece that was already here goes bad.
        let handle = try FileHandle(forUpdating:folder.appending(path:"part")); try handle.seek(toOffset:3 << 20); try handle.write(contentsOf:Data(repeating:7,count:5000)); try handle.close()
        let done = try await TorrentFetch(try Magnet(link),folder:folder,home:true) { _,_ in }.run()
        XCTAssertEqual(done.digest,sum); XCTAssertEqual(done.name,"tiny.Q4_K_M.gguf")
        XCTAssertEqual(SHA256.hash(data:try Data(contentsOf:done.url)).map { String(format:"%02x",$0) }.joined(),sum)
    }
    func testReadsWhatAModelSaysAboutItself() throws {
        func n<T:FixedWidthInteger>(_ v:T) -> Data { withUnsafeBytes(of:v.littleEndian) { Data($0) } }
        func t(_ s:String) -> Data { n(UInt64(s.utf8.count)) + Data(s.utf8) }
        var data = Data("GGUF".utf8) + n(UInt32(3)) + n(UInt64(1)) + n(UInt64(5))
        data += t("general.architecture") + n(UInt32(8)) + t("qwen3"); data += t("general.license") + n(UInt32(8)) + t("Apache-2.0"); data += t("general.file_type") + n(UInt32(4)) + n(UInt32(15))
        data += t("qwen3.context_length") + n(UInt32(4)) + n(UInt32(40960)); data += t("tokenizer.ggml.tokens") + n(UInt32(9)) + n(UInt32(8)) + n(UInt64(2)) + t("a") + t("b")
        data += t("output.weight") + n(UInt32(2)) + n(UInt64(100)) + n(UInt64(30)) + n(UInt32(0)) + n(UInt64(0))
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString); try data.write(to:url)
        let head = try ModelHeader.read(url)
        XCTAssertEqual(head.architecture,"qwen3"); XCTAssertEqual(head.license,"apache-2.0"); XCTAssertEqual(head.quant,"Q4_K_M"); XCTAssertEqual(head.context,40960); XCTAssertEqual(head.weights,3000)
        for cut in stride(from:0,to:data.count,by:3) { try data.prefix(cut).write(to:url); XCTAssertThrowsError(try ModelHeader.read(url)) }
    }
}
