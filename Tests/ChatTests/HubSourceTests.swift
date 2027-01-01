import XCTest
@testable import Veloxity

final class HubSourceTests:XCTestCase {
    override func tearDown() { UserDefaults.standard.removeObject(forKey:"hub.source"); UserDefaults.standard.removeObject(forKey:"hub.source.own") }
    func testOnlySafeAddressesBecomeAMirror() {
        XCTAssertEqual(ModelSource.address("models.example.org/")?.absoluteString,"https://models.example.org")
        XCTAssertEqual(ModelSource.address("https://models.example.org:8443")?.port,8443)
        for bad in ["http://models.example.org","https://a:b@models.example.org","https://models.example.org/x","https://models.example.org?x=1","ftp://models.example.org","nonsense",""] { XCTAssertNil(ModelSource.address(bad),bad) }
    }
    func testTheMirrorIsWhereModelsComeFrom() {
        let model = LocalModel(repo:"a/b",revision:String(repeating:"a",count:40),file:"m.Q4_K_M.gguf",digest:"",size:1,architecture:"qwen3",license:"mit",context:nil)
        XCTAssertEqual(model.download.host(),"huggingface.co")
        ModelSource.current = ModelSource.mirror
        XCTAssertEqual(model.download.absoluteString,"https://hf-mirror.com/a/b/resolve/" + model.revision + "/m.Q4_K_M.gguf")
        XCTAssertEqual(HubRepository.repositoryID("https://hf-mirror.com/a/repo"),"a/repo"); XCTAssertNil(HubRepository.repositoryID("https://elsewhere.org/a/repo"))
        let asked = URL(string:"https://hf-mirror.com/api/models")!
        XCTAssertTrue(ModelSource.expected(URL(string:"https://huggingface.co/api/models"),for:asked)); XCTAssertFalse(ModelSource.expected(URL(string:"https://elsewhere.org/api/models"),for:asked))
    }
    private func model(_ arch:String = "qwen3",_ more:Data = Data()) -> Data {
        func n<T:FixedWidthInteger>(_ v:T) -> Data { withUnsafeBytes(of:v.littleEndian) { Data($0) } }
        func t(_ s:String) -> Data { n(UInt64(s.utf8.count)) + Data(s.utf8) }
        var d = Data("GGUF".utf8)
        d += n(UInt32(3)); d += n(UInt64(1)); d += n(UInt64(2))
        d += t("general.architecture"); d += n(UInt32(8)); d += t(arch)
        d += t("general.file_type"); d += n(UInt32(4)); d += n(UInt32(15))
        d += t("w"); d += n(UInt32(1)); d += n(UInt64(8000)); d += n(UInt32(0)); d += n(UInt64(0))
        d += Data((0..<5000).map { _ in UInt8.random(in:0...255) }); return d + more
    }
    func testAFileOfOnesOwn() async throws {
        let had = LocalModel.installed, folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url = folder.appending(path:"My Model.gguf"); try model().write(to:url)
        let draft = try ModelImport.look(url); XCTAssertEqual(draft.title,"My Model"); XCTAssertEqual(draft.file,"My Model.Q4_K_M.gguf")
        let made = try await ModelImport.take(url,draft,origin:"file",move:false)
        defer { LocalModel.installed = had; try? FileManager.default.removeItem(at:made.url); UserDefaults.standard.removeObject(forKey:made.integrityKey) }
        XCTAssertNil(made.issue); XCTAssertTrue(LocalModel.installed.contains(made)); XCTAssertTrue(made.verified); XCTAssertNoThrow(try made.verify(made.url)); XCTAssertTrue(FileManager.default.fileExists(atPath:url.path))
        XCTAssertNil(HubRepository.repositoryID(made.repo))
        for (name,arch,fault) in [("a-00001-of-00003.gguf","qwen3",ModelImport.Fault.piece),("mmproj-a.gguf","qwen3",.projector),("b.gguf","whisper",.architecture("whisper"))] {
            let bad = folder.appending(path:name); try model(arch).write(to:bad); XCTAssertThrowsError(try ModelImport.look(bad)) { XCTAssertEqual($0 as? ModelImport.Fault,fault) }
        }
        let text = folder.appending(path:"c.gguf"); try Data("hello".utf8).write(to:text); XCTAssertThrowsError(try ModelImport.look(text)) { XCTAssertEqual($0 as? ModelImport.Fault,.notModel) }
    }
}
