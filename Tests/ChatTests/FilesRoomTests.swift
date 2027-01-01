import XCTest
@testable import Veloxity

final class FilesRoomTests: XCTestCase {
    func testScopeAndSpecialCharactersRoundTrip() throws {
        let path = FileListing.path(parent: "album", query: "  C++ & iOS #設計  ", scope: .contents)
        let parts = try XCTUnwrap(URLComponents(string: path))
        XCTAssertEqual(parts.path, "files")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "q" })?.value, "C++ & iOS #設計")
        XCTAssertFalse(path.contains("+"), "Form decoding treats an unescaped plus as a space")
        XCTAssertTrue(path.contains("in=contents"))
        XCTAssertEqual(FileListing.path(parent: nil, query: " ", scope: .type), "files")
        XCTAssertEqual(FileListing.path(parent: "album", query: "", scope: .name), "files?parent=album")
    }

    func testSortKeepsFoldersAboveFilesAndUsesNumericOrder() throws {
        let files = try ["zFolder", "Note 10", "Note 2"].enumerated().map { index, name in
            try XCTUnwrap(FileListing.Item(["kind":index == 0 ? "folder":"file", "id":String(index),
                                           "name":name, "size":index]))
        }
        XCTAssertEqual(FileListing.sorted(files, by:.name, descending:false).map(\.id), ["0","2","1"])
        XCTAssertEqual(FileListing.sorted(files, by:.size, descending:true).map(\.id), ["0","2","1"])
        XCTAssertEqual(FileListing.sorted(files, by:.name, descending:true).map(\.id), ["0","1","2"])
    }

    func testCopyKeepsExtensionAndAvoidsServerNameConflict() {
        XCTAssertEqual(FileListing.copyName("Report.PDF", in:["report.pdf","Report 2.PDF"]), "Report 3.PDF")
        XCTAssertEqual(FileListing.copyName("Notes", in:["Notes"]), "Notes 2")
        XCTAssertEqual(FileListing.copyName("Travel", in:["Trip"]), "Travel")
    }
}
