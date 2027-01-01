import XCTest
@testable import Veloxity

final class WatchTests: XCTestCase {
    func testVoiceEnvelopeFitsLiveWatchTransport() throws {
        let bytes = Data(repeating:42,count:60_000)
        let data = try WristRequest.transcribe(bytes,"en_US").encoded()
        XCTAssertLessThan(data.count,64_000)
        guard case let .transcribe(audio,locale) = try WristRequest.decode(data) else { return XCTFail() }
        XCTAssertEqual(bytes,audio)
        XCTAssertEqual(locale,"en_US")
    }

    func testWatchCommandsAreBoundToOneEnabledDotAndRequest() throws {
        let key = UUID()
        let dot = WristDot(id:"maple",name:"Maple",enabled:true)
        let action = WristRequest.send(dot.id,"  Notes  ",key)
        let decoded = try JSONDecoder().decode(WristRequest.self, from: JSONEncoder().encode(action))
        let command = try XCTUnwrap(decoded.instruction(in:[dot]))
        XCTAssertEqual(command.key,key)
        XCTAssertEqual(command.text,"Notes")
        XCTAssertNil(action.instruction(in:[]))
        XCTAssertNil(action.instruction(in:[WristDot(id:"maple",name:"Maple",enabled:false)]))
        XCTAssertNil(WristRequest.send(dot.id,"  ",key).instruction(in:[dot]))
        XCTAssertNil(WristRequest.send(dot.id,String(repeating:"🙂",count:1501),key).instruction(in:[dot]))
    }

    func testWatchInboxHasNoPrivateOrGroupContext() throws {
        let work = try StudioSnapshot.parse(["dots":[["id":"a","name":"A","enabled":true,"environment":"shared","knowledge":"hidden"]],
             "groups":[],"schedules":[],"models":[],"runs":[
                ["id":"one","dotId":"a","task":"hello","status":"completed"],
                ["id":"team","groupId":"t","participantIds":["a"],"task":"hidden","status":"completed"]]])
        var local = LocalThread(title:"hidden")
        local.bot = true
        local.turns = [LocalTurn(role:"assistant",content:"hidden")]
        local.locked = true
        let inbox = WatchRelay.inbox(work,threads:[local])
        XCTAssertEqual(inbox.messages.map(\.id),["one"])
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(inbox),as:UTF8.self).contains("hidden"))
        local.locked = false
        XCTAssertEqual(WatchRelay.inbox(work,threads:[local]).messages.count,2)
        local.deleted = Date()
        XCTAssertEqual(WatchRelay.inbox(work,threads:[local]).messages.count,1)
    }
}

final class ManagedAccessRecoveryTests: XCTestCase {
    func testEnrollmentDistinguishesTransportFailureFromRefusal() {
        let device = ManagedAccess.enrolled(String(repeating:"a",count:64))
        XCTAssertEqual(device.preflight(nil), .unverified)
        XCTAssertEqual(device.preflight(.init(supported:true,deviceAllowed:nil)), .unverified)
        XCTAssertEqual(device.preflight(.init(supported:false,deviceAllowed:false)), .denied)
        XCTAssertEqual(device.preflight(.init(supported:false,deviceAllowed:true)), .allowed)
        XCTAssertEqual(ManagedAccess.invalid.preflight(nil), .denied)
        XCTAssertEqual(ManagedAccess.unmanaged.preflight(nil), .allowed)
    }

