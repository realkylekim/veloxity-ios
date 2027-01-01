import XCTest
@testable import Veloxity

@MainActor final class PromptBookTests:XCTestCase {
    private func shelf() -> PromptShelf { PromptShelf(store:UserDefaults(suiteName:"prompts." + UUID().uuidString)!) }

    func testTheBookIsWhole() {
        let book = PromptBook.shared
        XCTAssertGreaterThan(book.prompts.count,100)
        XCTAssertEqual(Set(book.prompts.map(\.id)).count,book.prompts.count)
        XCTAssertEqual(Set(book.prompts.map(\.group)),Set(book.groups.map(\.id)))
        let tongues = Set(book.groups[0].title.keys)
        XCTAssertEqual(tongues.count,13)
        for prompt in book.prompts {
            XCTAssertEqual(Set(prompt.title.keys),tongues,prompt.id)
            XCTAssertTrue(prompt.title.values.allSatisfy { !$0.isEmpty && $0.count < 44 },prompt.id)
            let blanks = prompt.text.mapValues { PromptBook.pieces($0).filter { if case .blank = $0 { true } else { false } }.count }
            XCTAssertEqual(Set(blanks.values).count,1,"\(prompt.id) \(blanks)")
        }
    }
    func testWordsFollowTheLanguage() throws {
        let words = ["en":"E","zh-Hant":"T","zh-Hans":"S","pt":"P"]
        XCTAssertEqual(PromptBook.pick(words,language:"zh-Hant-TW").text,"T")
        XCTAssertEqual(PromptBook.pick(words,language:"zh-Hans").text,"S")
        XCTAssertEqual(PromptBook.pick(words,language:"pt-BR").text,"P")
        let other = PromptBook.pick(words,language:"nl")
        XCTAssertEqual(other.text,"E"); XCTAssertFalse(other.own)
    }
    func testBlanksAreFilledAndLinksAreLeftAlone() {
        let text = "Write to [person] about [your topic]. See [this](https://example.org)."
        XCTAssertEqual(PromptBook.fill(text,[0:"Mei"]),"Write to Mei about [your topic]. See [this](https://example.org).")
        // What a person types is never read as a new blank.
        XCTAssertEqual(PromptBook.fill("[a] [b]",[0:"[b]",1:"x"]),"[b] x")
        XCTAssertEqual(PromptBook.fill("no blanks",[:]),"no blanks")
    }
    func testFavoritesAndOwnPromptsAreKept() throws {
        let store = UserDefaults(suiteName:"prompts." + UUID().uuidString)!, first = PromptShelf(store:store)
        first.star(PromptBook.shared.prompts[3])
        first.write("Mine","Say hi to [name]")
        let again = PromptShelf(store:store)
        XCTAssertEqual(again.sections("","favorites").first?.prompts.map(\.id),[PromptBook.shared.prompts[3].id])
        XCTAssertEqual(again.sections("",nil).first?.id,PromptBook.mine)
        let mine = try XCTUnwrap(again.own.first)
        XCTAssertEqual(mine.words,"Say hi to [name]")
        again.write("Better",mine.words,over:mine)
        XCTAssertEqual(again.own.map(\.name),["Better"])
        again.remove(again.own[0])
        XCTAssertTrue(PromptShelf(store:store).own.isEmpty)
    }
    func testCustomizingBuiltInKeepsOriginalAndEditsOnlyTheCopy() throws {
        let library = shelf()
        let template = try XCTUnwrap(PromptBook.shared.prompts.first)
        library.write("Draft","Review [topic]",over:template)
        let copy = try XCTUnwrap(library.own.first)
        XCTAssertNotEqual(copy.id,template.id)
        library.write("Updated","Review [file]",over:copy)
        XCTAssertEqual(library.own.count,1)
        XCTAssertEqual(library.own.first?.id,copy.id)
        XCTAssertEqual(library.own.first?.words,"Review [file]")
        XCTAssertEqual(PromptBook.shared.prompts.first,template)
    }
    func testSearchPutsTitlesFirst() throws {
        let hits = try XCTUnwrap(shelf().sections("email",nil).first).prompts
        XCTAssertTrue(hits[0].id.contains("email"),hits[0].id)
        XCTAssertTrue(shelf().sections("zzqqx",nil).isEmpty)
    }
    func testAPromptJoinsTheDraftAndSelectsItsBlank() {
        let dock = GlassInput()
        dock.textView.text = "Hello"
        dock.place("Write to [person].")
        XCTAssertEqual(dock.textView.text,"Hello\n\nWrite to [person].")
        XCTAssertEqual((dock.textView.text as NSString).substring(with:dock.textView.selectedRange),"[person]")
    }
}
