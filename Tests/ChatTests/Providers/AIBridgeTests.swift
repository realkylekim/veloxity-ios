import XCTest
@testable import Veloxity

/// The app's side of the engine: what conversations, Dots and tools go through.
final class AIBridgeTests:AIEngineCase {
    private struct Door:AgentWarden {
        func access(_ tool:AgentTool) async -> AgentAccess { .read }
        func approve(_ tool:AgentTool,_ preview:AgentPreview) async -> Bool { true }
        func disclose(_ tool:AgentTool,_ outcome:AgentOutcome,to reader:AgentReader) async -> Bool { true }
        func mayRunAlone(_ tool:AgentTool,_ arguments:AgentArguments) async -> Bool { true }
        func record(_ tool:AgentTool,_ outcome:AgentOutcome?,reader:AgentReader,changed:Bool) async {}
        func progress(_ text:String?) async {}
    }
    private static let keys = ["independentLocalMode","inferencePolicy","local.selected",CustomProvider.selection,AIHub.space]
    private var before:[Any?] = []
    override func setUpWithError() throws {
        try super.setUpWithError()
        // Nobody is there to answer a sheet.
        MainActor.assumeIsolated { AIConsent.shared.present = nil; AIConsent.shared.preview = nil; AIConsent.shared.move = nil; AIConsent.shared.shield = nil }
        before = Self.keys.map { UserDefaults.standard.object(forKey:$0) }
        for key in Self.keys { UserDefaults.standard.removeObject(forKey:key) }
        AIHub.shared.use(engine)
    }
    override func tearDownWithError() throws {
        MainActor.assumeIsolated { AIConsent.shared.present = nil; AIConsent.shared.preview = nil; AIConsent.shared.forget() }
        AIHub.shared.use(nil)
        for (key,value) in zip(Self.keys,before) { UserDefaults.standard.set(value,forKey:key) }
        try super.tearDownWithError()
    }
    private func connect(_ p:AIProvider,for task:AITask = .chat) async throws -> AIPlace {
        try await AIHub.shared.keep(p)
        let place = AIPlace.model(p.models[0].id)
        try await AIHub.shared.choose(place,for:task)
        return place
    }
    private func reply(_ body:@escaping @Sendable (AIRequest,AILine) throws -> [AIEvent]) { AIAdapters.all[.custom] = AIFakeAdapter(reply:body) }