    func testBoundSessionRequiresVerifiedAccountOrExpiredLogin() {
        let valid = Data(#"{"id":"me"}"#.utf8)
        let denial = Data(#"{"code":"managed_device_denied"}"#.utf8)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:200,body:valid), .allowed)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:200,body:Data()), .unverified)
        let suspended = Data(#"{"id":"me","status":"SUSPENDED"}"#.utf8)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:200,body:suspended), .unverified)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:401,body:Data()), .allowed)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:403,body:denial), .denied)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:403,body:Data()), .unverified)
        XCTAssertEqual(ManagedAccess.sessionVerdict(status:500,body:valid), .unverified)
    }

    func testWatchKeepsDeviceDenialSeparateFromExpiredLogin() {
        XCTAssertEqual(WatchRelay.failureCode(status:401), "login")
        XCTAssertEqual(WatchRelay.failureCode(status:403), "denied")
        XCTAssertEqual(WatchRelay.failureCode(status:451), "denied")
        XCTAssertEqual(WatchRelay.failureCode(status:500), "unavailable")
    }
}

extension WatchTests {
    private func run(_ values:Object = [:]) throws -> StudioRun {
        let base:Object = ["id":"one","dotId":"a","task":"hello","status":"running","steps":2]
        return try JSONDecoder().decode(StudioRun.self,from:JSONSerialization.data(withJSONObject:base.merging(values) { _,new in new }))
    }

    func testActivityPublishesOnlyMatchingSingleDotWorkAndExplicitDiscoveries() throws {
        let run = try run(["events":[
            ["type":"started","text":"sensitive model","createdAt":"2026-12-07T05:00:03Z"],
            ["type":"work","text":"sensitive draft"],
            ["type":"discovery","text":"sensitive peer","dotId":"other"],
            ["type":"discovery","text":"gap","dotId":"a","createdAt":"2026-12-07T05:00:03.102Z"],
            ["type":"other","text":"sensitive audit"]]])
        let reply = WatchRelay.activity(run,dot:"a")
        XCTAssertEqual(reply.messages.first?.steps,2)
        XCTAssertEqual(reply.events?.map(\.type),["started","work","discovery"])
        XCTAssertEqual(reply.events?.compactMap(\.text),["gap"])
        XCTAssertEqual(reply.events?.compactMap(\.date).count,2)
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(reply),as:UTF8.self).contains("sensitive"))
        XCTAssertEqual(WatchRelay.activity(run,dot:"other").error,"missing")
        XCTAssertEqual(WatchRelay.activity(try self.run(["groupId":"team"]),dot:"a").error,"missing")
        XCTAssertEqual(WatchRelay.activity(try self.run(["participantIds":["a","b"]]),dot:"a").error,"missing")
    }

    func testWatchControlsAreDerivedFromCurrentServerState() throws {
        for (state,action) in ["queued":"pause","running":"pause","paused":"resume","failed":"","completed":"","cancelled":""] {
            let message = WatchRelay.activity(try run(["status":state]),dot:"a").messages.first
            XCTAssertEqual(message?.control,action.isEmpty ? nil : action)
        }
        let control = WristRequest.control("a","one","pause")
        guard case .control("a","one","pause") = try WristRequest.decode(control.encoded()) else { return XCTFail() }
    }

    func testDiscoveryAndMarkdownPagesStayWithinPairedTransportBounds() throws {
        let events = (0..<140).map { _ in ["type":"discovery","dotId":"a","text":String(repeating:"💜",count:1000)] }
        let activity = WatchRelay.activity(try run(["events":events]),dot:"a")
        XCTAssertFalse(try XCTUnwrap(activity.events).isEmpty)
        XCTAssertLessThan(try JSONEncoder().encode(activity).count,60_000)
        let text = String(repeating:"a" + String(repeating:"\u{301}",count:28),count:3000)
        var output = "", offset:Int? = 0
        while let start = offset {
            let page = WristReply.page(text,offset:start)
            XCTAssertLessThan(try JSONEncoder().encode(page).count,60_000)
            output += try XCTUnwrap(page.text)
            offset = page.next
        }
        XCTAssertEqual(output,text)
        XCTAssertEqual(WristReply.page(text,offset:-1).error,"missing")
    }
}

extension WatchTests {
    func testCrowdedInboxKeepsActiveWorkAndBoundsLargePreviews() throws {
        let dots:[Object] = (0..<32).map { index in
            ["id":"dot-\(index)","name":String(repeating:"名",count:64),"enabled":true,"environment":"isolated"]
        }
        let task = String(repeating:"🥗",count:300)
        var runs:[Object] = (0..<80).map { index in
            ["id":"finished-\(index)","dotId":"dot-0","task":task,"status":"completed","updatedAt":"2026-12-07T06:00:00Z"]
        }
        runs.append(["id":"active","dotId":"dot-1","task":"active","steps":1,"status":"running","updatedAt":"2026-12-07T01:00:00Z"])
        let snapshot = try StudioSnapshot.parse(["dots":dots,"runs":runs,"schedules":[],"groups":[],"models":[]])
        let inbox = WatchRelay.inbox(snapshot,threads:[])
        XCTAssertEqual(inbox.messages.count,40)
        XCTAssertEqual(inbox.messages.first?.id,"active")
        XCTAssertEqual(inbox.messages.first?.steps,1)
        XCTAssertLessThan(try JSONEncoder().encode(inbox).count,60_000)
    }
}
