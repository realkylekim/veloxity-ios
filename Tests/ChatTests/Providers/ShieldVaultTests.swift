import XCTest
@testable import Veloxity

final class ShieldVaultTests:AIEngineCase {
    private let text = "willow+73@dawn.example"
    private func input() -> AIRequest { .init(model:"m",messages:[.init(.user,text)]) }
    private func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:folder.appendingPathComponent("Shield"),includingPropertiesForKeys:nil)
    }
    func testConcurrencyAndScopes() async throws {
        let store = engine.shield.vault, request = input()
        let scope = ShieldScope(conversation:UUID(),dot:UUID(),provider:UUID())
        let values = try await withThrowingTaskGroup(of:String.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    try await store.cover(request,scope:scope,session:.init()).0.messages[0].text
                }
            }
            var set = Set<String>()
            for try await v in group { set.insert(v) }
            return set
        }
        XCTAssertEqual(values.count,1); XCTAssertFalse(values.contains(text))
        var found = values
        for i in 0...2 {
            var other = scope
            if i == 0 { other.dot = UUID() }
            if i == 1 { other.provider = UUID() }
            if i == 2 { other.conversation = UUID() }
            let value = try await store.cover(request,scope:other,session:.init()).0.messages[0].text
            found.insert(value)
        }
        XCTAssertEqual(found.count,4)
        for f in try files() {
            XCTAssertEqual(f.deletingPathExtension().lastPathComponent.count,64)
            let data = try Data(contentsOf:f)
            XCTAssertNil(data.range(of:Data(text.utf8)))
            XCTAssertNil(data.range(of:Data(scope.provider.uuidString.utf8)))
        }
        let reopened = try ShieldVault(folder:folder,store:vault)
        let restored = try await reopened.cover(request,scope:scope,session:.init()).0
        XCTAssertTrue(values.contains(restored.messages[0].text))
        try await store.forget(provider:scope.provider)
        XCTAssertEqual(try files().count,1)
        try await store.forget(conversation:XCTUnwrap(scope.conversation))
        XCTAssertTrue(try files().isEmpty)
    }
    func testSettingsExpiryDamageAndErase() async throws {
        let store = engine.shield.vault, scope = ShieldScope(conversation:UUID(),provider:UUID())
        try store.book.change { $0.days = 2; $0.words = [ShieldWord(text:text)] }
        let settings = try Data(contentsOf:folder.appendingPathComponent("shield.json"))
        XCTAssertNil(settings.range(of:Data(text.utf8)))
        let reopened = try ShieldBook(folder:folder,store:vault)
        XCTAssertEqual(reopened.snapshot.words.first?.text,text)
        _ = try await store.cover(input(),scope:scope,session:.init())
        date.change { $0.addTimeInterval(86401) }
        _ = try await store.cover(input(),scope:scope,session:.init())
        date.change { $0.addTimeInterval(86401) }
        let kept = await store.summary()
        XCTAssertEqual(kept.count,1)
        date.change { $0.addTimeInterval(86401) }
        let expired = await store.summary()
        XCTAssertTrue(expired.isEmpty)
        _ = try await store.cover(input(),scope:scope,session:.init())
        let file = try XCTUnwrap(files().first)
        try Data([0,0,1]).write(to:file)
        let corrupt = await store.summary()
        XCTAssertTrue(corrupt.isEmpty)
        _ = try await store.cover(input(),scope:scope,session:.init())
        try vault.eraseShieldKey()
        let wrong = await store.summary()
        XCTAssertTrue(wrong.isEmpty)
        XCTAssertThrowsError(try ShieldBook(folder:folder,store:vault))
        try await store.clear()
        XCTAssertEqual(store.book.snapshot,ShieldSettings())
    }
    func testFleetingAndReceipts() async throws {
        let store = engine.shield.vault, conversation = UUID()
        var scope = ShieldScope(conversation:conversation,provider:UUID(),fleeting:true)
        _ = try await store.cover(input(),scope:scope,session:.init())
        let entries = await store.summary()
        XCTAssertEqual(entries.count,1)
        XCTAssertFalse(FileManager.default.fileExists(atPath:folder.appendingPathComponent("Shield").path))
        await store.end(conversation)
        let ended = await store.summary()
        XCTAssertTrue(ended.isEmpty)
        scope.fleeting = false
        _ = try await store.cover(input(),scope:scope,session:.init())
        for i in 1...22 {
            let receipt = ShieldReceipt(date:Date(timeIntervalSince1970:Double(i)),provider:scope.provider,model:"test",
                                        mode:.automatic,counts:[.email:1],sent:"receipt \(i)")
            try await store.record(receipt,scope:scope)
        }
        let receipts = await store.receipts(conversation:conversation)
        XCTAssertEqual(receipts.count,20); XCTAssertEqual(receipts.first?.sent,"receipt 22"); XCTAssertEqual(receipts.last?.sent,"receipt 3")
        let data = try Data(contentsOf:XCTUnwrap(files().first))
        XCTAssertNil(data.range(of:Data("receipt 22".utf8)))
    }
    func testAnonymousAndEmbeddings() async throws {
        let store = engine.shield.vault, scope = ShieldScope(provider:UUID())
        var texts:[String] = []
        for embedding in [false,false,true,true] {
            let (r,_) = try await store.cover(input(),scope:scope,session:.init(),embedding:embedding)
            texts.append(r.messages[0].text)
        }
        XCTAssertNotEqual(texts[0],texts[1]); XCTAssertEqual(texts[2],texts[3]); XCTAssertNotEqual(texts[0],texts[2])
    }
}
