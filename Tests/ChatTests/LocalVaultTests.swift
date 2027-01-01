import XCTest
import CryptoKit
@testable import Veloxity

final class LocalVaultTests:XCTestCase {
    let password = "test only long phrase"
    let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    override func tearDown() {
        try? FileManager.default.removeItem(at:folder)
        super.tearDown()
    }

    func testCredentials() throws {
        let salt = Data(repeating:1,count:16), keyfile = Data(repeating:42,count:64)
        let key = try LocalVault.derive(password,pim:1,keyfile:keyfile,salt:salt)
        XCTAssertEqual(key,try LocalVault.derive(password,pim:1,keyfile:keyfile,salt:salt))
        XCTAssertNotEqual(key,try LocalVault.derive(password,pim:1,keyfile:nil,salt:salt))
        XCTAssertNotEqual(key,try LocalVault.derive(password,pim:2,keyfile:keyfile,salt:salt))
        XCTAssertNotEqual(key,try LocalVault.derive(password+"!",pim:1,keyfile:keyfile,salt:salt))
        XCTAssertThrowsError(try LocalVault.derive(password,pim:0,keyfile:keyfile,salt:salt))
        XCTAssertThrowsError(try LocalVault.derive("weak",pim:1,keyfile:nil,salt:salt))
    }

    func testMountAndRecovery() throws {
        let store = LocalVault(folder:folder)
        let key = SymmetricKey(size:.bits256), changed = SymmetricKey(size:.bits256)
        let item = LocalVault.Item(name:"private.txt",bytes:Data("classified material".utf8))
        try store.setPassword(wrapping:key,salt:Data(repeating:3,count:16))
        try store.add(item)
        let saved = try store.backup(headerOnly:false), header = try store.backup(headerOnly:true)
        XCTAssertNil(saved.range(of:item.bytes))
        XCTAssertNil(saved.range(of:Data(item.name.utf8)))
        XCTAssertTrue(try store.folder.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        store.lock()
        XCTAssertFalse(store.mounted)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertThrowsError(try store.mount(wrapping:changed,readOnly:false))
        try store.mount(wrapping:key,readOnly:true)
        XCTAssertEqual(store.items.first?.bytes,item.bytes)
        XCTAssertThrowsError(try store.remove(0))
        XCTAssertThrowsError(try store.add(item))
        XCTAssertThrowsError(try store.setPassword(wrapping:changed,salt:Data(repeating:0,count:16)))
        store.lock()
        var corrupted = saved
        corrupted[2] ^= 1
        try corrupted.write(to:store.file)
        XCTAssertThrowsError(try store.mount(wrapping:key,readOnly:false))
        XCTAssertThrowsError(try store.mount(wrapping:changed,readOnly:false,restore:header))
        XCTAssertEqual(try Data(contentsOf:store.file),corrupted)
        try store.mount(wrapping:key,readOnly:false,restore:header)
        XCTAssertEqual(try Data(contentsOf:store.file),saved)
        try store.setPassword(wrapping:changed,salt:Data(repeating:5,count:16))
        store.lock()
        XCTAssertThrowsError(try store.mount(wrapping:key,readOnly:false,restore:header))
        try store.mount(wrapping:changed,readOnly:false)
        XCTAssertEqual(store.items.first?.bytes,item.bytes)
        try store.remove(0)
        store.lock()
        try store.mount(wrapping:changed,readOnly:false)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testExternalExportOnlyAcceptsSafeLeafNames() throws {
        let valid = LocalVault.Item(name:"photos/2026/hello.jpg",bytes:Data())
        XCTAssertEqual(try valid.exportURL(in:folder),folder.appending(path:"hello.jpg"))
        for name in ["../outside.txt","/absolute.txt","folder/..","a//b","folder/",".secret","a:b","dir\\file","x\0y","a\u{202E}b"] {
            XCTAssertThrowsError(try LocalVault.Item(name:name,bytes:Data()).exportURL(in:folder))
        }
    }

    func testExternalMountCannotOverwriteLocalVault() throws {
        let store = LocalVault(folder:folder)
        let key = SymmetricKey(size:.bits256)
        try store.setPassword(wrapping:key,salt:Data(repeating:4,count:16))
        let original = try store.backup(headerOnly:false)
        let item = LocalVault.Item(name:"folder/file.txt",bytes:Data("contents".utf8))
        XCTAssertThrowsError(try store.mountExternal([item]))
        store.lock()
        try store.mountExternal([item])
        XCTAssertTrue(store.readOnly)
        XCTAssertTrue(store.external)
        XCTAssertEqual(store.items.first?.bytes,item.bytes)
        XCTAssertThrowsError(try store.remove(0))
        XCTAssertThrowsError(try store.setPassword(wrapping:key,salt:Data(repeating:0,count:16)))
        XCTAssertThrowsError(try store.backup(headerOnly:false))
        store.lock()
        XCTAssertFalse(store.mounted)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf:store.file),original)
    }

    func testImportTamperingAndStaleSessions() throws {
        let vault = LocalVault(folder:folder), second = LocalVault(folder:folder)
        let key = SymmetricKey(size:.bits256)
        try vault.setPassword(wrapping:key,salt:Data(repeating:0,count:16))
        try second.mount(wrapping:key,readOnly:false)
        let item = LocalVault.Item(name:"hello",bytes:Data([0,1,2]))
        try vault.add(item)
        XCTAssertThrowsError(try second.add(item))
        let backup = try vault.backup(headerOnly:false)
        var bad = backup
        bad[bad.endIndex-1] ^= 1
        let copy = LocalVault(folder:folder.appending(path:"copy"))
        XCTAssertThrowsError(try copy.mount(wrapping:key,readOnly:false,importing:bad))
        XCTAssertFalse(copy.exists)
        try copy.mount(wrapping:key,readOnly:false,importing:backup)
        XCTAssertEqual(copy.items.first?.bytes,item.bytes)
        XCTAssertThrowsError(try copy.add(.init(name:"../escape",bytes:Data())))
    }
}