    func testAConversationLeavesOnlyWhenThePersonAgrees() async throws {
        reply { r,_ in [.text("fine"),.stop(.done)] }
        let home = provider("home","192.168.1.9")
        let far = provider("far","far.invalid")
        XCTAssertEqual(home.reach,.network); XCTAssertEqual(far.reach,.internet)
        for fleeting in [false,true] {
            var place = HybridRuntime.Placement(); place.conversation = UUID(); place.fleeting = fleeting
            let asked = AICapture(0), agree = AICapture(false)
            await MainActor.run { AIConsent.shared.move = { p,start in XCTAssertEqual(p.id,far.id); XCTAssertEqual(start,.network); asked.change { $0 += 1 }; return agree.value } }
            func say() async throws -> String { try await HybridRuntime.$placement.withValue(place) { try await CustomProvider.routed { try await $0.complete(.init(instruction:"",text:"hi")) } } }
            _ = try await connect(home)
            let near = try await say(); XCTAssertEqual(near,"fine"); XCTAssertEqual(asked.value,0)
            try await Task.sleep(for:.milliseconds(30))
            _ = try await connect(far)
            do { _ = try await say(); XCTFail("Sent without a yes") } catch let f as AIFault { XCTAssertEqual(f.kind,.notAllowed) }
            agree.change { $0 = true }
            let away = try await say(); XCTAssertEqual(away,"fine")
            // Asked once, and a new conversation is free to begin there.
            _ = try await say(); XCTAssertEqual(asked.value,2)
            place.conversation = UUID(); _ = try await say(); XCTAssertEqual(asked.value,2)
        }
    }
    func testAConversationKeepsItsTurnsAndArrivesInPieces() async throws {
        let seen = AICapture<AIRequest?>(nil), shown = AICapture<[String]>([])
        reply { r,_ in seen.change { $0 = r }; return [.text("Hel"),.text("lo"),.stop(.done)] }
        _ = try await connect(provider())
        XCTAssertTrue(CustomProvider.active)
        let text = try await CustomProvider.routed { try await $0.complete(.init(instruction:"Be kind.",history:["User: a","Assistant: b"],text:"c",effort:"ultra")) { t in shown.change { $0.append(t) } } }
        XCTAssertEqual(text,"Hello")
        XCTAssertEqual(shown.value.last,"Hello")
        let r = try XCTUnwrap(seen.value)
        XCTAssertEqual(r.system,"Be kind.")
        XCTAssertEqual(r.messages.map(\.role),[.user,.assistant,.user])
        XCTAssertEqual(r.messages.map(\.text),["a","b","c"])
        XCTAssertEqual(r.effort,.high)
    }
    func testAnotherModelTakesOverInTheSameHistory() async throws {
        reply { r,line in [.text(line.provider.name),.stop(.done)] }
        let first = provider("one"), second = provider("two")
        _ = try await connect(first)
        let space = HybridRuntime.deviceSpace
        XCTAssertEqual(space,"direct-workspace-" + first.id.uuidString)
        _ = try await connect(second)
        XCTAssertEqual(CustomProvider.selected,second.id.uuidString)
        XCTAssertEqual(HybridRuntime.deviceSpace,space)
        let text = try await CustomProvider.routed { try await $0.complete(.init(instruction:"",history:["User: a","Assistant: one"],text:"b")) }
        XCTAssertEqual(text,"two")
        XCTAssertThrowsError(try ChatAPI().request("auth/me"))
        try await AIHub.shared.remove(second.id)
        XCTAssertNotEqual(CustomProvider.selected,second.id.uuidString)
    }
    func testADotUsesItsOwnModel() async throws {
        reply { r,line in [.text(line.provider.name),.stop(.done)] }
        let first = provider("one"), second = provider("two")
        _ = try await connect(first)
        try await AIHub.shared.keep(second)
        let dot = CustomProvider.dot("studio-7")
        try await AIHub.shared.configure { $0.dots[dot] = AIDotModels(main:.model(second.models[0].id)) }
        let input = CustomProvider.Prompt(instruction:"",text:"hi",mode:"dot")
        let own = try await HybridRuntime.$placement.withValue(.init(dot:dot)) { try await CustomProvider.routed { try await $0.complete(input) } }
        let other = try await CustomProvider.routed { try await $0.complete(input) }
        XCTAssertEqual(own,"two"); XCTAssertEqual(other,"one")
    }
    /// A call and a companion speak with the Dot's own models, and leave no farther than the conversation may.
    func testACallUsesTheDotsOwnModelAndKeepsTheConversationNear() async throws {
        reply { r,line in [.text(line.provider.name),.stop(.done)] }
        let first = provider("one"), second = provider("two")
        _ = try await connect(first)
        try await AIHub.shared.keep(second)
        try await AIHub.shared.configure { $0.dots[CustomProvider.dot(PersonalSettings.companion)] = AIDotModels(main:.model(second.models[0].id)) }
        func say(_ agent:String) async throws -> String {
            try await HybridRuntime.acting(as:agent,in:UUID()) { try await HybridRuntime.local(instruction:"",history:[],prompt:"hi",images:[],mode:"voice") { _ in } }
        }
        let companion = try await say(PersonalSettings.companion), main = try await say(PersonalSettings.main)
        XCTAssertEqual(companion,"two"); XCTAssertEqual(main,"one")
        // It began at home, so the call may not take it out unasked.
        let home = provider("home","192.168.1.9"), talk = UUID(), asked = AICapture(0)
        await MainActor.run { AIConsent.shared.move = { _,_ in asked.change { $0 += 1 }; return false } }
        try await AIHub.shared.keep(home); try await AIHub.shared.choose(.model(home.models[0].id),for:.voice)
        func call() async throws -> String { try await HybridRuntime.acting(as:PersonalSettings.main,in:talk) { try await HybridRuntime.local(instruction:"",history:[],prompt:"hi",images:[],mode:"voice") { _ in } } }
        let near = try await call(); XCTAssertEqual(near,"home")
        try await Task.sleep(for:.milliseconds(30))
        try await AIHub.shared.choose(.model(first.models[0].id),for:.voice)
        do { _ = try await call(); XCTFail("Left without a yes") } catch let f as AIFault { XCTAssertEqual(f.kind,.notAllowed) }
        XCTAssertEqual(asked.value,1)
    }
    func testTheKeyboardOffersTheProvider() async throws {
        let before = KeyboardShare.engines; defer { KeyboardShare.engines = before }
        await MainActor.run { KeyboardDeck.publish() }; XCTAssertFalse(KeyboardShare.engines.contains("provider"))
        _ = try await connect(provider())
        await MainActor.run { KeyboardDeck.publish() }; XCTAssertTrue(KeyboardShare.engines.contains("provider"))
    }
    func testMemoriesNeedTheirOwnPermission() async throws {
        let sent = AICapture(0)
        reply { _,_ in sent.change { $0 += 1 }; return [.text("ok"),.stop(.done)] }
        var p = provider()
        _ = try await connect(p)
        let input = CustomProvider.Prompt(instruction:"They like tea.",text:"hi",holds:[.memories])
        await failure(.notAllowed) { _ = try await CustomProvider.routed { try await $0.complete(input) } }
        XCTAssertEqual(sent.value,0)
        XCTAssertFalse(AIHub.shared.allows(.memories,for:.companion))
        p.grants.answers[.memories] = .allow
        try await AIHub.shared.keep(p)
        XCTAssertTrue(AIHub.shared.allows(.memories,for:.companion))
        _ = try await CustomProvider.routed { try await $0.complete(input) }
        XCTAssertEqual(sent.value,1)
    }
    func testToolsRunThroughTheSessionAndItsAnswerGoesBack() async throws {
        reply { r,_ in
            if let result = r.messages.last?.parts.compactMap({ if case .result(let v) = $0 { v } else { nil } }).first { return [.text("It says " + result.text),.stop(.done)] }
            return [.call(AIToolCall(id:"1",name:"look",arguments:["what":"sky"])),.stop(.tools)]
        }
        var p = provider(); p.grants.answers[.toolResults] = .allow
        p.models[0].facts[.tools] = .init(answer:.yes,source:.person)
        _ = try await connect(p)
        let ran = AICapture<[String]>([])
        let tool = AgentTool(name:"look",about:"Looks.",fields:[.init("what",.text,"what",needed:true)],source:"web",progress:"") { input in
            ran.change { $0.append(input["what"] ?? "") }
            return AgentOutcome(text:"blue")
        }
        let session = AgentSession([tool],warden:Door())
        let text = try await CustomProvider.routed { try await $0.converse(.init(instruction:"",text:"look up"),session) { _ in } }
        XCTAssertEqual(ran.value,["sky"])
        XCTAssertTrue(text.hasPrefix("It says ")); XCTAssertTrue(text.contains("blue"))
        let reader = await session.reader
        XCTAssertEqual(reader,.service(id:p.id.uuidString,name:p.name))
    }
    func testAToolThatCouldNotDoItIsReportedAsFailed() async throws {
        let seen = AICapture<[Bool]>([])
        reply { r,_ in
            if let result = r.messages.last?.parts.compactMap({ if case .result(let v) = $0 { v } else { nil } }).first { seen.change { $0.append(result.failed) }; return [.text("ok"),.stop(.done)] }
            return [.call(AIToolCall(id:"1",name:"look",arguments:["what":"sky"])),.stop(.tools)]
        }
        var p = provider(); p.grants.answers[.toolResults] = .allow
        p.models[0].facts[.tools] = .init(answer:.yes,source:.person)
        _ = try await connect(p)
        for broken in [true,false] {
            let tool = AgentTool(name:"look",about:"Looks.",fields:[.init("what",.text,"what",needed:true)],source:"web",progress:"") { _ in
                if broken { throw AgentProblem("It is dark.") }
                return AgentOutcome(text:"blue")
            }
            _ = try await CustomProvider.routed { try await $0.converse(.init(instruction:"",text:"look up"),AgentSession([tool],warden:Door())) { _ in } }
        }
        XCTAssertEqual(seen.value,[true,false])
    }
    func testASearchWithoutSourcesIsNotShownAsOne() async throws {
        let sources = AICapture(false)
        reply { _,_ in [.text("Because.")] + (sources.value ? [.source(url:"https://example.org/a",title:nil),.source(url:"file:///x",title:nil)] : []) + [.stop(.done)] }
        _ = try await connect(provider())
        do { _ = try await CustomProvider.search("search",text:"why",notes:""); XCTFail("No sources") } catch is CustomProvider.Failure {}
        sources.change { $0 = true }
        let text = try await CustomProvider.search("search",text:"why",notes:"")
        XCTAssertEqual(text,"Because.\n\nhttps://example.org/a")
    }
    func testAnExerciseFallsBackToThreeLines() async throws {
        reply { r,_ in
            if r.schema != nil { throw AIFault(.rejected,"No structured answers.") }
            return [.text("Two and two?\nCount.\nFour."),.stop(.done)]
        }
        _ = try await connect(provider())
        let card = try await CustomProvider.routed { try await $0.exercise(.init(instruction:"Make one.",text:"sums",mode:"study")) }
        XCTAssertEqual(card.question,"Two and two?"); XCTAssertEqual(card.answer,"Four.")
    }
    func testPicturesVoiceAndVectors() async throws {
        var p = provider()
        for ability in [AIAbility.imageMaking,.speech,.transcription,.embeddings] { p.models[0].facts[ability] = .init(answer:.yes,source:.person) }
        p.grants.answers[.audio] = .allow
        let place = try await connect(p)
        try await AIHub.shared.configure { r in for t in [AITask.image,.speech,.transcription,.embeddings] { r.choices[t] = [place] } }
        let one = try XCTUnwrap(CustomProvider.profiles().first)
        // A recording that cannot be made safe here is not sent without a yes.
        do { _ = try await one.transcription(wav:Data("said".utf8)); XCTFail("Sent unasked") } catch {}
        var asked = 0
        await MainActor.run { AIConsent.shared.shield = { question in asked += 1; XCTAssertEqual(question.reason,.audio); return true } }
        let file = try await one.image("a cat"), sound = try await one.speech("hi",voice:"x"), words = try await one.transcription(wav:Data("said".utf8)), vectors = try await one.embeddings(["abc"])
        XCTAssertEqual(file.bytes,Data("a cat".utf8)); XCTAssertEqual(sound,Data("hi".utf8)); XCTAssertEqual(words,"said"); XCTAssertEqual(vectors,[[3]])
        _ = try await one.transcription(wav:Data("more".utf8)); XCTAssertEqual(asked,1)
    }
    func testOnlyModelsKnownToSeeAreOfferedForPhotos() async throws {
        var p = provider("vision-by-name"), q = provider("reader")
        q.models[0].facts[.vision] = .init(answer:.yes,source:.service)
        _ = try await connect(p); try await AIHub.shared.keep(q)
        XCTAssertEqual(PhotoModel.providerModels(AIHub.shared.state),[.provider(id:q.id.uuidString,model:"reader")])
        let scope = PhotoModel.Scope.provider(p.id.uuidString)
        XCTAssertFalse(PhotoModel.Scope.provider("another").permits(.provider(id:q.id.uuidString,model:"reader"),count:1))
        XCTAssertNil(scope.current)
        q.grants.answers[.photos] = .never; try await AIHub.shared.keep(q)
        XCTAssertTrue(PhotoModel.providerModels(AIHub.shared.state).isEmpty)
        p.name = "x"
    }
    func testOldConnectionsMoveWithTheirKeysAndChoices() async throws {
        var a = AIMigration.Old(), b = AIMigration.Old()
        a.name = "Mine"; a.base = "https://api.anthropic.com/v1"; a.key = "test-a"; a.model = "m1"; a.routes = #"{"voice":"m2","vision":"m1"}"#; a.fallback = b.id; a.headers = #"{"X-Team":"red"}"#; a.reasoning = "high"
        b.name = "Own"; b.base = "https://ai.example.invalid/v1"; b.key = "test-b"; b.model = "x"; b.parameters = #"{"temperature":0.2}"#
        try await AIMigration.move([a,b],selected:a.id.uuidString,to:engine)
        let state = engine.registry.snapshot.value
        XCTAssertEqual(state.provider(a.id)?.dialect,.anthropic)
        XCTAssertEqual(state.provider(a.id)?.effort,.high)
        XCTAssertEqual(state.provider(b.id)?.extra?["temperature"],0.2)
        XCTAssertEqual(state.routing.choices[.chat],[.model(.init(provider:a.id,name:"m1")),.model(.init(provider:b.id,name:"x"))])
        XCTAssertEqual(state.routing.choices[.voice],[.model(.init(provider:a.id,name:"m2"))])
        XCTAssertEqual(state.model(.init(provider:a.id,name:"m1"))?.can(.vision).answer,.yes)
        let secret = try XCTUnwrap(vault.accounts(a.id).first)
        XCTAssertEqual(secret.key,"test-a"); XCTAssertEqual(secret.headers,["X-Team":"red"])
        for file in try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
            XCTAssertFalse((try? String(contentsOf:file,encoding:.utf8))?.contains("test-a") == true,file.lastPathComponent)
        }
    }
    func testNothingGoesToTheCloudWhileADeviceModelIsChosen() async throws {
        let sent = AICapture(0)
        reply { _,_ in sent.change { $0 += 1 }; return [.text("cloud"),.stop(.done)] }
        let p = provider()
        try await AIHub.shared.keep(p)
        var ask = ask([]); ask.chain = nil
        try await AIHub.shared.configure { $0.choices[.chat] = [.device] }
        ask.device = { _ in AIFakeAdapter.events([.text("here"),.stop(.done)]) }
        let text = try await answer(ask).text
        XCTAssertEqual(text,"here"); XCTAssertEqual(sent.value,0)
    }
    func testOnlyFixedLinesOfASettingAreTakenForTheAppsOwn() async {
        let guide = await ComputerTools.guide
        let personal = "- \"Lena Obermoser's Mac\"; over SSH; for: her thesis\nToday: dinner with Jonas Weidinger"
        let session = await AgentSession([],warden:Door(),note:guide + "\n" + personal,plain:guide)
        let setting = session.setting, own = ShieldSession.lines(session.own(setting))
        XCTAssertTrue(own.contains { $0.hasPrefix("You have real computers") })
        XCTAssertFalse(own.contains { $0.contains("Obermoser") || $0.contains("Weidinger") })
        var shield = ShieldSession(mode:.strict); shield.own = own
        let out = shield.cover(AIRequest(model:"m",system:setting,messages:[])).system
        XCTAssertFalse(out.contains("Obermoser")); XCTAssertFalse(out.contains("Weidinger")); XCTAssertTrue(out.contains(guide.split(separator:"\n")[0]))
        // A session that says nothing about its note has only its first line exempt.
        let plain = await AgentSession([],warden:Door(),note:personal)
        XCTAssertEqual(ShieldSession.lines(plain.own(plain.setting)).count,1)
    }
    func testDeletedConversationsTakeTheirStandInsAlong() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let archive = try ChatArchive(user:"test",base:root), chats = ["one","two","three","kept"].map { LocalThread(title:$0) }, vault = engine.shield.vault
        for chat in chats {
            try archive.store(chat)
            _ = try await vault.cover(AIRequest(model:"m",system:"",messages:[AIMessage(.user,"owl@wind.example")]),scope:.init(conversation:chat.id,provider:UUID()),session:.init())
        }
        let before = await vault.summary().count; XCTAssertEqual(before,4)
        // One by itself, two at once.
        var alone = chats[0]; alone.deleted = Date(); alone.updated = Date(); try archive.store(alone)
        try archive.trashConversations([chats[1].id,chats[2].id])
        for _ in 0..<100 { if await vault.summary().count == 1 { break }; try await Task.sleep(for:.milliseconds(20)) }
        let left = await vault.summary().map(\.scope.conversation); XCTAssertEqual(left,[chats[3].id])
    }
    /// "Don't send" is the person's own choice, and is told as that. The engine drops notes on the way, so a mark carries it.
    func testADeclinedPreviewIsNotTheProvidersFault() {
        let mine = AIEngine.fault(AIFault.kept("x")), theirs = AIEngine.fault(AIFault(.notAllowed,"x"))
        XCTAssertTrue(mine.declined); XCTAssertFalse(theirs.declined)
        XCTAssertNotEqual(mine.errorDescription,theirs.errorDescription)
    }
}
