import XCTest
@testable import Veloxity

final class AppleModelTests: XCTestCase {
    func testHistoryKeepsCompleteNewestTurnsWithinBudget() {
        XCTAssertEqual(AppleModel.recent(["old", "B", "你好"], bytes: 8), ["B", "你好"])
        XCTAssertEqual(AppleModel.recent(["old", "too long"], bytes: 5), [])
        XCTAssertEqual(AppleModel.recent([], bytes: 0), [])
    }

    func testArithmeticIsRestrictedAndFinite() {
        XCTAssertEqual(AppleModel.calculate("multiply", 4, -3), -12)
        XCTAssertEqual(AppleModel.calculate("divide", 5, 2), 2.5)
        XCTAssertNil(AppleModel.calculate("divide", 1, 0))
        XCTAssertNil(AppleModel.calculate("multiply", .greatestFiniteMagnitude, 2))
        XCTAssertNil(AppleModel.calculate("other", 1, 2))
    }

    func testCancellingBeforeRequestDoesNotStartGeneration() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AppleModel.generate(instruction: "", history: [], prompt: "Hi", images: [], mode: "chat") { _ in
                XCTFail("Unexpected output")
            }
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled request returned")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
