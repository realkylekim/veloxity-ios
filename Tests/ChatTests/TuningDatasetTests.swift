import XCTest
@testable import Veloxity

final class TuningDatasetTests: XCTestCase {
    private func fixture(_ id:String) throws -> TuningCase {
        try XCTUnwrap(TuningDataset.cases.first { $0.id == id })
    }

    func testCorpusIsPartitionedAndVersioned() throws {
        let rows = TuningDataset.cases
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(Set(rows.map(\.prompt)).count, rows.count)
        XCTAssertEqual(TuningTask.allCases.count, 19)
        for split in TuningSplit.allCases {
            let partition = rows.filter { $0.split == split }
            XCTAssertEqual(Set(partition.map(\.task)), Set(TuningTask.allCases))
            let math = partition.filter { $0.task == .math }
            XCTAssertGreaterThanOrEqual(math.count, 10)
            XCTAssertGreaterThanOrEqual(Set(math.map(\.language)).count, 5)
            XCTAssertTrue(math.allSatisfy { $0.limit == 32 })
            XCTAssertTrue(partition.contains { $0.history.count == 24 })
            XCTAssertTrue(partition.contains { $0.task == .companion && !$0.history.isEmpty })
        }
        for row in rows {
            XCTAssertEqual(row.version, TuningDataset.version)
            XCTAssertFalse(row.source.isEmpty)
            XCTAssertTrue((1...3).contains(row.difficulty))
            XCTAssertEqual(row.task.rubric.values.reduce(0,+), 10)
            XCTAssertEqual(row.expected != nil, row.task.objective)
            XCTAssertTrue(row.history.count.isMultiple(of:2))
            XCTAssertLessThanOrEqual(row.history.count, 24)
            for (index, turn) in row.history.enumerated() {
                XCTAssertTrue(turn.hasPrefix(index.isMultiple(of:2) ? "User: " : "Assistant: "))
            }
        }
    }

    func testAllReferencesRoundTripAndRejectTruncation() throws {
        let data = try JSONEncoder().encode(TuningDataset.cases)
        let rows = try JSONDecoder().decode([TuningCase].self, from:data)
        for row in rows {
            let reference = row.expected ?? "I left it by the window."
            let scored = row.evaluate(reference, truncated:false)
            XCTAssertFalse(scored.rejected,row.id)
            XCTAssertEqual(scored.value,row.task.objective ? 1 : nil,row.id)
            let truncated = row.evaluate(reference, truncated:true)
            XCTAssertTrue(truncated.rejected,row.id)
            XCTAssertEqual(truncated.value,row.task.objective ? 0 : nil,row.id)
            XCTAssertTrue(row.evaluate("  \n", truncated:false).rejected,row.id)
        }
    }

    func testNumbersCannotReceiveSubstringCredit() throws {
        let item = try fixture("math.search.01")
        XCTAssertEqual(item.evaluate(" 15\n",truncated:false).value,1)
        let wrong = item.evaluate("115",truncated:false)
        XCTAssertFalse(wrong.rejected)
        XCTAssertEqual(wrong.value,0)
        for itemText in ["A: 15", "015", "15.0", "15 boxes", "15\n15", "15!"] {
            let score = item.evaluate(itemText,truncated:false)
            XCTAssertTrue(score.rejected)
            XCTAssertEqual(score.value,0)
        }
        XCTAssertEqual(try fixture("math.search.07").evaluate("-4",truncated:false).value,1)
    }

    func testObjectStructureTypesAndStrictSyntax() throws {
        let json = try fixture("structured.search.01")
        XCTAssertEqual(json.evaluate(#"{ "count" : 3, "fruit" : "pear" }"#,truncated:false).value,1)
        for text in [#"{"fruit":"pear","count":"3"}"#, #"{"fruit":"pear","count":3,"ok":true}"#,
                     #"{"fruit":"pear","count":3,}"#, #"{"fruit":"pear","count":4,"count":3}"#,
                     #"{"fruit":"pear","count":3} extra"#, #"["pear",3]"#] {
            let invalid = json.evaluate(text,truncated:false)
            XCTAssertEqual(invalid.value,0,text)
            XCTAssertTrue(invalid.rejected,text)
        }
        XCTAssertTrue(json.evaluate(#"{"fruit":"pear","count":3.5}"#,truncated:false).rejected)
        let boolean = try fixture("structured.search.02")
        XCTAssertEqual(boolean.evaluate(#"{"inStock":0,"items":[]}"#,truncated:false).value,0)
        let tool = try fixture("tool.search.01")
        XCTAssertEqual(tool.evaluate(#"{"name":"get_time","arguments":{"city":"Bern","city":"Oslo"}}"#,truncated:false).value,0)
        let wrongCity = tool.evaluate(#"{"name":"get_time","arguments":{"city":"Bern"}}"#,truncated:false)
        XCTAssertEqual(wrongCity.value,0)
        XCTAssertFalse(wrongCity.rejected)
        XCTAssertTrue(tool.evaluate(#"{"name":"get_time","arguments":{"town":"Oslo"}}"#,truncated:false).rejected)
        let list = try fixture("structured.validation.02")
        XCTAssertTrue(list.evaluate(#"{"ids":[4,1]}"#,truncated:false).rejected)
        XCTAssertTrue(list.evaluate(#"{"ids":[4,1,"8"]}"#,truncated:false).rejected)
        XCTAssertFalse(list.evaluate(#"{"ids":[4,8,1]}"#,truncated:false).rejected)
    }

    func testOpenResponsesStayUnscoredEvenOnPathologicalText() throws {
        let item = try fixture("companion.search.01")
        let regular = item.evaluate("又看到那棵開紫花的樹了嗎？",truncated:false)
        XCTAssertNil(regular.value)
        XCTAssertFalse(regular.rejected)
        for text in [String(repeating:"重複一下",count:20), "<think>private</think>", item.instruction] {
            let flagged = item.evaluate(text,truncated:false)
            XCTAssertNil(flagged.value)
            XCTAssertTrue(flagged.rejected)
        }
    }
}

extension TuningDatasetTests {
    func testSelectedCorpusRetainsIdentityAndRejectsAmbiguousCases() throws {
        let rows = TuningDataset.cases.filter { $0.task == .math }
        let data = try JSONEncoder().encode(rows)
        let source = try TuningCorpus(data)
        let again = try JSONDecoder().decode(TuningCorpus.self,from:JSONEncoder().encode(source))
        XCTAssertEqual(source.identity,again.identity)
        XCTAssertNotEqual(source.identity,TuningDataset.version)
        XCTAssertThrowsError(try TuningCorpus(JSONEncoder().encode(rows + [rows[0]])))
        XCTAssertThrowsError(try TuningCorpus(JSONEncoder().encode(rows.filter { $0.split != .heldOut })))
        XCTAssertThrowsError(try TuningCorpus(Data(repeating:0,count:TuningCorpus.byteLimit+1)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [[String:Any]])
        json[0]["id"] = "=1+2"
        XCTAssertThrowsError(try TuningCorpus(JSONSerialization.data(withJSONObject:json)))
        json[0]["id"] = "safe"
        json[0]["expected"] = "invalid"
        XCTAssertThrowsError(try TuningCorpus(JSONSerialization.data(withJSONObject:json)))
    }
}
