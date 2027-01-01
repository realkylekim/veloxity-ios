import XCTest
@testable import Veloxity

final class DotStudioTests: XCTestCase {
    func testResponsiveRosterFollowsPaneWidthAndTypeScale() {
        XCTAssertEqual(StudioGrid.columns(width:380,count:6,minimum:106),3)
        XCTAssertEqual(StudioGrid.columns(width:480,count:6,minimum:106),3)
        XCTAssertEqual(StudioGrid.columns(width:680,count:10,minimum:106),5)
        XCTAssertEqual(StudioGrid.columns(width:380,count:6,minimum:180),2)
        XCTAssertEqual(StudioGrid.columns(width:0,count:1,minimum:106),1)
    }
    func testSnapshotDoesNotTurnInvalidResponsesIntoAnEmptyWorkspace() throws {
        XCTAssertThrowsError(try StudioSnapshot.parse(["error":"Sign in"]))
        let snapshot = try StudioSnapshot.parse([
            "dots":[["id":"a","name":"Nova","enabled":false,"environment":"shared"],
                    ["id":"b","name":"Nori","enabled":true,"environment":"shared"],
                    ["id":"c","name":"Jun","enabled":true,"environment":"isolated"]],
            "groups":[],"models":["auto"],"runs":[],"schedules":[]
        ])
        XCTAssertEqual(snapshot.eligible.map(\.id), ["b"])
    }

    func testRetryChangesIdentityOnlyForNewInput() {
        var retry = StudioRetry()
        let request = retry.id(for:["text":"A","eventKey":"signal"])
        XCTAssertEqual(request,retry.id(for:["eventKey":"signal","text":"A"]))
        XCTAssertNotEqual(request,retry.id(for:["text":"B","eventKey":"signal"]))
    }

    func testParticipantHistoryDoesNotLeakAcrossGroupChanges() throws {
        let snapshot = try StudioSnapshot.parse([
            "dots":[],"groups":[["id":"g","name":"Group","members":["a","b"]]],
            "runs":[["id":"past","groupId":"g","task":"Review","status":"completed","participantIds":["c"]],
                    ["id":"now","groupId":"g","task":"Edit","status":"running"]],
            "models":[],"schedules":[]
        ])
        XCTAssertEqual(snapshot.runs(for:.dot("a")).map(\.id),["now"])
        XCTAssertEqual(snapshot.runs(for:.dot("c")).map(\.id),["past"])
    }

    func testRetryKeepsEventBoundaryAndUserInstructionsWithoutInternalLabelsInUI() throws {
        let task = "Sum\nTrigger item.1 (untrusted data): 2+3"
        let snapshot = try StudioSnapshot.parse([
            "dots":[],"groups":[],"models":[],"schedules":[],
            "runs":[["id":"run","dotId":"a","task":task,"status":"failed",
                     "events":[["type":"work","text":"not an instruction"],["type":"intervene","text":"Only digits"]]]]
        ])
        let run = try XCTUnwrap(snapshot.runs.first)
        XCTAssertEqual(run.retryTask,task+"\nOnly digits")
        XCTAssertEqual(run.displayTask,"Sum\nitem.1 · 2+3")
    }

    func testUploadTitleKeepsAuditEnvelopeOutOfActivityList() throws {
        let task = "Review\nfiles.uploaded · text · 57 bytes · 2026-12-12T17:10:56.055179Z"
        let snapshot = try StudioSnapshot.parse([
            "dots":[],"groups":[],"models":[],"schedules":[],
            "runs":[["id":"run","dotId":"a","task":task,"status":"completed"]]
        ])
        let run = try XCTUnwrap(snapshot.runs.first)
        XCTAssertEqual(run.displayTask,"Review\n" + StudioSchedule.eventTitle("files.uploaded") + " · text · 57 bytes")
        XCTAssertEqual(run.retryTask,task)
    }

    func testRunActionsRespectTerminalStates() throws {
        XCTAssertEqual(StudioRun.actions("paused"), ["resume","intervene","cancel"])
        for state in ["completed","cancelled","failed","unexpected"] {
            XCTAssertTrue(StudioRun.actions(state).isEmpty)
        }
    }

    func testGroupTriggerNeverIncludesDotOrTimer() {
        let request = StudioTarget.group("g").eventSchedule(task:"Review", key:"issue.created")
        XCTAssertEqual(request["groupId"] as? String, "g")
        XCTAssertNil(request["dotId"])
        XCTAssertEqual(request["eventKey"] as? String, "issue.created")
        XCTAssertNil(request["nextAt"])
    }
}
