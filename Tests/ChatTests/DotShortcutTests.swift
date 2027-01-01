import XCTest
@testable import Veloxity

final class DotShortcutTests:XCTestCase {
    private let maple = ShortcutDot(id:"1",name:"Maple")
    private let forest = ShortcutDot(id:"2",name:"Maple Grove")
    func testSpokenRequestsUseWholeNamesAndPreserveTaskPunctuation() throws {
        let match = try DotCommand.parse(" maple grove, check flights, then compare. ",among:[maple,forest])
        XCTAssertEqual(match.dot.id,"2")
        XCTAssertEqual(match.task,"check flights, then compare.")
        let local = try DotCommand.parse("小雨，整理下週的待辦事項",among:[.init(id:"3",name:"小雨")])
        XCTAssertEqual(local.task,"整理下週的待辦事項")
    }
    func testAmbiguousOrEmptyCommandsNeverStartWork() {
        let twin = ShortcutDot(id:"3",name:"MAPLE")
        for input in ["Maple","Maple,  ","Mapleton, go","unknown do it","Maple, process"] {
            XCTAssertThrowsError(try DotCommand.parse(input,among:[maple,twin]))
        }
        XCTAssertThrowsError(try DotCommand.parse("Maple, "+String(repeating:"x",count:3001),among:[maple]))
    }
}
