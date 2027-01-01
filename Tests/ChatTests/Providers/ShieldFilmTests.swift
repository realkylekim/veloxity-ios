import XCTest
@testable import Veloxity
/// The introduction shows the real engine at work. In every language it has to find all four details of its sentence.
final class ShieldFilmTests:XCTestCase {
    func testTheDemonstrationSentenceInEveryLanguage() throws {
        let key = "Hi, my name is Daniel Chen and I work at Halden Works. Please call me at +1 202-555-0112 or write to daniel@halden.example."
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL)), languages = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertGreaterThanOrEqual(languages.count,13)
        for language in languages {
            let folder = try XCTUnwrap(Bundle.main.path(forResource:language,ofType:"lproj")), book = try XCTUnwrap(Bundle(path:folder))
            let text = book.localizedString(forKey:key,value:key,table:"Providers")
            let kinds = Set(ShieldDetector().find(text,names:tagger).map(\.kind))
            for kind in [ShieldKind.person,.organization,.phone,.email] { XCTAssertTrue(kinds.contains(kind),"\(language) misses \(kind): \(text)") }
        }
    }
}
