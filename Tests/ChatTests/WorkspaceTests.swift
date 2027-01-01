import Photos
import UserNotifications
import UniformTypeIdentifiers
import AVFoundation
import Speech
import XCTest
import CryptoKit
@testable import Veloxity

private final class FixtureProtocol:URLProtocol,@unchecked Sendable {
    static let userID = UUID().uuidString
    static let imageData = UIImage(named:"Dot0")?.pngData() ?? Data()
    override class func canInit(with request:URLRequest)->Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        var result:Object = [:], status = 200
        switch path {
        case "/api/v1/auth/me": result = ["id":Self.userID,"name":"Tester"]
        case "/api/v1/files": result = ["items":[["id":"f1","name":"Notes","kind":"folder"]]]
        case "/api/v1/chat/images":
            respond(Self.imageData,type:"image/png",status:200)
            return
        case "/api/v1/plugins": result = ["id":Self.userID,"status":"queued"]
        case "/api/v1/plugins/"+Self.userID:
            result = ["id":Self.userID,"status":"completed","result":["text":"Result [1]","sources":[["id":1,"url":"https://example.org/"]]]]
        case "/api/v1/chat/completions":
            if request.url?.host == "fixture.invalid", request.url?.path == "/api/v1/chat/completions",
               request.value(forHTTPHeaderField:"X-Partial") == "1" {
                respond(Data("data: {\"choices\":[{\"delta\":{\"content\":\"Partial\"}}]}\n\n".utf8),type:"text/event-stream",status:200)
                return
            }
            respond(Data("data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\ndata: [DONE]\n\n".utf8),type:"text/event-stream",status:200); return
        default: result = ["error":"Unknown route"]; status = 404
        }
        respond(try! JSONSerialization.data(withJSONObject:result),type:"application/json",status:status)
    }
    private func respond(_ data:Data,type:String,status:Int) {
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":type])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor final class WorkspaceTests:XCTestCase {
    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        let original = defaults.string(forKey:"inferencePolicy")
        defaults.set("automatic",forKey:"inferencePolicy")
        addTeardownBlock { UserDefaults.standard.set(original,forKey:"inferencePolicy") }
    }
    func fixture()->ChatAPI {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        return ChatAPI(session:URLSession(configuration:config),host:URL(string:"https://fixture.invalid")!)
    }
    func testNativeWorkspaceRoutesAndStreaming() async throws {
        let workspace = NativeWorkspace(api:fixture())
        workspace.open(.files); await workspace.requestTask?.value
        XCTAssertEqual(workspace.rows.first?.title,"Notes")
        workspace.open(.draft("Hello native")); await workspace.requestTask?.value
        XCTAssertEqual(workspace.dock.textView.text,"Hello native")
        workspace.sendOrStop(); await workspace.streamTask?.value
        XCTAssertEqual(workspace.thread?.turns.map(\.content),["Hello native","Hello"])
        workspace.open(.history); await workspace.requestTask?.value
        XCTAssertTrue(workspace.rows.contains{$0.title == "Hello native"})
    }
    func testDotStreamHasOneWriterAndClearsItsWorkingIndicator() async throws {
        // This fixture asserts the loopback transport, even after offline model tests.
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode","inferencePolicy"]
        let saved = keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,saved) { defaults.set(value,forKey:key) } }
        defaults.set(false,forKey:keys[0])
        defaults.set(IntelligencePolicy.cloudOnly.rawValue,forKey:keys[1])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let dot = NativeWorkspace(api:fixture())
        let home = NativeWorkspace(api:fixture())
        dot.botMode = true
        home.inlineHome = true
        dot.siblingRoom = home
        home.siblingRoom = dot
        let chat = LocalThread(title:"Dot",bot:true)
        for room in [dot,home] {
            room.loadViewIfNeeded()
            let store = try ChatArchive(user:"shared",base:root)
            if store.threads.isEmpty { try store.store(chat) }
            room.archive = store
            room.thread = chat
            room.showChat()
        }
        var states = [Bool]()
        dot.streamChanged = { states.append($0) }
        dot.dock.textView.text = "Research astronomy"
        dot.sendOrStop()
        XCTAssertEqual(states,[true])
        func hasProgress(_ view:UIView)->Bool {
            view.accessibilityIdentifier == "dot-progress" || view.subviews.contains(where:hasProgress)
        }
        XCTAssertEqual(dot.thread?.turns.count,2)
        let cell = dot.tableView(dot.table,cellForRowAt:IndexPath(row:1,section:0))
        // Creating the task alone is not evidence the agent has read the message.
        XCTAssertFalse(hasProgress(cell))
        XCTAssertNil(dot.thread?.turns.first?.dotReadAt)
        XCTAssertTrue(home.receivingElsewhere)
        XCTAssertFalse(home.dock.action.isEnabled)
        home.dock.textView.text = "Follow up"
        home.sendOrStop()
        XCTAssertNil(home.streamTask)
        XCTAssertEqual(home.dock.textView.text,"Follow up")
        await dot.streamTask?.value
        XCTAssertEqual(states,[true,false])
        XCTAssertTrue(home.dock.action.isEnabled)
        XCTAssertEqual(home.thread?.turns.last?.content,"Hello")
        home.sendOrStop()
        XCTAssertFalse(dot.canTalk)
        await home.streamTask?.value
        XCTAssertTrue(dot.canTalk)
        XCTAssertEqual(dot.thread?.turns.map(\.content),["Research astronomy","Hello","Follow up","Hello"])
    }

    func testLocalVision() async throws {
        let text = URL.documentsDirectory.appendingPathComponent("vx-qwen-text.gguf")
        let adapter = URL.documentsDirectory.appendingPathComponent("vx-qwen-vision.gguf")
        guard FileManager.default.fileExists(atPath:text.path),FileManager.default.fileExists(atPath:adapter.path) else {
            throw XCTSkip("Optional Qwen 3.5 2B weights and matching projector not installed")
        }
        let image = UIGraphicsImageRenderer(size:CGSize(width:128,height:128)).pngData { ctx in
            UIColor.systemRed.setFill()
            ctx.fill(CGRect(x:0,y:0,width:128,height:128))
        }
        let (answer,run) = try await LocalEngine.shared.generate(url:text,instruction:"",history:[],prompt:"What color is the image? Answer in one word.",limit:512,images:[image],projector:adapter,thinking:false) { _ in }
        print("Vision answer",answer,run.summary)
        XCTAssertTrue(answer.lowercased().contains("red"))
    }
    func testLocalIntegrityAndBudgets() throws {
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:location) }
        var bytes = Data("GGUF".utf8)+Data(repeating:0,count:1_048_577)
        let digest = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let model = LocalModel(repo:"test",revision:"test",file:"test.Q4_K_M.gguf",digest:digest,size:Int64(bytes.count),architecture:"llama",license:"mit",context:nil)
        try bytes.write(to:location)
        try model.verify(location)
        bytes[bytes.count-1] = 1
        try bytes.write(to:location)
        XCTAssertThrowsError(try model.verify(location))
        let limits = ["fast","auto","medium","high","ultra"].map(LocalEngine.tokenBudget)
        XCTAssertTrue(zip(limits,limits.dropFirst()).allSatisfy { $0 < $1 })
    }
    func testInstalledLocalModel() async throws {
        guard let model = LocalModel.installed.first(where:{ $0.digest == "2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d" }) else {
            throw XCTSkip("Install SmolLM2-135M-Instruct Q4_K_M through the Hub to test offline inference")
        }
        try model.verify(model.url)
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey:"independentLocalMode")
        let previous = defaults.object(forKey:"local.selected")
        defer {
            defaults.set(old,forKey:"independentLocalMode")
            defaults.set(previous,forKey:"local.selected")
        }
        LocalModel.selected = model
        defaults.set(true,forKey:"independentLocalMode")
        XCTAssertEqual(IntelligencePolicy.current,.onDeviceOnly)
        let api = ChatAPI()
        XCTAssertThrowsError(try api.request("account/subscription"))
        let room = NativeWorkspace(api:api)
        room.loadViewIfNeeded()
        room.open(.draft("Name the capital of France."))
        await room.requestTask?.value
        XCTAssertEqual(room.archive?.attachments.owner,HybridRuntime.deviceSpace)
        room.sendOrStop()
        await room.streamTask?.value
        let answer = try XCTUnwrap(room.thread?.turns.last)
        print("Hub offline answer",answer.content.prefix(150))
        XCTAssertEqual(answer.role,"assistant")
        XCTAssertFalse(answer.content.isEmpty)
        XCTAssertTrue(answer.deviceOnly == true)
        XCTAssertFalse(answer.failed == true)
    }
    func testOfflineSkillInstructions() throws {
        let prior = IntelligencePolicy.current
        IntelligencePolicy.current = .onDeviceOnly
        defer { IntelligencePolicy.current = prior }
        let before = try DeviceSkills.read()
        let exists = FileManager.default.fileExists(atPath:DeviceSkills.file.path)
        defer {
            if exists { try? DeviceSkills.write(before) } else { try? FileManager.default.removeItem(at:DeviceSkills.file) }
        }
        let name = UUID().uuidString
        let room = NativeWorkspace(api:fixture())
        room.loadViewIfNeeded()
        try DeviceSkills.add(name,body:name)
        let id = try XCTUnwrap(try DeviceSkills.read().last?["id"] as? String)
        let t = LocalThread(title:"Test")
        XCTAssertTrue(room.instruction(t).contains(name))
        var dot = LocalThread(title:"Dot", bot:true)
        dot.instruction = "studio-preview"
        XCTAssertEqual(room.instruction(dot), "")
        room.botMode = true
        XCTAssertEqual(room.instruction(t), "")
        try DeviceSkills.change(id,enabled:false)
        XCTAssertFalse(room.instruction(t).contains(name))
        try DeviceSkills.change(id,enabled:nil)
        XCTAssertFalse(try DeviceSkills.read().contains { $0["id"] as? String == id })
    }
    func testDeviceSurfaces() async throws {
        let prior = IntelligencePolicy.current; IntelligencePolicy.current = .onDeviceOnly; defer { IntelligencePolicy.current = prior }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.overrideUserInterfaceStyle = .dark
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey:"welcomeCompleted")
        defer { window.isHidden = true; window.rootViewController = nil; defaults.set(old,forKey:"welcomeCompleted") }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        let store = try ChatArchive(user:HybridRuntime.deviceSpace,base:base)
        func show(_ controller:UIViewController,_ name:String,delay:Int = 400) async throws {
            window.rootViewController = controller
            window.isHidden = false
            try await Task.sleep(for:.milliseconds(delay))
            let shot = XCTAttachment(image:UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) })
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        #if DEBUG
        let traits = personalityPreview()
        try await show(traits,"Personality")
        func controls(_ view:UIView) -> [UIView] { [view] + view.subviews.flatMap { controls($0) } }
        let randomize = try XCTUnwrap(controls(traits.view).first { $0.accessibilityIdentifier == "traits.shuffle" } as? UIButton)
        randomize.sendActions(for:.touchUpInside)
        let slider = try XCTUnwrap(controls(traits.view).compactMap { $0 as? TraitCurve }.first)
        slider.amount = 87
        slider.sendActions(for:.valueChanged)
        try await show(traits,"DNA",delay:600)
        let drawer = NavigationDrawer(frame:traits.view.bounds)
        drawer.setThreads([ThreadLink(LocalThread(title:"Weekend",turns:[]))])
        traits.view.addSubview(drawer)
        drawer.begin()
        drawer.set(0.5)
        try await show(traits,"HalfDrawer",delay:750)
        drawer.finish(true)
        try await show(traits,"OpenDrawer",delay:600)
        drawer.removeFromSuperview()
        try await show(UINavigationController(rootViewController:attentionPreview(UUID().uuidString,snapshot:["policy":["level":0]])),"Autonomy")
        try await show(UINavigationController(rootViewController:attentionPreview(nil,snapshot:["messages":[]])),"Inbox")
        #endif
        let welcome = Welcome()
        try await show(welcome,"First",delay:360)
        try await show(welcome,"Welcome",delay:2900)
        try await show(ScheduledController(archive:store),"Scheduled")
        try await show(LibraryController(section:.projects,archive:store,openThread:{ _ in }),"Projects")
        try await show(LibraryController(section:.files,archive:store,openThread:{ _ in }),"Local files")
        for (destination,name) in [(WorkspaceDestination.agents,"Agents"),(.settingsPanel("Vault"),"Vault"),(.settingsPanel("Skills"),"Skills")] {
            let room = NativeWorkspace(api:fixture())
            room.open(destination)
            await room.requestTask?.value
            try await show(room,name)
        }
    }
    func testOfflineSubscriptionEntry() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        let room = NativeWorkspace(api:fixture())
        window.rootViewController = room
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        room.loadViewIfNeeded()
        room.settingsHub()
        room.openSettingsPanel("Subscription")
        await room.requestTask?.value
        XCTAssertEqual(room.rows.last?.title,L10n.string(ModelHub.entry, table: .common))
        try await Task.sleep(for:.milliseconds(400))
        func snapshot(_ name:String) {
            let image = UIGraphicsImageRenderer(bounds:room.view.bounds).image { _ in
                room.view.drawHierarchy(in:room.view.bounds,afterScreenUpdates:true)
            }
            let shot = XCTAttachment(image:image)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        snapshot("SubscriptionLocal")
        room.rows.last?.action?()
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertTrue((room.presentedViewController as? UINavigationController)?.topViewController is ModelHub)
    }
    func testLocalSignIn() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        let login = SignInController()
        window.rootViewController = login
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for:.milliseconds(400))
        let image = UIGraphicsImageRenderer(bounds:login.view.bounds).image { _ in
            login.view.drawHierarchy(in:login.view.bounds,afterScreenUpdates:true)
        }
        let shot = XCTAttachment(image:image)
        shot.name = "LocalSignIn"
        shot.lifetime = .keepAlways
        add(shot)
    }
    func testAnimatedReactionFrames() async throws {
        for i in LocalTurn.reactions.indices {
            let bytes = try XCTUnwrap(NSDataAsset(name:"Reaction\(i)")?.data)
            let animation = await ReactionButton.decode(bytes)
            let frames = try XCTUnwrap(animation?.images)
            XCTAssertGreaterThan(frames.count,12)
            XCTAssertLessThanOrEqual(frames[0].size.width,108)
            XCTAssertNotEqual(frames.first?.pngData(),frames[frames.count/2].pngData())
        }
    }
    func testImageTranscriptFixture() async throws {
        XCTAssertFalse(FixtureProtocol.imageData.isEmpty)
        let room = NativeWorkspace(api:fixture())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = room
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        room.open(.draft("Draw a Dot"))
        await room.requestTask?.value
        room.dock.selectedPlugin = .image
        room.sendOrStop()
        func snapshot(_ label:String) {
            room.view.layoutIfNeeded()
            room.table.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds:room.view.bounds).image { _ in
                room.view.drawHierarchy(in:room.view.bounds,afterScreenUpdates:true)
            }
            let shot = XCTAttachment(image:image)
            shot.name = label
            shot.lifetime = .keepAlways
            add(shot)
        }
        snapshot("FixturePending")
        await room.streamTask?.value
        try await Task.sleep(for:.milliseconds(400))
        XCTAssertEqual(room.thread?.turns.last?.files.count,1)
        snapshot("FixtureResult")
    }
    func testInlinePluginsKeepAttachmentsAndNeverOpenDesk() async throws {
        XCTAssertFalse(FixtureProtocol.imageData.isEmpty)
        let room = NativeWorkspace(api:fixture())
        room.inlineHome = true
        room.dock.selectedPlugin = .image
        room.submitHomeDraft("Sketch")
        await room.requestTask?.value
        await room.streamTask?.value
        XCTAssertNil(room.presentedViewController)
        XCTAssertNil(room.dock.selectedPlugin)
        XCTAssertEqual(room.thread?.turns.first?.plugin,"image")
        let file = try XCTUnwrap(room.thread?.turns.last?.files.first)
        let saved = try ChatArchive(user:FixtureProtocol.userID)
        let chat = try XCTUnwrap(saved.threads.first { $0.id == room.thread?.id })
        XCTAssertEqual(chat.turns.last?.files.first?.id,file.id)
        XCTAssertNotNil(UIImage(data:try saved.data(for:file)))
        room.dock.selectedPlugin = .search
        room.dock.textView.text = "Search an example"
        room.sendOrStop()
        await room.streamTask?.value
        XCTAssertEqual(room.thread?.turns.last?.content,"Result [1]\n\n[1] https://example.org/")
        XCTAssertEqual(room.thread?.turns.last?.pluginJob,FixtureProtocol.userID)
        XCTAssertThrowsError(try NativeWorkspace.report([:]))
    }

    func testHistorySeparatesDotThreadsWithoutDeletingThem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try ChatArchive(user:"test",base:root)
        try store.store(LocalThread(title:"Hidden agent",bot:true))
        try store.store(LocalThread(title:"Visible"))
        let room = NativeWorkspace(api:fixture())
        room.loadViewIfNeeded()
        room.archive = store
        room.showHistory()
        XCTAssertEqual(room.links.map(\.title),["Visible"])
        XCTAssertEqual(room.rows.map(\.title),["Visible"])
        XCTAssertEqual(store.threads.count,2)
    }

    func testHomeSendsOnceAndTracksDrawerChanges() async throws {
        let room = NativeWorkspace(api:fixture())
        room.inlineHome = true
        room.submitHomeDraft("Alpine lakes")
        await room.requestTask?.value
        await room.streamTask?.value
        XCTAssertEqual(room.thread?.turns.map(\.content),["Alpine lakes","Hello"])
        let other = try ChatArchive(user:FixtureProtocol.userID)
        var item = try XCTUnwrap(room.thread)
        item.updated = Date()
        item.pinned = true
        item.title = "Ocean"
        try other.store(item)
        XCTAssertEqual(room.thread?.title,"Ocean")
        XCTAssertTrue(room.thread?.pinned == true)
        room.dock.textView.text = "Lagoons"
        room.sendOrStop()
        await room.streamTask?.value
        XCTAssertEqual(room.thread?.turns.map(\.content),["Alpine lakes","Hello","Lagoons","Hello"])
        let history = try ChatArchive(user:FixtureProtocol.userID)
        var locked = try XCTUnwrap(history.threads.first { $0.id == item.id })
        locked.locked = true
        locked.updated = Date()
        var closed = false
        room.onClose = { closed = true }
        try history.store(locked)
        XCTAssertTrue(closed)
        XCTAssertTrue(room.rows.isEmpty)
    }

    func testEnvironmentSelection() throws {
        let local = Service.chatURL(environment:[:])
        XCTAssertEqual(local.absoluteString,"http://localhost:3003")
        XCTAssertEqual(try ChatAPI(host:local).request("auth/me").url?.absoluteString,"http://localhost:3003/api/v1/auth/me")
        XCTAssertEqual(Service.chatURL(environment:["VELOXITY_PRODUCTION":"false","VELOXITY_LOCAL_PORT":"0"]),local)
        let production = Service.chatURL(environment:["VELOXITY_PRODUCTION":"true","VELOXITY_LOCAL_PORT":"12345"])
        XCTAssertEqual(production.absoluteString,"https://chat.veloxity.si")
    }

    func testAPIHostsErrorsAndOrigin() async throws {
        let prod = ChatAPI(host:URL(string:"https://chat.veloxity.si")!)
        XCTAssertEqual(try prod.request("auth/me").url?.absoluteString,"https://api.veloxity.si/v1/auth/me")
        XCTAssertEqual(try prod.request("chat/completions").url?.absoluteString,"https://chat.veloxity.si/api/v1/chat/completions")
        XCTAssertThrowsError(try prod.request("https://elsewhere.invalid/auth"))
        do { _ = try await fixture().json("unknown"); XCTFail() } catch let fault as ChatFault { XCTAssertEqual(fault.status,404) }
    }
    func testVisionRequestRehydratesImageAfterRestart() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let archive = try ChatArchive(user:"A",base:root)
        let image = UIGraphicsImageRenderer(size:CGSize(width:45,height:45)).pngData { c in
            UIColor.red.setFill(); c.fill(CGRect(x:0,y:0,width:45,height:45))
        }
        let thread = try archive.appending("Describe",files:[DraftFile(name:"private.png",mime:"image/png",bytes:image)],to:nil)
        let restored = try ChatArchive(user:"A",base:root)
        let turns = try XCTUnwrap(restored.threads.first?.turns)
        let request = try fixture().chatRequest(turns,instruction:"",temporary:false,attachments:restored.attachments)
        XCTAssertEqual(request.url?.path,"/api/v1/vision/completions")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? Object)
        XCTAssertEqual(object["ownerId"] as? String,"A")
        XCTAssertEqual(object["requestId"] as? String,thread.turns.last?.id.uuidString)
        let content = try XCTUnwrap((object["messages"] as? [Object])?.last?["content"] as? [Object])
        let dataURL = try XCTUnwrap((content.last?["image_url"] as? Object)?["url"] as? String)
        XCTAssertTrue(dataURL.hasPrefix("data:image/jpeg;base64,"))
        let decoded = try XCTUnwrap(Data(base64Encoded:String(dataURL.split(separator:",").last!)))
        XCTAssertNotNil(UIImage(data:decoded))
        let other = try ChatArchive(user:"B",base:root)
        XCTAssertThrowsError(try fixture().chatRequest(turns,instruction:"",temporary:false,attachments:other.attachments))
        XCTAssertEqual(try restored.data(for:turns[0].files[0]),image)
        let followup = turns+[LocalTurn(role:"user",content:"Thanks")]
        XCTAssertEqual(try fixture().chatRequest(followup,instruction:"",temporary:false,attachments:restored.attachments).url?.path,"/api/v1/chat/completions")
    }

    func testVisionTemporaryTextAndInvalidImage() throws {
        let archive = ChatArchive.temporary(user:"A")
        let text = try archive.appending("",files:[.init(name:"x.txt",mime:"text/plain",bytes:Data("hello".utf8))],to:nil)
        let req = try fixture().chatRequest(text.turns,instruction:"",temporary:true,attachments:archive.attachments)
        XCTAssertEqual(req.value(forHTTPHeaderField:"Cache-Control"),"no-store")
        XCTAssertTrue(String(decoding:try XCTUnwrap(req.httpBody),as:UTF8.self).contains("aGVsbG8="))
        XCTAssertFalse(FileManager.default.fileExists(atPath:archive.folder.path))
        let broken = try archive.appending("",files:[.init(name:"x.jpg",mime:"image/jpeg",bytes:Data("invalid".utf8))],to:nil)
        XCTAssertThrowsError(try fixture().chatRequest(broken.turns,instruction:"",temporary:true,attachments:archive.attachments))
    }

    func testArchiveIsolatedAndAttachmentsSurviveRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let a = try ChatArchive(user:"A",base:root)
        let ref = try a.attach(DraftFile(name:"example.txt",mime:"text/plain",bytes:Data("Contents".utf8)))
        let t = LocalThread(title:"Notes",turns:[LocalTurn(role:"user",content:"Read",files:[ref])]); try a.store(t)
        let next = try ChatArchive(user:"A",base:root); XCTAssertEqual(next.threads.first?.id,t.id)
        XCTAssertEqual(try Data(contentsOf:next.export(ref)),Data("Contents".utf8))
        XCTAssertTrue(try ChatArchive(user:"B",base:root).threads.isEmpty)
    }
    func testWebVaultVectorAndTamperRejection() throws {
        let salt = Data([0,17,34,51,68,85,102,119,136,153,170,187,204,221,238,255])
        let k = try VaultFormat.keys("測試 password",salt:salt).0
        XCTAssertEqual(k.base64EncodedString(),"JP+qD+bRSo3Hd1sPzRs4x5vTwMzItD/vcK0s1X14rZk=")
        let blob = Data(base64Encoded:"VlhFMQMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAyF7bxttOMbNqrAb9y+q4/lpD64Xhqva95gh/pCBinCLRsGnUYQvWH56KpNMRP1ajVreDpC22oa/vJJ81V7f54uCzA+ND9Nf0ZMVBwjKqaeVNKzqIhxWNpq7A9uqdE8=")!
        let id = "01010101-0101-0101-0101-010101010101", hash = Data(SHA512.hash(data:blob))
        XCTAssertEqual(try VaultFormat.open(blob,hash:hash,key:k,id:id,kind:"body"),Data("Native fixture".utf8))
        XCTAssertThrowsError(try VaultFormat.open(blob,hash:hash,key:k,id:id,kind:"file"))
        let t = LocalThread(title:"Example"); var wire = try t.wire(); wire["projectId"] = "example"
        let restored = try LocalThread.imported(wire)
        XCTAssertEqual(try restored.wire()["projectId"] as? String,"example")
    }
    func testEffortBlurLeavesHeaderSharpAndSoftensTowardBottom() throws {
        // Equal stripe widths at every height isolate the effect of the vertical mask.
        let width = 160, height = 320
        let context = try XCTUnwrap(CGContext(data:nil, width:width, height:height, bitsPerComponent:8,
                                              bytesPerRow:4*width, space:CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        for x in stride(from:0,to:width,by:4) {
            context.setFillColor(gray:x.isMultiple(of:8) ? 1 : 0,alpha:1)
            context.fill(CGRect(x:x,y:0,width:4,height:height))
        }
        let input = try XCTUnwrap(context.makeImage())
        let blurred = try XCTUnwrap(EffortPanel.blurredPixels(input))
        context.draw(blurred,in:CGRect(x:0,y:0,width:width,height:height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to:UInt8.self)
        func contrast(row:Int) -> Int {
            let start = row * width * 4
            return abs(Int(pixels[start + 74*4]) - Int(pixels[start + 78*4]))
        }
        XCTAssertGreaterThan(contrast(row:10),248)
        XCTAssertGreaterThan(contrast(row:10),contrast(row:height/2))
        XCTAssertGreaterThan(contrast(row:height/2),contrast(row:height-10))
    }
    func testEffortBlurPreservesUniformBlackAndWhite() throws {
        for level in [0,255] {
            let image = UIGraphicsImageRenderer(size:CGSize(width:80,height:120)).image { context in
                UIColor(white:CGFloat(level)/255,alpha:1).setFill(); context.fill(CGRect(x:0,y:0,width:80,height:120))
            }
            let result = try XCTUnwrap(EffortPanel.blurredPixels(try XCTUnwrap(image.cgImage)))
            var pixel = [UInt8](repeating:0,count:4)
            let context = CGContext(data:&pixel,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(result,in:CGRect(x:0,y:0,width:1,height:1))
            for value in pixel.prefix(3) { XCTAssertEqual(Int(value),level,accuracy:1) }
        }
    }
    func testMediaKeepsComposerHeight() async throws {
        let controller = NativeWorkspace(api:fixture())
        controller.open(.newChat); await controller.requestTask?.value
        controller.view.frame = CGRect(x:0,y:0,width:390,height:844)
        controller.view.layoutIfNeeded()
        let initial = controller.dock.bounds.height
        XCTAssertGreaterThan(initial,44)
        controller.media.showMenu(over:controller,anchor:controller.dock.add) {}
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.dock.bounds.height,initial,accuracy:0.5)
        controller.media.receive?(DraftFile(name:"A long attachment filename.txt",mime:"text/plain",bytes:Data("Hi".utf8)))
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.dock.bounds.height,initial,accuracy:0.5)
        XCTAssertTrue(controller.dock.action.layer.sublayers?.contains { $0.bounds.size == TideTheme.sendCapsule } == true)
        XCTAssertGreaterThanOrEqual(controller.dock.action.bounds.height,44)
    }
    func testAllAppGlyphsLoad() {
        for id in ["house","chat","chat.fill","bot","bot.fill","new","circle.grid.2x2","camera","link","arrow.up","house.fill","circle.grid.2x2.fill","square.and.pencil"] { XCTAssertNotNil(glyph(id),id) }
    }
}

extension WorkspaceTests {
    func testComposerGrowsAndShrinks() {
        let controller = NativeWorkspace()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x:0,y:0,width:390,height:844)
        controller.showChat()
        let dock = controller.dock
        let initial = dock.bounds.height
        dock.textView.text = String(repeating:"Read this line.\n", count:10)
        controller.updateDock()
        controller.view.layoutIfNeeded()
        XCTAssertGreaterThan(dock.bounds.height, initial + 25)
        XCTAssertLessThan(dock.bounds.height, 260)
        dock.textView.text = ""
        controller.updateDock()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(dock.bounds.height, initial, accuracy:1)
    }

    func testTurnTimesAndPresentation() throws {
        let old = LocalTurn(role:"user",content:"Hello")
        let thread = LocalThread(title:"A walk",turns:[old,LocalTurn(role:"assistant",content:"Hello there")])
        var wire = try thread.wire()
        var turns = try XCTUnwrap(wire["turns"] as? [Object])
        turns[0]["at"] = nil
        turns[1]["at"] = 1750000000123 as Int64
        wire["turns"] = turns
        let restored = try LocalThread.imported(wire)
        let saved = try JSONDecoder().decode(LocalThread.self,from:JSONEncoder().encode(restored))
        let output = try XCTUnwrap(saved.wire()["turns"] as? [Object])
        XCTAssertNil(output[0]["at"])
        XCTAssertEqual((output[1]["at"] as? NSNumber)?.int64Value,1750000000123)
        XCTAssertNotNil((try thread.wire()["turns"] as? [Object])?.first?["at"])
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        screen.thread = saved
        screen.showChat()
        XCTAssertTrue(screen.rows.allSatisfy { !["user","assistant"].contains($0.detail) })
    }

    func testEmptyResponseNeverLeavesAnEllipsis() async throws {
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        screen.thread = LocalThread(title:"A walk",turns:[LocalTurn(role:"user",content:"Hello"), LocalTurn(role:"assistant",content:"")])
        screen.showChat()
        let path = IndexPath(row:1,section:0)
        let cell = screen.tableView(screen.table,cellForRowAt:path)
        func labels(_ view:UIView) -> [String] {
            [(view as? UILabel)?.text].compactMap{$0} + view.subviews.flatMap { labels($0) }
        }
        XCTAssertFalse(labels(cell).contains("…"))
    }
}

extension WorkspaceTests {
    func testQuoteKeepsDraftAndHistorySearchFindsContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = NativeWorkspace()
        workspace.loadViewIfNeeded()
        let item = LocalThread(title:"Trip",turns:[LocalTurn(role:"assistant",content:"Meet near Sanjo.\nAt noon.")])
        workspace.archive = try ChatArchive(user:"A",base:root)
        try workspace.archive?.store(item)
        workspace.thread = item
        workspace.showChat()
        workspace.dock.textView.text = "See you then."
        let quote = workspace.rows.first?.menu?.first { $0.title == L10n.string("Quote", table: .common) }
        XCTAssertNotNil(quote)
        quote?.perform()
        XCTAssertEqual(workspace.dock.textView.text,"See you then.")
        XCTAssertEqual(workspace.dock.replyTo?.id,item.turns.first?.id)
        XCTAssertEqual(workspace.dock.replyTo?.text,item.turns.first?.content)
        workspace.query = "noon"
        workspace.showHistory()
        XCTAssertEqual(workspace.rows.first?.title,"Trip")
    }
}

extension WorkspaceTests {
    func testDraftSurvivesSwitchAndIsScopedToConversation() async throws {
        let screen = NativeWorkspace(api:fixture())
        screen.open(.workspace)
        await screen.requestTask?.value
        let first = LocalThread(title:"Walk")
        let other = LocalThread(title:"Lunch")
        try screen.archive?.store(first)
        try screen.archive?.store(other)
        screen.open(.thread(first.id.uuidString))
        await screen.requestTask?.value
        screen.dock.textView.text = "Meet at noon"
        screen.open(.thread(other.id.uuidString))
        await screen.requestTask?.value
        XCTAssertEqual(screen.dock.textView.text,"")
        screen.open(.thread(first.id.uuidString))
        await screen.requestTask?.value
        XCTAssertEqual(screen.dock.textView.text,"Meet at noon")
        screen.sendOrStop()
        await screen.streamTask?.value
        screen.open(.thread(first.id.uuidString))
        await screen.requestTask?.value
        XCTAssertEqual(screen.dock.textView.text,"")
    }
}

extension WorkspaceTests {
    func testIncompleteEventStreamPreservesTextAndReportsFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Partial":"1"]
        let api = ChatAPI(session:URLSession(configuration:config),host:URL(string:"https://fixture.invalid")!)
        let screen = NativeWorkspace(api:api)
        screen.open(.draft("Read"))
        await screen.requestTask?.value
        screen.sendOrStop()
        await screen.streamTask?.value
        XCTAssertEqual(screen.thread?.turns.last?.content,"Partial")
        XCTAssertEqual(screen.thread?.turns.last?.failed,true)
    }

    func testLegacyPartialKeepsActiveBotAndOriginalWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let screen = NativeWorkspace(api:fixture())
        screen.botMode = true
        screen.loadViewIfNeeded()
        let archive = try ChatArchive(user:"A",base:root)
        screen.archive = archive
        var partial = LocalTurn(role:"assistant",content:"Partial")
        partial.failed = true
        let chat = LocalThread(title:"Bot",turns:[LocalTurn(role:"user",content:"Hi"),partial],bot:true)
        try archive.store(chat)
        screen.thread = chat
        screen.showChat()
        let cell = screen.tableView(screen.table,cellForRowAt:IndexPath(row:1,section:0))
        func retry(_ v:UIView) -> UIButton? {
            if let b = v as? UIButton, b.configuration?.title == L10n.string("Retry", table: .common) { return b }
            return v.subviews.lazy.compactMap { retry($0) }.first
        }
        XCTAssertNil(retry(cell))
        XCTAssertNil(screen.streamTask)
        XCTAssertEqual(screen.thread?.id,chat.id)
        XCTAssertEqual(screen.thread?.turns.last?.content,"Partial")
        XCTAssertEqual(archive.threads.count,1)
        XCTAssertEqual(archive.threads.first?.turns.last?.content,"Partial")
    }
}

extension WorkspaceTests {
    func testInactiveBotDoesNotOverwriteNewerDraft() async throws {
        let bot = NativeWorkspace(api:fixture())
        bot.botMode = true
        bot.open(.workspace)
        await bot.requestTask?.value
        let chat = try XCTUnwrap(bot.thread)
        let store = try XCTUnwrap(bot.archive)
        try store.store(chat)
        try store.saveDraft("Edited in History",for:chat.id)
        bot.open(.workspace)
        await bot.requestTask?.value
        XCTAssertEqual(bot.dock.textView.text,"Edited in History")
    }

    func testSignInNeverCollectsBothFieldsInNativeControls() {
        let login = SignInController()
        login.loadViewIfNeeded()
        func elements(_ view:UIView) -> [UIView] { [view] + view.subviews.flatMap { elements($0) } }
        let views = elements(login.view)
        XCTAssertTrue(views.compactMap { $0 as? UITextField }.isEmpty)
        for method in WebLogin.Method.allCases {
            XCTAssertEqual(views.filter { $0.accessibilityIdentifier == "signin-" + method.rawValue }.count,1)
        }
    }

    func testMissingAttachmentDoesNotReplaceDraftOrFork() throws {
        let workspace = NativeWorkspace()
        workspace.loadViewIfNeeded()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        workspace.archive = try ChatArchive(user:"A",base:folder)
        let missing = LocalAttachment(name:"missing.txt",mime:"text/plain")
        let thread = LocalThread(title:"Notes",turns:[LocalTurn(role:"user",content:"Read",files:[missing])])
        workspace.thread = thread
        workspace.showChat()
        workspace.dock.textView.text = "Keep this"
        workspace.fork(index:0,edit:true)
        XCTAssertEqual(workspace.thread?.id,thread.id)
        XCTAssertEqual(workspace.dock.textView.text,"Keep this")
        XCTAssertFalse((workspace.status.text ?? "").isEmpty)
    }
}

extension WorkspaceTests {
    func testTrashedBotRemainsRecoverableAfterNewMessage() async throws {
        let bot = NativeWorkspace(api:fixture())
        bot.botMode = true
        bot.open(.workspace)
        await bot.requestTask?.value
        var old = try XCTUnwrap(bot.thread)
        old.turns = [LocalTurn(role:"user",content:"Original")]
        old.deleted = Date()
        try bot.archive?.store(old)
        bot.dock.textView.text = "Private draft"
        bot.draftFiles = [DraftFile(name:"old.txt",mime:"text/plain",bytes:Data())]
        bot.open(.workspace)
        await bot.requestTask?.value
        XCTAssertNotEqual(bot.thread?.id,old.id)
        XCTAssertEqual(bot.dock.textView.text,"")
        XCTAssertTrue(bot.draftFiles.isEmpty)
        bot.dock.textView.text = "New"
        bot.sendOrStop()
        await bot.streamTask?.value
        let previous = try XCTUnwrap(bot.archive?.threads.first { $0.id == old.id })
        XCTAssertNotNil(previous.deleted)
        XCTAssertEqual(previous.turns.first?.content,"Original")
    }

    func testConversationToolsAndPreferences() throws {
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        let doc = LocalAttachment(name:"route.txt",mime:"text/plain")
        screen.thread = LocalThread(title:"Japan",turns:[LocalTurn(role:"assistant",content:"**Kyoto** " + String(repeating:"walk ",count:30),files:[doc])])
        screen.showChat()
        let commands = screen.conversationCommands()
        let inline = try XCTUnwrap(commands.last as? UIMenu)
        XCTAssertEqual(inline.title, "Japan")
        XCTAssertTrue(inline.options.contains(.displayInline))
        XCTAssertTrue(inline.children.contains { $0.title == L10n.string("Uploaded files", table: .common) })
        XCTAssertTrue((inline.children.last as? UIAction)?.attributes.contains(.destructive) == true)
        let more = try XCTUnwrap(inline.children.first { $0.title == L10n.string("More", table: .common) } as? UIMenu)
        XCTAssertTrue(more.children.contains { $0.title == L10n.string("Instructions", table: .common) })
        screen.query = "route.txt"
        try screen.preferencesRoom()
        XCTAssertTrue(screen.rows.contains { $0.title == L10n.string("Format Markdown", table: .common) && $0.toggle != nil })
        XCTAssertTrue(screen.rows.contains { $0.title == L10n.string("Reply style", table: .common) })
    }

    func testBlankSignInLinkDisabled() throws {
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        screen.login()
        XCTAssertTrue(screen.rows.isEmpty)
        XCTAssertNil(screen.heading.text)
        XCTAssertNil(WebLogin(.email).exchange(URL(string:"si.veloxity.chat.auth://signin?code=&state=")!))
        XCTAssertNil(WebLogin(.email).exchange(Service.dash))
    }
}

extension WorkspaceTests {
    func testStaleWindowCannotResurrectDeletedChat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = try ChatArchive(user:"test",base:root)
        var chat = LocalThread(title:"Trip")
        try old.store(chat)
        let recent = try ChatArchive(user:"test",base:root)
        var removed = chat
        removed.deleted = Date()
        try recent.store(removed)
        try old.store(LocalThread(title:"A different chat"))
        chat.turns.append(LocalTurn(role:"user",content:"Late"))
        XCTAssertThrowsError(try old.store(chat))
        let saved = try ChatArchive(user:"test",base:root).threads
        XCTAssertEqual(saved.count,2)
        XCTAssertNotNil(saved.first { $0.id == chat.id }?.deleted)
        XCTAssertEqual(saved.first { $0.id == chat.id }?.turns.count,0)
    }

    func testRemoveDraftAttachmentsAndRestoreHeight() throws {
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x:0,y:0,width:390,height:844)
        screen.showChat()
        screen.view.layoutIfNeeded()
        let height = screen.dock.bounds.height
        for name in ["plan.txt","notes.txt"] {
            screen.media.receive?(DraftFile(name:name,mime:"text/plain",bytes:Data("Hi".utf8)))
        }
        screen.view.layoutIfNeeded()
        XCTAssertGreaterThan(screen.dock.bounds.height,height)
        func find(_ v:UIView) -> UIButton? {
            if v.accessibilityIdentifier == "removeDraftAttachment-0" { return v as? UIButton }
            return v.subviews.lazy.compactMap { find($0) }.first
        }
        try XCTUnwrap(find(screen.dock)).sendActions(for:.touchUpInside)
        XCTAssertEqual(screen.draftFiles.map(\.name),["notes.txt"])
        try XCTUnwrap(find(screen.dock)).sendActions(for:.touchUpInside)
        screen.view.layoutIfNeeded()
        XCTAssertEqual(screen.dock.bounds.height,height,accuracy:0.5)
    }
}

extension WorkspaceTests {
    func testConversationPreviewRejectsStaleAndLockedRows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let archive = try ChatArchive(user:"A",base:root)
        let host = UIViewController()
        var thread = LocalThread(title:"Weekend")
        try archive.store(thread)
        func configuration(_ row:LocalThread) -> PeekMenu.Subject? {
            ConversationPeek.subject(row,archive:archive,host:host,from:UIView(),items:[],open:nil) { _ in }
        }
        XCTAssertNotNil(configuration(thread))
        let old = thread
        thread.locked = true
        try ChatArchive(user:"A",base:root).store(thread)
        XCTAssertNil(configuration(old))
        XCTAssertNil(configuration(thread))
    }

    func testDrawerFindsMessageAndFilesButExcludesTrash() throws {
        let screen = NativeWorkspace()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ChatArchive(user:"A",base:root)
        let file = LocalAttachment(name:"map.pdf",mime:"application/pdf")
        let turn = LocalTurn(role:"assistant",content:"Sanjo Bridge",files:[file])
        try store.store(LocalThread(title:"Weekend",turns:[turn],project:"Travel"))
        try store.store(LocalThread(title:"Deleted",turns:[turn],deleted:Date()))
        screen.archive = store
        XCTAssertEqual(screen.links.count,1)
        let palette = SearchPalette()
        palette.loadViewIfNeeded()
        palette.view.frame = CGRect(x:0,y:0,width:560,height:660)
        palette.show(ThreadLink.visible(store.threads))
        func flatten(_ v:UIView) -> [UIView] { [v] + v.subviews.flatMap(flatten) }
        let search = try XCTUnwrap(flatten(palette.view).compactMap { $0 as? UISearchTextField }.first)
        let table = try XCTUnwrap(flatten(palette.view).compactMap { $0 as? UITableView }.first)
        func titles() -> [String] {
            (0..<table.numberOfSections).flatMap { section in
                (0..<table.numberOfRows(inSection:section)).compactMap { row in
                    flatten(palette.tableView(table,cellForRowAt:IndexPath(row:row,section:section)).contentView)
                        .compactMap { ($0 as? UILabel)?.attributedText?.string }.first
                }
            }
        }
        for term in ["Sanjo","map.pdf","Travel","missing"] {
            search.text = term
            search.sendActions(for:.editingChanged)
            // The full text is searched off the main thread.
            RunLoop.main.run(until:Date().addingTimeInterval(0.6))
            XCTAssertEqual(titles(),term == "missing" ? [] : ["Weekend"],term)
        }
    }
}

extension WorkspaceTests {
    func testAttachmentOnlySendClearsOldDraft() async throws {
        let screen = NativeWorkspace(api:fixture())
        screen.open(.workspace)
        await screen.requestTask?.value
        let thread = LocalThread(title:"Plan")
        let archive = try XCTUnwrap(screen.archive)
        try archive.store(thread)
        try archive.saveDraft("Old message",for:thread.id)
        screen.open(.thread(thread.id.uuidString))
        await screen.requestTask?.value
        XCTAssertEqual(screen.dock.textView.text,"Old message")
        screen.dock.textView.text = ""
        screen.media.receive?(DraftFile(name:"Map.txt",mime:"text/plain",bytes:Data("Map".utf8)))
        screen.sendOrStop()
        await screen.streamTask?.value
        XCTAssertEqual(try archive.draft(for:thread.id),"")
        XCTAssertEqual(screen.thread?.turns.first?.files.first?.name,"Map.txt")
    }

    func testDelayedDocumentCannotEnterDifferentDraft() async throws {
        let screen = NativeWorkspace(api:fixture())
        screen.open(.workspace)
        await screen.requestTask?.value
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("Private".utf8).write(to:file)
        defer { try? FileManager.default.removeItem(at:file) }
        screen.media.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes:[.data]),didPickDocumentsAt:[file])
        screen.open(.newChat)
        await screen.requestTask?.value
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertTrue(screen.draftFiles.isEmpty)
    }
}

extension WorkspaceTests {
    func testVerificationDisablesSubmitWhenChallengeUnavailable() throws {
        let gate = VaultVerification(api:fixture(),status:["needsMath":true]) { _ in XCTFail() }
        gate.loadViewIfNeeded()
        func buttons(_ view:UIView) -> [UIButton] {
            (view as? UIButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        let action = try XCTUnwrap(buttons(gate.view).first { $0.accessibilityLabel == L10n.string("accessibility.workspace_tests.continue", table: .accessibility) || $0.currentTitle == L10n.string("accessibility.workspace_tests.continue", table: .accessibility) })
        XCTAssertFalse(action.isEnabled)
        XCTAssertNotNil(action.configuration?.image)
        XCTAssertTrue(buttons(gate.view).contains { $0.accessibilityLabel == L10n.string("accessibility.message_actions.cancel", table: .accessibility) })
    }
}

extension WorkspaceTests {
    func testImportAndExportReadLatestChangesFromOtherWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = try ChatArchive(user:"A",base:root)
        var original = LocalThread(title:"Old")
        try source.store(original)
        let editor = try ChatArchive(user:"A",base:root)
        original.deleted = Date()
        try source.store(original)
        try source.store(LocalThread(title:"New",turns:[LocalTurn(role:"assistant",content:"Latest")]))
        let file = try editor.exportChats()
        defer { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? Object)
        XCTAssertEqual((obj["deleted"] as? [Object])?.count,1)
        XCTAssertEqual((obj["threads"] as? [Object])?.first?["title"] as? String,"New")
        try editor.mergeExport(Data(#"{"threads":[]}"#.utf8))
        let saved = try ChatArchive(user:"A",base:root)
        XCTAssertNotNil(saved.threads.first { $0.id == original.id }?.deleted)
        XCTAssertEqual(saved.threads.first { $0.title == "New" }?.turns.last?.content,"Latest")
    }
}

extension WorkspaceTests {
    func testSingleFileDisclosureWithTextAndCollapsedDraft() {
        let input = GlassInput()
        let note = DraftFile(name:"notes.txt",mime:"text/plain",bytes:Data())
        let image = DraftFile(name:"image.png",mime:"image/png",bytes:Data())
        func containsVisible(_ label:String, in view:UIView) -> Bool {
            guard !view.isHidden else { return false }
            if (view as? UILabel)?.text == label { return true }
            return view.subviews.contains { containsVisible(label,in:$0) }
        }
        for files in [[note],[image],[note,image]] {
            input.setAttachments(files) { _ in }
            for text in ["","Review this"] {
                input.textView.text = text
                for editing in [true,false] {
                    input.update(editing:editing,recording:false)
                    XCTAssertFalse(containsVisible(L10n.string(DraftPreviewController.disclosure, table: .common),in:input))
                    XCTAssertEqual(input.textView.accessibilityHint,L10n.string(DraftPreviewController.disclosure, table: .common))
                    if editing && text.isEmpty { XCTAssertTrue(containsVisible(L10n.string("Ask anything", table: .common),in:input)) }
                }
            }
        }
        input.setAttachments([]) { _ in }
        input.update(editing:false,recording:false)
        XCTAssertNil(input.textView.accessibilityHint)
    }
}

extension WorkspaceTests {
    func testDraftAttachmentHintDoesNotPromisePersistenceBeforeSending() {
        let input = GlassInput()
        let photo = DraftFile(name:"sample.png",mime:"image/png",bytes:Data())
        input.setAttachments([photo]) { _ in }
        XCTAssertEqual(input.textView.accessibilityHint, L10n.string("accessibility.workspace_tests.the_model_receives_these_attachments", table: .accessibility))
        input.setAttachments([]) { _ in }
        XCTAssertNil(input.textView.accessibilityHint)
    }
}

extension WorkspaceTests {
    func testCitationSkipsEmptyTurnsAndKeepsTypingOutsideTheQuote() {
        let doc = LocalAttachment(id:UUID(),name:"Trip.txt",mime:"text/plain",size:10)
        let source = LocalThread(title:"Kyoto",turns:[LocalTurn(role:"user",content:"",files:[doc]),LocalTurn(role:"assistant",content:"",failed:true)])
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        screen.showChat()
        screen.cite(source)
        XCTAssertEqual(screen.dock.textView.text,"")
        XCTAssertEqual(screen.dock.replyTo?.name,"Kyoto")
        XCTAssertEqual(screen.dock.replyTo?.text,"Trip.txt")
        XCTAssertEqual(screen.dock.replyTo?.id,source.turns.first?.id)
        screen.dock.textView.text = "Plan"
        screen.cite(source)
        XCTAssertEqual(screen.dock.textView.text,"Plan")
        XCTAssertEqual(screen.dock.replyTo?.text,"Trip.txt")
        let long = String(repeating:"🚃",count:8000)
        screen.dock.textView.text = long
        screen.cite(source)
        XCTAssertEqual(screen.dock.textView.text,long)
    }
}

extension WorkspaceTests {
    private func dot(_ turns:[LocalTurn]) async throws -> NativeWorkspace {
        let bot = NativeWorkspace(api:fixture())
        bot.botMode = true
        bot.open(.workspace)
        await bot.requestTask?.value
        var thread = try XCTUnwrap(bot.thread)
        thread.turns = turns
        try XCTUnwrap(bot.archive).store(thread)
        bot.thread = thread
        bot.showChat()
        return bot
    }

    func testDotNeverBranches() async throws {
        let bot = try await dot([LocalTurn(role:"user",content:"One"),LocalTurn(role:"assistant",content:"First"),
                                 LocalTurn(role:"user",content:"Two"),LocalTurn(role:"assistant",content:"Second")])
        let id = bot.thread?.id
        for edit in [false,true] { bot.fork(index:0,edit:edit) }
        XCTAssertEqual(bot.thread?.id,id)
        XCTAssertEqual(bot.thread?.turns.count,4)
        let menus = bot.rows.map { Set(($0.menu ?? []).map(\.title)) }
        let branch = L10n.string("Branch", table: .common), edit = L10n.string("Edit", table: .common)
        let again = L10n.string("Regenerate", table: .common)
        XCTAssertFalse(menus.contains { $0.contains(branch) })
        XCTAssertEqual(menus.map { $0.contains(edit) },[false,false,true,false])
        XCTAssertEqual(menus.map { $0.contains(again) },[false,false,false,true])
    }

    func testEditingDotReplacesTheMessageInPlaceAndKeepsTheUnsentDraft() async throws {
        let bot = try await dot([LocalTurn(role:"user",content:"One"),LocalTurn(role:"assistant",content:"First"),
                                 LocalTurn(role:"user",content:"Two"),LocalTurn(role:"assistant",content:"Second")])
        let original = try XCTUnwrap(bot.thread)
        bot.dock.textView.text = "Unsent"
        bot.draftFiles = [DraftFile(name:"private.txt",mime:"text/plain",bytes:Data())]
        bot.revise(original.turns[0].id)
        XCTAssertNil(bot.dock.replyTo,"Only the latest exchange can change.")
        bot.revise(original.turns[2].id)
        XCTAssertEqual(bot.dock.textView.text,"Two")
        XCTAssertTrue(bot.draftFiles.isEmpty)
        XCTAssertEqual(bot.thread?.turns.count,4,"Nothing is removed before the edit is sent.")
        bot.dock.replyTo = nil
        bot.dock.onReplyCleared?(original.turns[2].id)
        XCTAssertEqual(bot.dock.textView.text,"Unsent")
        XCTAssertEqual(bot.draftFiles.map(\.name),["private.txt"])
        bot.draftFiles = []
        bot.revise(original.turns[2].id)
        bot.dock.textView.text = "Three"
        bot.sendOrStop()
        bot.streamTask?.cancel()
        let users = try XCTUnwrap(bot.thread).turns.filter { $0.role == "user" }
        XCTAssertEqual(bot.thread?.id,original.id)
        XCTAssertEqual(users.map(\.content),["One","Three"])
        XCTAssertNil(users.last?.replyTo)
    }
}

extension WorkspaceTests {
    func testRejectedAttachmentSendDoesNotLeaveUnreferencedData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let current = try ChatArchive(user:"A",base:root)
        var original = LocalThread(title:"Notes")
        try current.store(original)
        let stale = try ChatArchive(user:"A",base:root)
        let screen = NativeWorkspace(api:fixture())
        screen.loadViewIfNeeded()
        screen.thread = original
        screen.archive = stale
        screen.showChat()
        original.deleted = Date()
        try current.store(original)
        let before = try FileManager.default.contentsOfDirectory(atPath:current.folder.path).sorted()
        screen.draftFiles = [DraftFile(name:"a.txt",mime:"text/plain",bytes:Data("Note".utf8)),
                             DraftFile(name:"b.txt",mime:"text/plain",bytes:Data("Photo".utf8))]
        for _ in 0..<2 {
            screen.sendOrStop()
            XCTAssertNil(screen.streamTask)
            XCTAssertEqual(screen.draftFiles.count,2)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:current.folder.path).sorted(),before)
        }
    }
}

extension WorkspaceTests {
    func testBranchLeavesUnsentMediaAndTextWithOriginalChat() async throws {
        let chat = NativeWorkspace(api:fixture())
        chat.open(.workspace)
        await chat.requestTask?.value
        let original = LocalThread(title:"Old",turns:[LocalTurn(role:"user",content:"Hi")])
        try chat.archive?.store(original)
        chat.thread = original
        chat.showChat()
        chat.dock.textView.text = "Unsent"
        chat.draftFiles = [DraftFile(name:"private.txt",mime:"text/plain",bytes:Data())]
        chat.fork(index:0,edit:false)
        XCTAssertTrue(chat.draftFiles.isEmpty)
        XCTAssertEqual(chat.dock.textView.text,"")
        chat.open(.thread(original.id.uuidString))
        await chat.requestTask?.value
        XCTAssertEqual(chat.dock.textView.text,"Unsent")
        XCTAssertEqual(chat.draftFiles.map(\.name),["private.txt"])
    }
    func testReplyEffortModifiesInstructionOnlyForAllowedLevels() {
        let screen = NativeWorkspace()
        screen.loadViewIfNeeded()
        let item = LocalThread(title:"Notes")
        let baseline = screen.instruction(item)
        screen.applyEffort("ultra")
        XCTAssertEqual(screen.instruction(item),baseline)
        screen.user["tenantPaid"] = true
        let prompts = ["auto","fast","medium","high","ultra"].map {
            screen.applyEffort($0)
            return screen.instruction(item)
        }
        XCTAssertEqual(Set(prompts).count,5)
        XCTAssertEqual(prompts.first,baseline)
    }
}

extension WorkspaceTests {
    func testBranchMediaFollowsHistoryInSameWindowOnly() async throws {
        let cache = DraftMediaCache()
        let chat = NativeWorkspace(api:fixture(),attachmentCache:cache)
        let history = NativeWorkspace(api:fixture(),attachmentCache:cache)
        chat.open(.workspace)
        await chat.requestTask?.value
        let original = LocalThread(title:"Old",turns:[LocalTurn(role:"user",content:"Hello")])
        try chat.archive?.store(original)
        chat.thread = original
        chat.showChat()
        chat.fork(index:0,edit:false)
        let branch = try XCTUnwrap(chat.thread)
        chat.draftFiles = [DraftFile(name:"notes.txt",mime:"text/plain",bytes:Data())]
        chat.dock.textView.text = "Branch only"
        chat.suspendDraft()
        chat.open(.thread(original.id.uuidString))
        await chat.requestTask?.value
        XCTAssertTrue(chat.draftFiles.isEmpty)
        let otherWindow = NativeWorkspace(api:fixture())
        otherWindow.open(.thread(branch.id.uuidString))
        await otherWindow.requestTask?.value
        XCTAssertTrue(otherWindow.draftFiles.isEmpty)
        history.open(.thread(branch.id.uuidString))
        await history.requestTask?.value
        XCTAssertEqual(history.dock.textView.text,"Branch only")
        XCTAssertEqual(history.draftFiles.map(\.name),["notes.txt"])
    }
}

extension WorkspaceTests {
    func testResumingBotDuringStreamTransfersNextAttachmentExactlyOnce() async throws {
        let bot = NativeWorkspace(api:fixture())
        bot.botMode = true
        bot.open(.workspace)
        await bot.requestTask?.value
        let item = try XCTUnwrap(bot.thread)
        try bot.archive?.store(item)
        let pending = Task<Void,Never> { try? await Task.sleep(for:.seconds(30)) }
        defer { pending.cancel() }
        bot.streamTask = pending
        let file = DraftFile(name:"next.txt",mime:"text/plain",bytes:Data("Next".utf8))
        bot.dock.textView.text = "Read"
        bot.draftFiles = [file]
        for _ in 0..<2 {
            bot.suspendDraft()
            bot.resumeBot()
            XCTAssertFalse(pending.isCancelled)
            XCTAssertEqual(bot.draftFiles.map(\.id),[file.id])
            XCTAssertEqual(bot.dock.textView.text,"Read")
        }
        pending.cancel()
        bot.streamTask = nil
        bot.sendOrStop()
        await bot.streamTask?.value
        XCTAssertEqual(bot.thread?.turns.last(where:{$0.role == "user"})?.files.map(\.name),["next.txt"])
        bot.resumeBot()
        await bot.requestTask?.value
        XCTAssertTrue(bot.draftFiles.isEmpty)
    }
}

extension WorkspaceTests {
    func testDashboardWebLoginRoutesAndProof() throws {
        XCTAssertEqual(Set(WebLogin.Method.allCases.map(\.rawValue)),["google","microsoft","apple","email"])
        for method in WebLogin.Method.allCases {
            let login = WebLogin(method)
            let url = try XCTUnwrap(URLComponents(url:login.start,resolvingAgainstBaseURL:false))
            XCTAssertEqual(url.host,Service.dash.host)
            XCTAssertEqual(url.path,"/api/ios-auth")
            XCTAssertEqual(url.queryItems?.first(where:{$0.name=="provider"})?.value,method.rawValue)
            XCTAssertFalse(login.start.absoluteString.contains(login.verifier))
            let code = String(repeating:"y",count:43)
            let callback = "si.veloxity.chat.auth://signin?code=\(code)&state=\(login.state)"
            XCTAssertNotNil(login.exchange(URL(string:callback)!))
            for invalid in [callback+"0",callback+"&state=bad",callback.replacingOccurrences(of:"signin",with:"other"),callback.replacingOccurrences(of:code,with:""),callback.replacingOccurrences(of:"si.veloxity.chat.auth",with:"https")] {
                XCTAssertNil(login.exchange(URL(string:invalid)!))
            }
        }
    }
}

extension WorkspaceTests {
    func testSendCapsuleHasMatchingInsetsAndFullTouchTarget() throws {
        for bot in [false,true] {
            let input = GlassInput()
            input.compactBot = bot
            input.updateBotLayout()
            for editing in [false,true] {
                if bot && !editing { continue }
                for recording in [false,true] {
                    input.textView.text = "A message"
                    input.update(editing:editing, recording:recording)
                    input.frame = CGRect(x:0,y:0,width:350,height:editing && !bot ? 98 : TideTheme.inputHeight)
                    input.layoutIfNeeded()
                    let button = input.action
                    let capsule = try XCTUnwrap(button.layer.sublayers?.first { $0.bounds.size == TideTheme.sendCapsule })
                    let visible = button.convert(capsule.frame,to:input)
                    XCTAssertGreaterThanOrEqual(button.bounds.width,44)
                    XCTAssertGreaterThanOrEqual(button.bounds.height,44)
                    XCTAssertEqual(input.bounds.maxX-visible.maxX,10,accuracy:0.5)
                    XCTAssertEqual(input.bounds.maxY-visible.maxY,10,accuracy:1)
                    XCTAssertTrue(input.hitTest(button.convert(CGPoint(x:1,y:1),to:input),with:nil) === button)
                }
            }
        }
    }

    func testCommandTokenRespectsCaretUnicodeAndEmail() throws {
        let draft = "🗂️ 試試 @plAn，然後結束"
        let caret = ("🗂️ 試試 @pl" as NSString).length
        let token = try XCTUnwrap(CommandToken(draft,selection:NSRange(location:caret,length:0)))
        XCTAssertEqual(token.query,"pl")
        XCTAssertEqual((draft as NSString).substring(with:token.range),"@plAn")
        for text in ["person@example.com","@@","@plan ","https://example.org/@plan","nothing"] {
            XCTAssertNil(CommandToken(text,selection:NSRange(location:text.utf16.count,length:0)),text)
        }
        XCTAssertNil(CommandToken("@plan",selection:NSRange(location:1,length:1)))
        XCTAssertNil(CommandToken("@plan",selection:NSRange(location:NSNotFound,length:0)))
    }

    func testCommandFilteringAndFileSelection() throws {
        let names = ["Résumé 2026.pdf","計劃.txt","Résumé 2026.pdf"]
        let files = CommandSuggestion.matches("resume",files:names)
        XCTAssertEqual(files.map(\.title),["Résumé 2026.pdf"])
        XCTAssertEqual(CommandSuggestion.matches("計劃",files:names).first?.title,"計劃.txt")
        XCTAssertTrue(CommandSuggestion.matches("zzxyz",files:names).isEmpty)
        let input = GlassInput()
        input.commandFiles = names
        var chosen:[String] = []
        input.onCommandFile = { chosen.append($0) }
        input.textView.text = "📄 @res next"
        input.textView.selectedRange = NSRange(location:"📄 @res".utf16.count,length:0)
        let file = try XCTUnwrap(files.first)
        input.chooseCommand(file)
        XCTAssertEqual(input.textView.text,"📄 Résumé 2026.pdf next")
        XCTAssertEqual(chosen,["Résumé 2026.pdf"])
        input.chooseCommand(file)
        XCTAssertEqual(chosen.count,1)
    }

    func testPromptReplacesOnlyCurrentToken() throws {
        let input = GlassInput()
        input.textView.text = "first @idea\n@pl"
        input.textView.selectedRange = NSRange(location:input.textView.text.utf16.count,length:0)
        let option = try XCTUnwrap(CommandSuggestion.matches("PLAN",files:[]).first)
        input.chooseCommand(option)
        XCTAssertEqual(input.textView.text,"first @idea\n" + L10n.string("Turn these notes into a plan: ", table: .common))
        XCTAssertEqual(input.textView.selectedRange.location,input.textView.text.utf16.count)
    }
}

extension WorkspaceTests {
    func testCharacterRoundTripAndNameValidation() throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { preferences.removePersistentDomain(forName:suite) }
        var bot = BotProfile()
        bot.character = .echo
        bot.tint = .coral
        bot.name = "  清風 🪷 "
        try bot.save(to:preferences)
        let saved = BotProfile.read(from:preferences)
        XCTAssertEqual(saved.name,"清風 🪷")
        XCTAssertEqual(saved.character,.echo)
        XCTAssertEqual(saved.tint,.coral)
        XCTAssertEqual(saved.avatar(size:58).size, CGSize(width:58,height:58))
        for invalid in ["  ","\n","Bot\nYou",String(repeating:"x",count:25)] {
            bot.name = invalid
            XCTAssertThrowsError(try bot.save(to:preferences))
            XCTAssertEqual(BotProfile.read(from:preferences),saved)
        }
    }

    func testVoiceRecognitionPolicy() {
        let primary = Locale(identifier:"en_US")
        let supported = Set(["en_US","de_DE","en_GB","en_AU"].map { Locale(identifier:$0) })
        let choices = VoiceRecognitionPolicy.alternates(for:primary,supported:supported,preferred:["fr-FR","en-GB"])
        XCTAssertEqual(choices.map(\.identifier),["en_GB","en_AU"])
        let chinese = VoiceRecognitionPolicy.alternates(for:Locale(identifier:"zh-Hant-TW"),
            supported:Set(["zh_CN","zh_HK","en_US","zh_TW"].map { Locale(identifier:$0) }),preferred:[])
        XCTAssertEqual(chinese.map(\.identifier),["zh_HK"])
        func mayRetry(_ domain:String,_ code:Int,partial:Bool = false,retried:Bool = false) -> Bool {
            VoiceRecognitionPolicy.recover(NSError(domain:domain,code:code),hasText:partial,retried:retried)
        }
        XCTAssertTrue(mayRetry("kLSRErrorDomain",300))
        XCTAssertTrue(mayRetry("kLSRErrorDomain",102))
        XCTAssertFalse(mayRetry("kLSRErrorDomain",300,partial:true))
        XCTAssertFalse(mayRetry("kLSRErrorDomain",300,retried:true))
        XCTAssertFalse(mayRetry("kLSRErrorDomain",301))
        XCTAssertFalse(mayRetry("kLSRErrorDomain",201))
        XCTAssertFalse(mayRetry("kAFAssistantErrorDomain",1110))
        XCTAssertFalse(mayRetry("kAFAssistantErrorDomain",1700))
        XCTAssertFalse(mayRetry("other",300))
    }

    func testWatchVoicePermissionIsForegroundOnly() {
        XCTAssertTrue(WatchVoice.shouldRequest(.notDetermined,state:.active))
        XCTAssertFalse(WatchVoice.shouldRequest(.notDetermined,state:.background))
        XCTAssertFalse(WatchVoice.shouldRequest(.notDetermined,state:.inactive))
        XCTAssertFalse(WatchVoice.shouldRequest(.restricted,state:.active))
        XCTAssertFalse(WatchVoice.shouldRequest(.denied,state:.active))
        XCTAssertFalse(WatchVoice.shouldRequest(.authorized,state:.active))
    }

    func testWatchVoiceDecoderLimitsAndCleanup() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        func clip(seconds:Int,bitRate:Int = 16000) throws -> Data {
            let url = folder.appendingPathComponent("sample.m4a")
            defer { try? FileManager.default.removeItem(at:url) }
            do {
                let file = try AVAudioFile(forWriting:url,settings:[
                    AVFormatIDKey:kAudioFormatMPEG4AAC,AVNumberOfChannelsKey:1,AVSampleRateKey:16000,
                    AVEncoderBitRateKey:bitRate,AVEncoderBitRateStrategyKey:AVAudioBitRateStrategy_Constant
                ])
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:16000))
                buffer.frameLength = 16000
                try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating:0,count:16000)
                for _ in 0..<seconds { try file.write(from:buffer) }
            }
            return try Data(contentsOf:url)
        }
        let recording = try clip(seconds:16)
        let decoded = try WatchVoice.decode(recording,in:folder)
        XCTAssertGreaterThan(decoded.frameLength,15*16000)
        // Keep both boundary clips below the byte limit so this checks
        // the duration guard independently of the transport cap.
        let boundary = try clip(seconds:18,bitRate:12000)
        XCTAssertNoThrow(try WatchVoice.decode(boundary,in:folder))
        let long = try clip(seconds:19,bitRate:12000)
        XCTAssertLessThan(long.count,60_000)
        XCTAssertThrowsError(try WatchVoice.decode(long,in:folder))
        XCTAssertThrowsError(try WatchVoice.decode(Data(),in:folder))
        XCTAssertThrowsError(try WatchVoice.decode(Data(repeating:0,count:512),in:folder))
        XCTAssertThrowsError(try WatchVoice.decode(Data(repeating:0,count:60_001),in:folder))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty)
    }

    func testVoiceDotContextNeverCrossesIdentityOrExceedsLimit() {
        var context = VoiceDotContext()
        let first = "Compare rail and ferry."
        let call = context.conversationID
        context.accept(first,answer:"The ferry",dot:"a")
        XCTAssertEqual(context.conversationID, call)
        XCTAssertTrue(context.coherentSessionTurns(for:"b",fallbackThread:nil).isEmpty)
        XCTAssertEqual(context.sessionTurns.map(\.content),[first,"The ferry"])
        context.accept("之前",answer:String(repeating:"🚢",count:2000),dot:"b")
        XCTAssertNotEqual(context.conversationID, call)
        XCTAssertEqual(context.sessionTurns.count,2)
        XCTAssertEqual(context.sessionTurns.last?.content.count,480)
    }

    func testVoiceDotMatchesOnlyCompletedRunFromSelectedAgent() throws {
        var body:Object = ["id":"run","dotId":"agent","status":"running","result":"partial"]
        func read() throws -> String? {
            try VoiceDotRun.answer(body,id:"run",dot:"agent")
        }
        XCTAssertNil(try read())
        body["status"] = "completed"
        body["result"] = " Finished "
        XCTAssertEqual(try read(),"Finished")
        body["dotId"] = "another"
        XCTAssertThrowsError(try read())
        body["dotId"] = "agent"
        body["groupId"] = "group"
        XCTAssertThrowsError(try read())
        body["groupId"] = NSNull()
        body["id"] = "another"
        XCTAssertThrowsError(try read())
        body["id"] = "run"
        for state in ["paused","cancelled","failed","unexpected"] {
            body["status"] = state
            XCTAssertThrowsError(try read())
        }
        body["status"] = "completed"
        body["result"] = "  "
        XCTAssertThrowsError(try read())
    }

    func testVoiceEndpointRequiresWordsAndQuiet() {
        var gate = VoiceEndpoint()
        XCTAssertFalse(gate.shouldFinish(level:0,at:10))
        gate.heard("first",at:11)
        XCTAssertFalse(gate.shouldFinish(level:0,at:11.5))
        XCTAssertFalse(gate.shouldFinish(level:0.8,at:12))
        XCTAssertFalse(gate.shouldFinish(level:0,at:12.5))
        gate.heard("first second",at:12.7)
        XCTAssertFalse(gate.shouldFinish(level:0,at:13))
        XCTAssertTrue(gate.shouldFinish(level:0,at:14.5))
    }

    func testVoiceGuardKeepsDraftAndAttachmentsIntact() async {
        let workspace = NativeWorkspace(api:fixture())
        workspace.open(.draft("Unsent text")); await workspace.requestTask?.value
        let call = VoiceConversation(workspace:workspace)
        XCTAssertNotNil(call.blockReason)
        XCTAssertEqual(workspace.dock.textView.text,"Unsent text")
        workspace.dock.textView.text = ""
        workspace.draftFiles = [DraftFile(name:"notes.txt",mime:"text/plain",bytes:Data([0]))]
        XCTAssertNotNil(call.blockReason)
        workspace.draftFiles = []
        XCTAssertNil(call.blockReason)
        workspace.generation = UUID()
        XCTAssertNotNil(call.blockReason)
    }

    func testVoiceSendRequiresConfirmationAndTracksOnlyItsReply() async {
        // This assertion compares an exact response from FixtureProtocol. A previously
        // selected local model must not bypass the in-process fixture.
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode", "inferencePolicy", CustomProvider.selection]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: keys[0])
        defaults.set(IntelligencePolicy.cloudOnly.rawValue, forKey: keys[1])
        defaults.removeObject(forKey: keys[2])
        let workspace = NativeWorkspace(api:fixture())
        workspace.open(.draft("")); await workspace.requestTask?.value
        let call = VoiceConversation(workspace:workspace)
        call.loadViewIfNeeded()
        XCTAssertNil(call.sendConfirmed("   "))
        XCTAssertNil(workspace.streamTask)
        let memory = workspace.voiceDialogue
        memory.append("Can we go hiking?", "Check the forecast.", from: .avatar("a"), via: .cloud)
        let response = call.sendConfirmed("Check the weather")
        XCTAssertTrue(workspace.voiceDialogue === memory)
        XCTAssertEqual(memory.turns(for: .voice, via: .cloud).count, 2)
        await workspace.streamTask?.value
        XCTAssertNotNil(response)
        XCTAssertEqual(workspace.thread?.turns.last?.id,response)
        XCTAssertEqual(workspace.thread?.turns.last?.content,"Hello")
    }
}

extension WorkspaceTests {
    func testReplyActionsOnlyOnCompletedAssistantText() {
        let controller = NativeWorkspace()
        controller.loadViewIfNeeded()
        controller.thread = LocalThread(title:"Trip",turns:[
            LocalTurn(role:"user",content:"A question"),
            LocalTurn(role:"assistant",content:"The answer"),
            LocalTurn(role:"assistant",content:"Partial",failed:true),
            LocalTurn(role:"assistant",content:"Final answer")])
        controller.showChat()
        func controls(_ view:UIView) -> [String] {
            [view.accessibilityIdentifier].compactMap { $0 } + view.subviews.flatMap(controls)
        }
        for index in 0...3 {
            let cell = controller.tableView(controller.table,cellForRowAt:IndexPath(row:index,section:0))
            let ids = controls(cell)
            for id in ["replyCopy","replySpeak","replyShare","replyMore"] {
                XCTAssertEqual(ids.contains(id),index == 3)
            }
        }
    }

    func testPrivateSharesKeepConversationGalleryWithoutPublicLinks() {
        func ids(_ view: UIView) -> Set<String> {
            Set([view.accessibilityIdentifier].compactMap { $0 }).union(view.subviews.flatMap { ids($0) })
        }
        let file = ReplyShareController(files:[URL(fileURLWithPath:"/tmp/secret.json")])
        let text = ReplyShareController(localText:"Water")
        for sheet in [file, text] {
            let items = ids(sheet.view)
            XCTAssertTrue(items.isSuperset(of:["replyCards","replyCopyCard","replyShareCard"]))
            XCTAssertFalse(items.contains("replyCopyLink"))
        }
        XCTAssertTrue(ids(file.view).isSuperset(of:["file.save","file.share"]))
        XCTAssertTrue(ids(text.view).isSuperset(of:["replyCopyText","replyShareText"]))
    }

    func testTaiwanFlagInBothMessageDirections() {
        func labels(_ view: UIView) -> [UILabel] {
            (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels($0) }
        }
        for role in ["assistant", "user"] {
            let cell = TurnCell(style: .default, reuseIdentifier: nil)
            let turn = LocalTurn(role: role, content: "Taiwan 🇹🇼 🇯🇵 🇹🇼")
            cell.render(turn, formatted: nil, cost: nil, above: false, below: false,
                        showsTime: false, streaming: false, retry: nil, onFile: { _ in })
            let body = labels(cell).first { $0.text?.contains("Taiwan") == true }
            XCTAssertEqual(body?.accessibilityLabel, turn.content)
            XCTAssertEqual(body?.text, "Taiwan \u{fffc} 🇯🇵 \u{fffc}")
            XCTAssertNotNil(body?.attributedText?.attribute(.attachment, at: 7, effectiveRange: nil))
        }
    }

    func testReplyCardRendersAllStylesAndKeepsFullText() throws {
        let text = String(repeating:"河畔晨間散步。A quiet walk by the river. ",count:80)
        let sheet = ReplyShareController(text:text)
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x:0,y:0,width:390,height:560)
        sheet.view.layoutIfNeeded()
        XCTAssertEqual(sheet.text,text)
        let cards = try ReplyCardStyle.allCases.map { style -> Data in
            let image = style.image(text)
            XCTAssertEqual(image.size.width,372)
            XCTAssertEqual(image.size.height,272)
            return try XCTUnwrap(image.pngData())
        }
        XCTAssertEqual(Set(cards).count,3)
    }

    func testWebSearchRequiresExplicitQueryAndEscapesDelimiters() {
        XCTAssertNil(NativeWorkspace.replySearchURL("    "))
        let phrase = "C++ & 10% #1 你好"
        let url = NativeWorkspace.replySearchURL(phrase)
        let query = url.flatMap { URLComponents(url:$0,resolvingAgainstBaseURL:false)?.queryItems }
        XCTAssertEqual(query?.count,1)
        XCTAssertEqual(query?.first?.value,phrase)
        XCTAssertNil(url?.fragment)
        XCTAssertEqual(url?.scheme,"https")
    }
}

extension WorkspaceTests {
    func testLibraryIsScopedAndPreservesEmptyProjects() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try ChatArchive(user:"A",base:root)
        let b = try ChatArchive(user:"B",base:root)
        let id = UUID()
        var library = LibraryIndex()
        try library.create("  Roadmap  ", threads:[])
        XCTAssertThrowsError(try library.create("roadMAP", threads:[]))
        XCTAssertThrowsError(try library.create("  ", threads:[]))
        library.favorites.insert(id)
        try library.save(in:a)
        let loaded = try LibraryIndex.load(in:a)
        XCTAssertEqual(loaded.projects, ["Roadmap"])
        XCTAssertTrue(loaded.favorites.contains(id))
        let separate = try LibraryIndex.load(in:b)
        XCTAssertTrue(separate.projects.isEmpty && separate.favorites.isEmpty)
        XCTAssertNotEqual(LocalReminder.prefix(a), LocalReminder.prefix(b))
    }

    func testSpaceDeduplicatesBranchesAndOmitsTrashedThreads() {
        let image = LocalAttachment(name:"Sunset.jpg",mime:"image/jpeg")
        let doc = LocalAttachment(name:"Notes.pdf",mime:"application/pdf")
        let first = LocalThread(title:"First",turns:[LocalTurn(role:"user",content:"",files:[image,doc])])
        let branch = LocalThread(title:"Branch",turns:first.turns)
        let trash = LocalThread(title:"Trash",turns:[LocalTurn(role:"user",content:"",files:[LocalAttachment(name:"Other",mime:"text/plain")])],deleted:Date())
        let library = LibraryIndex()
        let entries = library.files(in:[first,branch,trash])
        XCTAssertEqual(Set(entries.map { $0.file.id }),[image.id,doc.id])
        XCTAssertEqual(entries.count,2)
        XCTAssertEqual(entries.filter { $0.isImage }.first?.file.id,image.id)
    }

    func testLibraryOmitsLockedAndArchivedConversations() {
        let file = LocalAttachment(name:"Sensitive.png",mime:"image/png")
        let turn = LocalTurn(role:"user",content:"",files:[file])
        let hidden = [LocalThread(title:"Private",turns:[turn],locked:true,project:"Alpha"),
                      LocalThread(title:"Archived",turns:[turn],archived:true,project:"Bravo")]
        XCTAssertTrue(LibraryIndex().files(in:hidden).isEmpty)
        XCTAssertTrue(LibraryIndex().names(in:hidden).isEmpty)
    }

    func testPastDueRemindersOnlyCompleteIfActiveAndOneOff() {
        let now = Date()
        var item = LocalReminder(title:"Review",date:now.addingTimeInterval(-3600))
        XCTAssertEqual(item.state(at:now),.completed)
        item.paused = true
        XCTAssertEqual(item.state(at:now),.paused)
        item.paused = false
        item.frequency = .daily
        XCTAssertEqual(item.state(at:now),.active)
        XCTAssertNil(item.components.day)
        XCTAssertNil(item.components.weekday)
        item.frequency = .weekly
        XCTAssertEqual(item.components.weekday, Calendar.current.component(.weekday, from:item.date))
        item.completed = true
        XCTAssertEqual(item.state(at:now),.completed)
    }
}

extension WorkspaceTests {
    func testGuestSettingsExposeLocalControlsOnly() throws {
        let workspace = NativeWorkspace(api:fixture())
        workspace.loadViewIfNeeded()
        workspace.settingsHub()
        XCTAssertEqual(workspace.rows.first?.title,L10n.string("Sign in", table: .common))
        XCTAssertFalse(workspace.rows.contains { $0.title == L10n.string("Subscription", table: .common) })
        let general = try XCTUnwrap(workspace.rows.first { $0.title == L10n.string("General", table: .common) })
        general.action?()
        for name in ["Start screen","Haptic feedback","Auto-correct spelling"] {
            XCTAssertTrue(workspace.rows.contains { $0.title == L10n.string(name, table: .common) && $0.action != nil })
        }
        workspace.settingsHub()
        try XCTUnwrap(workspace.rows.first { $0.title == L10n.string("Appearance", table: .common) }?.action)()
        XCTAssertEqual(workspace.settingsPage,"Appearance")
        XCTAssertTrue(workspace.rows.contains { $0.title == L10n.string("Accent color", table: .common) && $0.roomCell != nil })
        workspace.settingsHub()
        XCTAssertNotNil(workspace.settingsCell(at:IndexPath(row:0,section:0)))
    }

    func testAccountSettingsRetainAccessToPanelsAndProtectQuotaMath() async throws {
        let workspace = NativeWorkspace(api:fixture())
        workspace.open(.draft("")); await workspace.requestTask?.value
        workspace.settingsHub()
        for name in ["Account","Subscription","Usage and limits","Preferences","Security and login"] {
            XCTAssertTrue(workspace.rows.contains { $0.title == L10n.string(name, table: .common) && $0.action != nil })
        }
        XCTAssertNil(PlanUsage([:]))
        XCTAssertNil(PlanUsage(["usedThisMonth":1,"grantedQuota":0]))
        XCTAssertEqual(PlanUsage(["usedThisMonth":3,"grantedQuota":4])?.fraction,0.75)
        XCTAssertEqual(PlanUsage(["usedThisMonth":10,"grantedQuota":4])?.fraction,1)
    }
}

extension WorkspaceTests {
    func testPrivateAndArchivedConversationsStayOutOfSearchAndExport() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        let archive = try ChatArchive(user:"A",base:base)
        var secret = LocalThread(title:"Private"); secret.locked = true
        var archived = LocalThread(title:"Later"); archived.archived = true
        try [secret,archived,LocalThread(title:"Visible")].forEach(archive.store)
        XCTAssertEqual(ThreadLink.visible(archive.threads).map(\.title),["Visible"])
        let data = try Data(contentsOf:archive.exportChats())
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("Private"))
        XCTAssertEqual(try LocalThread.imported(archived.wire()).archived,true)
        let room = NativeWorkspace()
        room.loadViewIfNeeded(); room.archive = archive; room.showHistory()
        XCTAssertEqual(room.rows.map(\.title),["Visible"])
        room.showingArchived = true; room.showHistory()
        XCTAssertEqual(room.rows.map(\.title),["Later"])
    }
}

extension WorkspaceTests {
    func testProviderMarksAlignAtDifferentWindowSizes() throws {
        let login = SignInController()
        login.loadViewIfNeeded()
        func elements(_ view:UIView)->[UIView] { [view] + view.subviews.flatMap(elements) }
        let marks = elements(login.view).filter { $0.accessibilityIdentifier?.hasPrefix("mark-") == true }
        XCTAssertEqual(marks.count,4)
        for width:CGFloat in [320,390,440,744,951,1180,550] {
            login.view.frame = CGRect(x:0,y:0,width:width,height:680)
            login.view.setNeedsLayout(); login.view.layoutIfNeeded()
            let rects = marks.map { $0.convert($0.bounds,to:login.view) }
            let x = try XCTUnwrap(rects.first?.minX)
            for rect in rects {
                XCTAssertEqual(rect.minX,x,accuracy:0.5)
                XCTAssertGreaterThanOrEqual(rect.width,21)
                XCTAssertGreaterThan(rect.minX,10)
                XCTAssertLessThan(rect.maxX,width-10)
            }
        }
    }
}

@MainActor final class NavigationRegressionTests:XCTestCase {
    func testRestingTabTintsTheBackgroundUnlessTransparencyIsReduced() {
        let tint = TabRibbon.restingColor(reduceTransparency:false)
        let opaque = TabRibbon.restingColor(reduceTransparency:true)
        for style in [UIUserInterfaceStyle.light,.dark] {
            let traits = UITraitCollection(userInterfaceStyle:style)
            let color = tint.resolvedColor(with:traits)
            XCTAssertGreaterThan(color.cgColor.alpha,0)
            XCTAssertLessThan(color.cgColor.alpha,1)
            XCTAssertEqual(color.withAlphaComponent(1),TideTheme.ink.color.resolvedColor(with:traits))
            XCTAssertEqual(opaque.resolvedColor(with:traits).cgColor.alpha,1)
        }
    }

    func testScrubbingTabsStaysInsideTheRibbonAndHandsOverOnePageAtATime() {
        XCTAssertEqual(TabRibbon.bounded(1.4,count:3),1.4)
        for pull:CGFloat in [0.2,1,8] {
            XCTAssertGreaterThan(TabRibbon.bounded(-pull,count:3),-0.15)
            XCTAssertLessThan(TabRibbon.bounded(2 + pull,count:3),2.15)
        }
        XCTAssertEqual(TabRibbon.landing(0.4,speed:0,count:3),0)
        XCTAssertEqual(TabRibbon.landing(0.4,speed:9,count:3),1)
        XCTAssertEqual(TabRibbon.landing(2.1,speed:40,count:3),2)
        XCTAssertEqual(TabStage.presence(0),1)
        // Halfway between two tabs neither page shows, so they never overlap.
        XCTAssertEqual(TabStage.presence(0.5),0)
        XCTAssertEqual(TabStage.presence(-0.5),0)
    }

    func testPageLeavingACardFillsTheNextFullScreen() {
        let page = UIViewController()
        let card = PopupController(page)
        card.loadViewIfNeeded()
        XCTAssertFalse(page.view.translatesAutoresizingMaskIntoConstraints)
        page.leaveContainer()
        XCTAssertNil(page.parent)
        let host = UIView(frame:CGRect(x:0,y:0,width:420,height:912))
        page.view.frame = host.bounds
        host.addSubview(page.view)
        host.layoutIfNeeded()
        XCTAssertEqual(page.view.frame,host.bounds)
    }

    func testPrivateWorkspaceInheritsAppearanceAndRecolorsBackground() throws {
        let workspace = NativeWorkspace()
        workspace.temporary = true
        workspace.loadViewIfNeeded()
        XCTAssertEqual(workspace.overrideUserInterfaceStyle,.unspecified)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = workspace
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let sky = try XCTUnwrap(workspace.view.subviews.first { $0 is PrivateSky })
        let gradient = try XCTUnwrap(sky.layer as? CAGradientLayer)
        for style in [UIUserInterfaceStyle.light,.dark,.light] {
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            XCTAssertEqual(sky.traitCollection.userInterfaceStyle,style)
            workspace.view.layoutIfNeeded()
            sky.setNeedsLayout()
            sky.layoutIfNeeded()
            let stops = try XCTUnwrap(gradient.colors as? [CGColor])
            XCTAssertFalse(stops.isEmpty)
            for stop in stops {
                let red = try XCTUnwrap(stop.components?.first)
                if style == .dark { XCTAssertLessThan(red,0.3) }
                else { XCTAssertGreaterThan(red,0.85) }
            }
        }
    }

    func testDotFieldRemainsInPlaceWhileResolvingItsOwner() {
        let screen = NativeWorkspace()
        screen.botMode = true
        screen.resumeBot()
        defer { screen.finishSession() }
        XCTAssertFalse(screen.dock.isHidden)
        XCTAssertFalse(screen.dock.isUserInteractionEnabled)
        XCTAssertFalse(screen.canTalk)
    }

    func testSharingPhotoKeepsOriginalAndNeverOffersPublicLink() throws {
        let preview = UIGraphicsImageRenderer(size:CGSize(width:60,height:80)).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x:0,y:0,width:60,height:80))
        }
        let file = DraftFile(name:"Portrait.png",mime:"image/png",bytes:try XCTUnwrap(preview.pngData()))
        let sheet = ReplyShareController(picture:.init(preview:preview,file:file))
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x:0,y:0,width:390,height:560)
        sheet.view.layoutIfNeeded()
        func elements(_ view:UIView) -> [UIView] { [view] + view.subviews.flatMap(elements) }
        XCTAssertNil(sheet.sheetPresentationController?.preferredCornerRadius)
        let all = elements(sheet.view)
        let ids = Set(all.compactMap(\.accessibilityIdentifier))
        XCTAssertTrue(ids.isSuperset(of:["photo.copy","photo.files","photo.save","photo.more"]))
        XCTAssertFalse(ids.contains("replyCopyLink"))
        let files = try XCTUnwrap(all.first { $0.accessibilityIdentifier == "photo.files" })
        let ancestors = sequence(first:files,next:{ $0.superview })
        let actionStrip = try XCTUnwrap(ancestors.compactMap { $0 as? UIScrollView }.first)
        XCTAssertFalse(actionStrip.clipsToBounds,"A pressed glass button must be free to expand above the action strip.")
        let gallery = try XCTUnwrap(all.first { $0.accessibilityIdentifier == "replyCards" } as? UIScrollView)
        let images = elements(gallery).compactMap { ($0 as? UIImageView)?.image }
        XCTAssertEqual(images.count,3)
        XCTAssertTrue(images.first === preview)
        XCTAssertEqual(gallery.contentOffset.x,0,accuracy:1)
        XCTAssertEqual(Set(images.compactMap { $0.pngData() }).count,3)
    }

    func testMediaRailUsesOneAxisAndFallsBackBeforeToolsOverlapUndo() throws {
        let rail = DuoActionRail(centerX:810,top:136,bottom:612)
        let column = try XCTUnwrap(rail.toolFrame(count:6))
        XCTAssertEqual(column.midX,rail.buttonFrame(0).midX)
        XCTAssertEqual(column.maxY,rail.bottom)
        XCTAssertGreaterThanOrEqual(column.height-8,6*TideTheme.hit)
        for index in 0...2 {
            XCTAssertEqual(rail.buttonFrame(index).midX,column.midX)
            if index > 0 { XCTAssertGreaterThan(rail.buttonFrame(index).minY,rail.buttonFrame(index-1).maxY) }
        }
        XCTAssertGreaterThan(column.minY,rail.buttonFrame(1).maxY)
        XCTAssertNil(DuoActionRail(centerX:810,top:136,bottom:420).toolFrame(count:6))
    }

    func testDepthEditorKeepsTheCanvasAndInspectorInsideTheCurrentWindow() {
        for (w,h) in [(320,540),(390,780),(620,440),(780,552),(1032,1320),(1290,928)] {
            let safe = CGRect(x:12,y:32,width:w,height:h)
            let layout = DepthLayout(safe:safe,division:nil)
            for frame in [layout.header,layout.stage,layout.panel,layout.tools,layout.modes] {
                XCTAssertTrue(safe.contains(frame),"\(safe) vs \(frame)")
                XCTAssertGreaterThan(frame.height,0)
            }
            XCTAssertFalse(layout.stage.intersects(layout.panel))
            XCTAssertFalse(layout.stage.intersects(layout.modes))
            XCTAssertFalse(layout.header.intersects(layout.stage))
            XCTAssertGreaterThanOrEqual(layout.modes.height,52)
            if w > 700 {
                XCTAssertGreaterThanOrEqual(layout.header.minX-safe.minX,24)
                XCTAssertGreaterThanOrEqual(layout.header.minY-safe.minY,16)
                XCTAssertGreaterThanOrEqual(safe.maxY-layout.tools.maxY,20)
            }
        }
    }

    func testAdjustmentTracksShareColumnsAcrossLabelsAndValues() throws {
        for width:CGFloat in [240,323,410] {
            var frames:[CGRect] = []
            for (label,value) in [("Gradient","0%"),("Angle","−180°"),("Offset","−100%"),("Color Strength","100%"),("水平位置","50%")] {
                let row = DepthAdjustmentRow(name:label)
                row.bounds.size = CGSize(width:width,height:width < 292 ? 80 : 50)
                row.value.text = value
                row.layoutIfNeeded()
                let frame = row.slider.frame
                XCTAssertGreaterThanOrEqual(frame.height,44)
                XCTAssertGreaterThanOrEqual(frame.width,120)
                XCTAssertFalse(frame.intersects(row.title.frame))
                XCTAssertFalse(frame.intersects(row.value.frame))
                XCTAssertEqual(row.slider.accessibilityLabel,label)
                frames.append(frame)
            }
            XCTAssertTrue(frames.allSatisfy { $0 == frames[0] })
        }
        XCTAssertGreaterThan(DepthAdjustmentRow.minimumHeight(width:400,category:.accessibilityMedium),70)
        XCTAssertEqual(DepthAdjustmentRow.minimumHeight(width:640,category:.extraExtraLarge),46)
    }

    func testDepthInspectorTracksRowsWithoutMovingTheCanvasOrCrossingTheHinge() {
        let safe = CGRect(x:0,y:0,width:864,height:610)
        let hinge = CGRect(x:450,y:0,width:14,height:610)
        let layout = DepthLayout(safe:safe,division:hinge)
        let color = layout.inspector(rows:4)
        let gradient = layout.inspector(rows:3)
        XCTAssertGreaterThan(color.height,gradient.height)
        XCTAssertGreaterThanOrEqual(gradient.height,3*44)
        XCTAssertEqual(color.midY,gradient.midY,accuracy:0.5)
        XCTAssertTrue(layout.panel.contains(color))
        XCTAssertFalse(color.intersects(hinge))
        XCTAssertEqual(layout.inspector(rows:20),layout.panel)
        let narrow = DepthLayout(safe:CGRect(x:0,y:0,width:390,height:780),division:nil)
        XCTAssertEqual(narrow.inspector(rows:3).maxY,narrow.panel.maxY,accuracy:0.5)
    }

    func testDepthEditorSeparatesControlsAcrossPhysicalDivision() {
        let safe = CGRect(x:0,y:0,width:864,height:610)
        let hinge = CGRect(x:450,y:0,width:14,height:610)
        let book = DepthLayout(safe:safe,division:hinge)
        XCTAssertLessThan(book.stage.maxX,hinge.minX)
        XCTAssertLessThan(book.modes.maxX,hinge.minX)
        XCTAssertGreaterThan(book.panel.minX,hinge.maxX)
        let desk = DepthLayout(safe:safe,division:CGRect(x:0,y:300,width:864,height:10))
        XCTAssertLessThan(desk.stage.maxY,300)
        XCTAssertGreaterThan(desk.panel.minY,310)
    }

    func testConversationEmptyStateScrollsWhenSpaceIsShortAndRecentersAfterResize() throws {
        let state = WorkspaceState("bubble.left.and.bubble.right.fill","No conversations yet.",
                                   "Start a chat to keep it here.",start:{})
        state.frame = CGRect(x:0,y:0,width:310,height:74)
        state.layoutIfNeeded()
        let scroll = try XCTUnwrap(state.subviews.compactMap { $0 as? UIScrollView }.first)
        let stack = try XCTUnwrap(scroll.subviews.compactMap { $0 as? UIStackView }.first)
        let action = try XCTUnwrap(stack.arrangedSubviews.last as? UIButton)
        XCTAssertTrue(scroll.clipsToBounds)
        XCTAssertGreaterThan(scroll.contentSize.height,scroll.bounds.height)
        XCTAssertGreaterThanOrEqual(stack.frame.minY,15.5)
        scroll.setContentOffset(CGPoint(x:0,y:scroll.contentSize.height-scroll.bounds.height),animated:false)
        XCTAssertTrue(scroll.bounds.contains(action.convert(action.bounds,to:scroll)))
        state.frame.size.height = 520
        state.layoutIfNeeded()
        XCTAssertEqual(scroll.contentSize.height,520,accuracy:1)
        XCTAssertEqual(stack.frame.midY,260,accuracy:1)
    }

    func testSidebarLibraryRequestsNeverStageTheToolsTab() {
        let home = HomeController()
        let sidebar = PadSidebar(hasNativeTabs:true)
        home.sidebar = sidebar
        home.loadViewIfNeeded()
        var changes:[Int] = []
        home.onNativeTab = { changes.append($0) }
        for target in [WorkspaceDestination.scheduled,.projects] {
            home.receive(.show(target))
            XCTAssertEqual(sidebar.selection,.show(target))
        }
        home.activateTab(0)
        XCTAssertEqual(sidebar.selection,.compose)
        XCTAssertEqual(changes,[HomeController.Page.projects.rawValue,0],"Only Projects has a tab of its own")
    }

    func testNeutralAccentAlwaysContrastsWithPrimarySurfaces() {
        for style in [UIUserInterfaceStyle.light,.dark] {
            var traits = UITraitCollection(userInterfaceStyle:style)
            traits = traits.modifyingTraits { $0[TideTheme.AccentTrait.self] = TideTheme.AccentChoice.white.rawValue }
            let ink = TideTheme.controlAccent.color.resolvedColor(with:traits)
            XCTAssertEqual(ink,style == .dark ? .white : .black)
            XCTAssertNotEqual(ink,TideTheme.onAccent.resolvedColor(with:traits))
        }
    }

    func testToolsAndSettingsScrollThroughSafeAreaAndRestoreConversationEdges() throws {
        let room = NativeWorkspace()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = room
        window.isHidden = false
        defer { window.isHidden = true }
        room.additionalSafeAreaInsets.bottom = 24
        let viewport = try XCTUnwrap(room.table.superview)
        for (route,page) in [(WorkspaceDestination.settings,"Settings"), (.plugins,"Plugins"), (.settings,"General"), (.settingsPanel("Vault"),"Vault"), (.files,"Files"), (.agents,"Subagents")] {
            room.settingsStack = page == "Settings" ? [] : [("Settings",0)]
            room.destination = route
            room.settingsPage = page
            room.view.setNeedsLayout()
            room.view.layoutIfNeeded()
            XCTAssertEqual(viewport.frame.maxY,room.view.bounds.maxY,accuracy:0.5)
            XCTAssertGreaterThanOrEqual(room.table.contentInset.bottom,room.view.safeAreaInsets.bottom)
            XCTAssertNil(viewport.layer.mask)
            if #available(iOS 26,*) {
                XCTAssertTrue(room.table.bottomEdgeEffect.isHidden)
                XCTAssertFalse(room.table.topEdgeEffect.isHidden)
                XCTAssertEqual(room.table.topEdgeEffect.style,.soft)
            }
        }
        room.destination = .history
        room.view.setNeedsLayout()
        room.view.layoutIfNeeded()
        if #available(iOS 26,*) {
            XCTAssertNil(viewport.layer.mask)
            XCTAssertEqual(room.table.topEdgeEffect.style,.soft)
            XCTAssertTrue(room.table.bottomEdgeEffect.isHidden)
            XCTAssertEqual(viewport.frame.maxY,room.view.bounds.maxY,accuracy:0.5)
        }
    }

    func testFloatingTabPagesKeepProgressiveBottomEdges() {
        guard #available(iOS 26,*) else { return }
        let viewport = ToolViewport()
        viewport.tideEdges(top:[],bottom:[])
        XCTAssertEqual(viewport.topEdgeEffect.style,.soft)
        XCTAssertFalse(viewport.bottomEdgeEffect.isHidden)
        let table = UITableView()
        table.tideEdges(top:[],bottom:[])
        for shared in [true,false,true] {
            table.tidePageEdges(floatingFooter:shared)
            XCTAssertEqual(table.bottomEdgeEffect.isHidden,!shared)
            XCTAssertEqual(table.bottomEdgeEffect.style,.soft)
            XCTAssertEqual(table.topEdgeEffect.style,.soft)
        }
    }

    func testPluginsRetainsItsEntryPointAfterReturningFromSkills() {
        let room = NativeWorkspace()
        room.loadViewIfNeeded()
        room.destination = .plugins
        room.settingsPage = "Plugins"
        for enteredViaSettings in [false,true] {
            room.settingsStack = enteredViaSettings ? [("Settings",0)] : []
            room.settingsBackButton()
            XCTAssertEqual(room.isSettingsList,enteredViaSettings)
            XCTAssertEqual(room.headerMenu?.accessibilityLabel,L10n.string(enteredViaSettings ? "Skills" : "Conversations", table: .common))
        }
    }

    func testWorkspaceSelectionTracksCancelledTouchesAndReuse() throws {
        let cell = UITableViewCell()
        cell.setWorkspaceSelection(true)
        let plain = cell.configurationState
        let update = try XCTUnwrap(cell.configurationUpdateHandler)
        update(cell,plain)
        let idle = cell.backgroundConfiguration?.backgroundColor
        var pressed = plain
        pressed.isHighlighted = true
        update(cell,pressed)
        let background = try XCTUnwrap(cell.backgroundConfiguration)
        XCTAssertGreaterThan(background.cornerRadius,0)
        XCTAssertGreaterThan(background.backgroundInsets.leading,0)
        XCTAssertGreaterThan(background.backgroundInsets.trailing,0)
        XCTAssertNotEqual(background.backgroundColor,idle)
        update(cell,plain)
        XCTAssertEqual(cell.backgroundConfiguration?.backgroundColor,idle)
        cell.setWorkspaceSelection(false)
        try XCTUnwrap(cell.configurationUpdateHandler)(cell,pressed)
        XCTAssertEqual(cell.backgroundConfiguration?.backgroundColor,idle)
    }

    func testQuotePanCannotStealScrollingOrSidebar() async {
        let cell = TurnCell(style:.default,reuseIdentifier:nil)
        let pan = cell.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first
        XCTAssertNotNil(pan?.delegate)
    }

    func testCharacterInstructionScopeAndPersistence() throws {
        let legacy = Data(#"{"name":"My old Dot","character":"Bot"}"#.utf8)
        var profile = try JSONDecoder().decode(BotProfile.self,from:legacy)
        XCTAssertNil(profile.personality)
        let style = DotPersonality(tone:.curious,detail:4,expressivity:1)
        profile.personality = style
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        try profile.save(to:defaults)
        XCTAssertEqual(BotProfile.read(from:defaults).personality,style)
        XCTAssertEqual(style.shortLabel,"curious")
        let workspace = NativeWorkspace()
        let thread = LocalThread(title:"Test")
        workspace.botMode = true
        XCTAssertTrue(workspace.instruction(thread,profile:profile).isEmpty)
        let compiled = DotContext.compile(route:.local,query:"Hi",thread:thread,profile:profile,deviceOwner:false)
        XCTAssertTrue(compiled.instructions.contains("Personality: curious."))
    }

    func testAccentRemainsReadableAcrossAppearances() {
        for hex in TideTheme.AccentChoice.allCases.map(\.rawValue) + ["FFFFFF","000000","0055FF","FFEDF3","87F94B","FFFFFE","020202"] {
            for style in [UIUserInterfaceStyle.dark,.light] {
                let traits = UITraitCollection { traits in
                    traits.userInterfaceStyle = style
                    traits[TideTheme.AccentTrait.self] = hex
                }
                let fill = TideTheme.controlAccent.color.resolvedColor(with:traits)
                let ink = TideTheme.onAccent.resolvedColor(with:traits)
                func luminance(_ color:UIColor) -> CGFloat {
                    var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 0
                    XCTAssertTrue(color.getRed(&r,green:&g,blue:&b,alpha:&a))
                    func linear(_ x:CGFloat) -> CGFloat { x <= 0.04045 ? x/12.92 : pow((x+0.055)/1.055,2.4) }
                    return 0.2126*linear(r) + 0.7152*linear(g) + 0.0722*linear(b)
                }
                let surface = luminance(TideTheme.bubbleFill.resolvedColor(with:traits))
                let body = luminance(TideTheme.bubbleInk.resolvedColor(with:traits))
                XCTAssertGreaterThanOrEqual((max(surface,body)+0.05)/(min(surface,body)+0.05),4.5,hex)
                let x = luminance(fill), y = luminance(ink)
                // Terracotta is a fixed brand color under a large white glyph.
                XCTAssertGreaterThanOrEqual((max(x,y)+0.05)/(min(x,y)+0.05),hex == TideTheme.AccentChoice.terracotta.rawValue ? 3 : 4.5)
                let toggle = AccentSwitch()
                toggle.setOn(true, animated:false)
                XCTAssertEqual(luminance(toggle.onTintColor!.resolvedColor(with:traits)),x,accuracy:0.001)
                XCTAssertEqual(luminance(toggle.thumbTintColor!.resolvedColor(with:traits)),y,accuracy:0.001)
                toggle.isOn = false
                XCTAssertEqual(luminance(toggle.thumbTintColor!.resolvedColor(with:traits)),1,accuracy:0.001)
                if style == .dark && hex == "FFFFFF" { XCTAssertEqual(x,1,accuracy:0.001) }
            }
        }
    }

    func testDefaultCharacterIsDot() async {
        XCTAssertEqual(BotProfile().name,"Dot")
    }
}

extension WorkspaceTests {
    func testDictationKeepsTheComposerInPlace() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        let host = UIViewController()
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.backgroundColor = TideTheme.paper.color
        let input = GlassInput()
        host.view.install(input)
        NSLayoutConstraint.activate([
            input.leadingAnchor.constraint(equalTo:host.view.leadingAnchor,constant:16),
            input.trailingAnchor.constraint(equalTo:host.view.trailingAnchor,constant:-16),
            input.centerYAnchor.constraint(equalTo:host.view.centerYAnchor)
        ])
        input.update(editing:false,recording:false)
        host.view.layoutIfNeeded()
        let resting = input.frame
        input.converse = {}
        for expanded in [true,false] {
            input.update(editing:expanded,recording:false)
            host.view.layoutIfNeeded()
            let mic = input.mic.convert(input.mic.bounds,to:input)
            let voice = input.action.convert(input.action.bounds,to:input)
            XCTAssertEqual(abs(voice.midX - mic.midX),TideTheme.hit,accuracy:0.5)
            input.listen(true)
            input.update(editing:expanded,recording:false)
            host.view.layoutIfNeeded()
            let stop = input.dictation.stop
            let send = try XCTUnwrap(input.dictation.arrangedSubviews.last)
            XCTAssertEqual(stop.convert(stop.bounds,to:input).midX,mic.midX,accuracy:0.5)
            XCTAssertEqual(send.convert(send.bounds,to:input).midX,voice.midX,accuracy:0.5)
            input.listen(false)
            input.update(editing:expanded,recording:false)
            host.view.layoutIfNeeded()
        }
        XCTAssertTrue(input.dictation.isHidden)
        input.listen(true)
        input.update(editing:false,recording:false)
        host.view.layoutIfNeeded()
        XCTAssertFalse(input.dictation.isHidden)
        XCTAssertEqual(input.frame.minY,resting.minY,accuracy:0.5)
        XCTAssertEqual(input.frame.height,resting.height,accuracy:0.5)
        XCTAssertGreaterThan(input.dictation.wave.bounds.width,40)
        // Silence, then a voice. The trace is drawn from levels alone.
        for step in 0..<150 {
            input.dictation.wave.hear(step < 50 ? 0 : abs(sin(CGFloat(step) * 0.7)))
            RunLoop.main.run(until:Date().addingTimeInterval(0.016))
        }
        let shot = XCTAttachment(image:UIGraphicsImageRenderer(bounds:input.frame.insetBy(dx:-12,dy:-20)).image { _ in
            host.view.drawHierarchy(in:host.view.bounds,afterScreenUpdates:true)
        })
        shot.name = "Dictation"
        shot.lifetime = .keepAlways
        add(shot)
        var endings:[DictationBar.Ending] = []
        input.dictation.finish = { endings.append($0) }
        input.dictation.arrangedSubviews.compactMap { $0 as? UIButton }.forEach { $0.sendActions(for:.touchUpInside) }
        XCTAssertEqual(endings,[.cancel,.stop,.send])
        input.listen(false)
        input.update(editing:false,recording:false)
        XCTAssertTrue(input.dictation.isHidden)
    }

    func testVoiceLevelFollowsLoudness() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:16000,channels:1))
        func level(_ gain:Float) throws -> CGFloat {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024))
            buffer.frameLength = 1024
            for index in 0..<1024 { buffer.floatChannelData![0][index] = gain * sin(Float(index) * 0.3) }
            return VoiceDraft.level(buffer)
        }
        XCTAssertEqual(try level(0),0)
        XCTAssertLessThan(try level(0.01),try level(0.1))
        XCTAssertLessThanOrEqual(try level(1),1)
    }

    func testSearchPutsNamesThatBeginWithTheWordsFirst() {
        let names = ["Projects","Files","Settings","Scheduled","Tools","Skills"].map { ($0,$0) }
        XCTAssertEqual(SearchPalette.ranked(names,"s").map(\.1),["Settings","Scheduled","Skills","Projects"])
        XCTAssertEqual(SearchPalette.ranked(names,"SET").map(\.1),["Settings"])
        XCTAssertTrue(SearchPalette.ranked(names,"zz").isEmpty)
    }

    func testLiftedMessageKeepsOnlyTheFinalOutgoingTail() throws {
        let host = UIViewController()
        host.view.frame = CGRect(x:0,y:0,width:390,height:810)
        let source = MessageSurface(frame:CGRect(x:150,y:200,width:200,height:56))
        host.view.addSubview(source)
        for (role,joined,expected) in [("user",false,true),("user",true,false),("assistant",false,false)] {
            source.outgoing = role == "user"
            source.joinedBelow = joined
            let turn = LocalTurn(role:role,content:"Hello")
            let cell = TurnCell(style:.default,reuseIdentifier:nil)
            cell.render(turn,formatted:nil,cost:nil,above:false,below:joined,showsTime:false,streaming:false,retry:nil) { _ in }
            cell.frame = CGRect(x:0,y:200,width:390,height:80)
            cell.layoutIfNeeded()
            let copy = LiftedMessage(turn:turn,cell:cell)
            let bubble = try XCTUnwrap(copy.surface)
            bubble.layoutIfNeeded()
            let paths = bubble.layer.sublayers?.compactMap { ($0 as? CAShapeLayer)?.path } ?? []
            XCTAssertEqual(paths.count,1)
            XCTAssertEqual(paths.contains { $0.boundingBoxOfPath.maxY > bubble.bounds.maxY + 1 },expected)
            XCTAssertEqual(copy.naturalSize,cell.messageView.bounds.size)
        }
    }

    private func lift(_ text:String,height:CGFloat = 812) throws -> (UIWindow,MessageActions,LiftedMessage,TurnCell,[String]) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        let host = UIViewController()
        window.rootViewController = host
        window.frame = CGRect(x:0,y:0,width:390,height:height)
        window.isHidden = false
        let turn = LocalTurn(role:"user",content:text)
        let cell = TurnCell(style:.default,reuseIdentifier:nil)
        cell.render(turn,formatted:nil,cost:nil,above:false,below:false,showsTime:false,streaming:false,retry:nil) { _ in }
        let fit = cell.contentView.systemLayoutSizeFitting(CGSize(width:390,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel)
        cell.frame = CGRect(x:0,y:120,width:390,height:fit.height)
        host.view.addSubview(cell)
        cell.layoutIfNeeded()
        let copy = LiftedMessage(turn:turn,cell:cell)
        let names = ["Copy","Quote","Delete"]
        let items = names.map { PaletteItem($0,destructive:$0 == "Delete") {} }
        let overlay = MessageActions(turn:turn,actions:items,source:cell.messageView.convert(cell.messageView.bounds,to:host.view),react:{ _ in },content:copy)
        overlay.original = { [weak cell] in cell?.messageView }
        overlay.show(in:host)
        host.view.layoutIfNeeded()
        return (window,overlay,copy,cell,names)
    }

    func testLiftedMessageKeepsEveryWordSizeAndLineBreak() throws {
        let long = (1...60).map { "Sentence \($0) keeps its own words and breaks." }.joined(separator:" ")
        for text in ["Hey","A message long enough that it has to wrap over several lines inside its bubble, like the one in the chat.",long] {
            let (window,overlay,copy,cell,_) = try lift(text)
            defer { window.isHidden = true; window.rootViewController = nil }
            XCTAssertEqual(copy.text.text,text)
            XCTAssertTrue(copy.text.isSelectable)
            XCTAssertEqual(copy.naturalSize,cell.messageView.bounds.size)
            // The text view needs exactly the height the label had.
            let label = try XCTUnwrap(cell.messageView.subviews.compactMap { $0 as? UILabel }.first)
            let needed = copy.text.sizeThatFits(CGSize(width:copy.text.bounds.width,height:.greatestFiniteMagnitude)).height
            XCTAssertEqual(needed,label.bounds.height,accuracy:2,text.prefix(12).description)
            // Never cut or faded: the whole bubble at its own size, and a page that reaches all of it.
            XCTAssertEqual(copy.bounds.size,copy.naturalSize)
            XCTAssertNil(copy.layer.mask)
            let page = try XCTUnwrap(copy.superview as? UIScrollView)
            let menu = try XCTUnwrap(page.subviews.compactMap { $0 as? MessageCommandMenu }.first)
            XCTAssertEqual(menu.bounds.height,menu.height(for:menu.bounds.width),accuracy:0.5)
            XCTAssertEqual(page.isScrollEnabled,text == long)
            let safe = overlay.view.safeAreaLayoutGuide.layoutFrame
            page.contentOffset.y = page.contentSize.height-page.bounds.height
            XCTAssertLessThanOrEqual(menu.convert(menu.bounds,to:overlay.view).maxY,safe.maxY)
            page.contentOffset.y = 0
            XCTAssertGreaterThanOrEqual(copy.convert(copy.bounds,to:overlay.view).minY,safe.minY+ReactionBar.height)
            XCTAssertEqual(cell.messageView.alpha,0)
            overlay.detach()
            XCTAssertEqual(cell.messageView.alpha,1)
        }
    }

    func testBookmarkIsADrawnBadgeAndNotAWord() throws {
        var turn = LocalTurn(role:"assistant",content:"Keep this one")
        turn.bookmarked = true
        let cell = TurnCell(style:.default,reuseIdentifier:nil)
        cell.render(turn,formatted:nil,cost:nil,above:false,below:false,showsTime:false,streaming:false,retry:nil) { _ in }
        let mark = try XCTUnwrap(cell.bookmarkMark(turn.id))
        XCTAssertTrue(mark.accessibilityTraits.contains(.button))
        func labels(_ view:UIView) -> [String] { ((view as? UILabel)?.text.map { [$0] } ?? [])+view.subviews.flatMap(labels) }
        XCTAssertFalse(labels(cell).contains { $0.contains(L10n.string("chat.transcript.bookmarked",table:.chat)) })
        turn.bookmarked = false
        cell.render(turn,formatted:nil,cost:nil,above:false,below:false,showsTime:false,streaming:false,retry:nil) { _ in }
        XCTAssertNil(cell.bookmarkMark(turn.id))
    }

    func testAnyIconButtonAnswersAPress() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.isHidden = false
        defer { window.isHidden = true }
        for name in ["trash","plus","square.and.arrow.up","bookmark","doc.on.doc"] {
            let button = UIButton(type:.system)
            button.setImage(glyph(name),for:.normal)
            button.frame = CGRect(x:0,y:0,width:44,height:44)
            window.addSubview(button)
            button.layoutIfNeeded()
            XCTAssertEqual(button.currentImage?.iconName,name)
            IconMotion(name)?.play(on:button.imageView)
            XCTAssertEqual(button.imageView?.layer.animation(forKey:"icon") != nil,!UIAccessibility.isReduceMotionEnabled,name)
        }
        XCTAssertEqual(IconMotion("square.and.arrow.up"),.lift)
        XCTAssertEqual(IconMotion("arrow.triangle.2.circlepath"),.turn)
        XCTAssertNil(IconMotion("xmark"))
        XCTAssertNil(IconMotion("bookmark.slash"))
    }

    func testCommandHighlightGlidesAndReleasesOutside() {
        var ran: [String] = []
        let items = ["Copy","Quote","Bookmark"].map { name in PaletteItem(name) { ran.append(name) } }
        let menu = MessageCommandMenu(items) { $0.perform() }
        let height = menu.height(for:260)
        menu.place(CGRect(x:0,y:0,width:260,height:height),leading:true)
        let step = (height-12)/3
        menu.scrub(CGPoint(x:100,y:6+step/2))
        XCTAssertEqual(menu.highlighted,0)
        menu.scrub(CGPoint(x:100,y:6+step*2.5))
        XCTAssertEqual(menu.highlighted,2)
        menu.scrub(CGPoint(x:100,y:height+40))
        XCTAssertNil(menu.highlighted)
        XCTAssertFalse(menu.finish(at:CGPoint(x:100,y:height+40)))
        XCTAssertEqual(ran,[])
        menu.scrub(CGPoint(x:100,y:6+step*1.5))
        XCTAssertTrue(menu.finish(at:CGPoint(x:100,y:6+step*1.5)))
        XCTAssertEqual(ran,["Quote"])
    }

    func testReactionArcRisesBeforeItLands() {
        for end in [CGPoint(x:60,y:400),CGPoint(x:203,y:400),CGPoint(x:340,y:160)] {
            let start = CGPoint(x:200,y:300)
            let path = ReactionFlight.arc(from:start,to:end)
            XCTAssertEqual(path.count,10)
            XCTAssertEqual(path[0].x,start.x,accuracy:0.5); XCTAssertEqual(path[0].y,start.y,accuracy:0.5)
            XCTAssertEqual(path[9].x,end.x,accuracy:0.5); XCTAssertEqual(path[9].y,end.y,accuracy:0.5)
            XCTAssertLessThan(path.map(\.y).min()!,start.y)
            XCTAssertTrue(path.allSatisfy { $0.y.isFinite })
        }
    }

    func testDotReactsOnlyWhenTheMomentAsksForIt() throws {
        func talk(_ texts:[String],reacted:[Int:String] = [:]) -> [LocalTurn] {
            texts.enumerated().flatMap { i,text -> [LocalTurn] in
                var mine = LocalTurn(role:"user",content:text)
                mine.dotReaction = reacted[i]
                return i == texts.count-1 ? [mine] : [mine,LocalTurn(role:"assistant",content:"ok")]
            }
        }
        for (text,emoji) in [("hahaha that cat video","😂"),("哈哈哈笑死我了","😂"),("I got the job!!","🔥"),("我考上了！","🔥"),
                             ("My grandmother passed away last night","❤️"),("thank you so much for staying up with me","❤️"),
                             ("no way! she actually said yes","😮"),("Exactly. That is the whole problem","👍")] {
            XCTAssertEqual(DotReaction.consider(talk([text])),.react(emoji),text)
        }
        for text in ["What time is it in Tokyo?","ok","Translate: I love you","Write a joke that makes people say haha","The meeting is at three","幫我寫一封信說我考上了"] {
            XCTAssertEqual(DotReaction.consider(talk([text])),.none,text)
        }
        // A run of funny messages gets one reaction, not four.
        XCTAssertEqual(DotReaction.consider(talk(["haha","lol ok","hahaha stop"],reacted:[0:"😂"])),.none)
        XCTAssertEqual(DotReaction.consider(talk(["haha","a","b","c","d","e","hahaha stop"],reacted:[0:"😂"])),.react("😂"))
        XCTAssertNil(DotReaction.parse("NONE"))
        XCTAssertNil(DotReaction.parse("👎"))
        XCTAssertNil(DotReaction.parse("I would pick 😂 or ❤️ here"))
        XCTAssertEqual(DotReaction.parse(" 🔥\n"),"🔥")
        // Dot's reaction survives sync next to the person's own.
        var turn = LocalTurn(role:"user",content:"We won")
        turn.dotReaction = "🔥"
        turn.toggleReaction("👍")
        let copy = try XCTUnwrap(LocalThread.imported(LocalThread(title:"t",turns:[turn]).wire()).turns.first)
        XCTAssertEqual(copy.dotReaction,"🔥")
        XCTAssertEqual(copy.reaction,"👍")
    }

    func testMessageReactionRoundTripAndRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try ChatArchive(user:"reactions",base:root)
        var turn = LocalTurn(role:"assistant",content:"An answer")
        let legacy = try JSONEncoder().encode(turn)
        XCTAssertNil(try JSONDecoder().decode(LocalTurn.self,from:legacy).reaction)
        turn.toggleReaction("❤️")
        XCTAssertEqual(turn.reaction,"❤️")
        turn.toggleReaction("👍")
        turn.toggleReaction("invalid")
        XCTAssertEqual(turn.reaction,"👍")
        try store.store(LocalThread(title:"Notes",turns:[turn]))
        let saved = try XCTUnwrap(try ChatArchive(user:"reactions",base:root).threads.first)
        var imported = try LocalThread.imported(saved.wire())
        XCTAssertEqual(imported.turns.first?.reaction,"👍")
        imported.turns[0].toggleReaction("👍")
        XCTAssertNil(try LocalThread.imported(imported.wire()).turns.first?.reaction)
    }

    func testDeleteImportedMessageDoesNotResurfaceInVault() throws {
        let target = LocalTurn(role:"user",content:"Private entry",bookmarked:true)
        let next = LocalTurn(role:"assistant",content:"Other")
        var imported = try LocalThread.imported(LocalThread(title:"Thread",turns:[target,next]).wire())
        try imported.removeMessage(target.id)
        XCTAssertEqual(imported.turns.map(\.id),[next.id])
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(imported.wire()["bookmarks"] as? [String]),as:UTF8.self).contains(target.id.uuidString.lowercased()))
        XCTAssertFalse(String(decoding:try XCTUnwrap(imported.original),as:UTF8.self).contains("Private entry"))
        XCTAssertThrowsError(try imported.removeMessage(target.id))
    }
}

extension WorkspaceTests {
    func testSettingsUseOneBackButtonAndReturnOneLevelAtATime() async throws {
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode","inferencePolicy"]
        let saved = keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,saved) { defaults.set(value,forKey:key) } }
        defaults.set(false,forKey:keys[0])
        defaults.set(IntelligencePolicy.cloudOnly.rawValue,forKey:keys[1])
        let workspace = NativeWorkspace(api: fixture())
        workspace.open(.settings)
        await workspace.requestTask?.value
        func visit(_ title: String) async throws {
            let action = try XCTUnwrap(workspace.rows.first { $0.title == L10n.string(title, table: .common) }?.action)
            action()
            await workspace.requestTask?.value
            XCTAssertEqual(workspace.settingsPage, title)
            XCTAssertTrue(workspace.actions.arrangedSubviews.isEmpty)
        }
        try await visit("Account")
        try await visit("Preferences")
        workspace.navigateBack()
        await workspace.requestTask?.value
        XCTAssertEqual(workspace.settingsPage, "Account")
        workspace.navigateBack()
        XCTAssertEqual(workspace.settingsPage, "Settings")
        try await visit("General")
        let initialHaptics = DisplayOptions.haptics
        defer { DisplayOptions.haptics = initialHaptics }
        try XCTUnwrap(workspace.rows.first { $0.title == L10n.string("Haptic feedback", table: .common) }?.action)()
        XCTAssertNotEqual(DisplayOptions.haptics, initialHaptics)
        workspace.navigateBack()
        XCTAssertEqual(workspace.settingsPage, "Settings")
        try await visit("General")
        workspace.open(.files)
        await workspace.requestTask?.value
        XCTAssertTrue(workspace.settingsStack.isEmpty)
        XCTAssertEqual(workspace.header.arrangedSubviews.first?.accessibilityLabel,L10n.string("accessibility.workspace_tests.back", table: .accessibility))
        XCTAssertEqual((workspace.header.arrangedSubviews[2] as? UIControl)?.isEnabled,false)
        XCTAssertEqual(workspace.header.arrangedSubviews[2].alpha,0)
    }
}

final class FoldLayoutTests:XCTestCase {
    func testDivisionOverridesGenericWindowWidth() {
        let viewport = CGSize(width:860,height:680)
        for (divider,mode):(CGRect?,FoldLayout) in [
            (nil,.spread),(.init(x:420,y:0,width:20,height:680),.book),
            (.init(x:0,y:330,width:860,height:20),.desk)] {
            XCTAssertEqual(FoldLayout.resolve(usable:viewport,division:divider,compact:false,minimumColumn:320),mode)
        }
        XCTAssertEqual(FoldLayout.resolve(usable:viewport,division:nil,compact:true,minimumColumn:320),.phone)
        XCTAssertEqual(FoldLayout.resolve(usable:viewport,division:nil,compact:false,minimumColumn:450),.phone)
    }
}

@MainActor final class PrivateSessionTests:XCTestCase {
    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        let original = defaults.string(forKey:"inferencePolicy")
        defaults.set("automatic",forKey:"inferencePolicy")
        addTeardownBlock { UserDefaults.standard.set(original,forKey:"inferencePolicy") }
    }
    func testPrivateTurnsAndFilesNeverEnterDiskOrHistory() throws {
        let vault = ChatArchive.temporary()
        let file = DraftFile(name:"sample.txt",mime:"text/plain",bytes:Data("memo".utf8))
        let first = try vault.appending("private",files:[file],to:nil)
        let second = try vault.appending("again",files:[],to:first)
        try vault.saveDraft("sensitive",for:second.id)
        XCTAssertTrue(vault.threads.isEmpty)
        XCTAssertTrue(try vault.latestThreads().isEmpty)
        XCTAssertEqual(second.turns.map(\.content),["private","again"])
        XCTAssertEqual(try vault.draft(for:second.id),"")
        XCTAssertFalse(FileManager.default.fileExists(atPath:vault.folder.path))
        XCTAssertEqual(try vault.data(for:first.turns[0].files[0]),file.bytes)
    }

    func testPrivateConversationCleanupAfterStream() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let vc = NativeWorkspace(api:ChatAPI(session:URLSession(configuration:config),host:URL(string:"https://fixture.invalid")!))
        vc.temporary = true
        vc.open(.newChat)
        await vc.requestTask?.value
        XCTAssertTrue(vc.composing)
        for text in ["First private question","Next question"] {
            vc.dock.textView.text = text
            vc.sendOrStop()
            await vc.streamTask?.value
        }
        XCTAssertEqual(vc.thread?.turns.map(\.content),["First private question","Hello","Next question","Hello"])
        XCTAssertEqual(vc.links.count,0)
        vc.dock.textView.text = "Do not save"
        vc.leave()
        XCTAssertNil(vc.thread)
        XCTAssertNil(vc.archive)
        XCTAssertTrue(vc.dock.textView.text.isEmpty)
    }

    func testParentExitDiscardsNestedPrivateChat() {
        let host = NativeWorkspace()
        let child = NativeWorkspace()
        child.temporary = true
        host.loadViewIfNeeded()
        host.addChild(child)
        host.view.addSubview(child.view)
        child.didMove(toParent:host)
        child.archive = .temporary()
        child.dock.textView.text = "Unsent"
        child.draftFiles = [DraftFile(name:"draft.txt",mime:"text/plain",bytes:Data([42]))]
        var restored = 0
        child.restoreHost = { restored += 1 }
        host.finishSession()
        host.finishSession()
        XCTAssertNil(child.parent)
        XCTAssertNil(child.archive)
        XCTAssertTrue(child.draftFiles.isEmpty)
        XCTAssertTrue(child.dock.textView.text.isEmpty)
        XCTAssertEqual(restored,1)
    }

    func testAdaptiveInsetsUseAvailableSpace() {
        XCTAssertEqual(WorkspaceSpacing(width:390,adaptive:false).composer,12)
        XCTAssertGreaterThan(WorkspaceSpacing(width:720,adaptive:true).composer,12)
        XCTAssertGreaterThan(WorkspaceSpacing(width:900,adaptive:true).grid,WorkspaceSpacing(width:480,adaptive:true).grid)
    }
}

final class TactileTests:XCTestCase {
    func testGatesAndPriorities() {
        var gate = HapticGate()
        XCTAssertTrue(gate.accept(.tab,now:5))
        XCTAssertFalse(gate.accept(.tab,now:5.012))
        XCTAssertFalse(gate.accept(.detent,now:5.024))
        XCTAssertTrue(gate.accept(.warning,now:5.032))
        XCTAssertFalse(gate.accept(.tab,now:5.110))
        XCTAssertTrue(gate.accept(.tab,now:5.5))
        XCTAssertFalse(gate.accept(.tab,now:7,recording:true))
        XCTAssertFalse(gate.accept(.success,now:7,enabled:false))
        XCTAssertTrue(gate.accept(.voiceStop,now:7.2))
    }
    func testMovementModulatesBothControlsWithinHardwareRange() {
        let slow = TactileDynamics(velocity:100,distance:16,acceleration:0)
        let fast = TactileDynamics(velocity:-960,distance:48,acceleration:760)
        XCTAssertGreaterThan(fast.gain,slow.gain)
        XCTAssertGreaterThan(fast.sharpness,slow.sharpness)
        XCTAssertLessThanOrEqual(TactileDynamics(velocity:1e12,distance:900,acceleration:1e8).gain,1)
    }
    func testPatternsHaveFiniteDurationAndDifferentSignatures() throws {
        for event in TactileEvent.allCases {
            let pattern = try TactilePattern.make(event)
            XCTAssertGreaterThanOrEqual(pattern.duration,0)
            XCTAssertLessThan(pattern.duration,0.5)
        }
        let lengths = try [TactileEvent.thinking,.ultra,.pro,.temporaryIn,.temporaryOut].map { try TactilePattern.make($0).duration }
        XCTAssertEqual(Set(lengths).count,5)
    }
}

extension WorkspaceTests {
    func testCommandPluginsPrioritizeExactTermsAndKeepFileResults() throws {
        let all = CommandSuggestion.matches("",files:["search.pdf"],plugins:true)
        XCTAssertEqual(all.prefix(4).compactMap(\.plugin),[.image,.research,.search,.study])
        XCTAssertEqual(all.filter { $0.id == "browse" }.count,1)
        let search = CommandSuggestion.matches("SEARCH",files:["search.pdf"],plugins:true)
        XCTAssertEqual(search.first?.plugin,.search)
        XCTAssertTrue(search.contains { $0.title == "search.pdf" })
        XCTAssertTrue(CommandSuggestion.matches("",files:[]).allSatisfy { $0.plugin == nil && $0.id != "browse" })
    }

    func testCommandPluginPreservesSurroundingDraftAndDoesNotAttach() throws {
        let input = GlassInput()
        var opened:[String] = []
        input.onPlugin = { opened.append($0) }
        input.onCommandFile = { _ in XCTFail("A plug-in is not an attachment") }
        input.textView.text = "🦋 @photo next"
        input.textView.selectedRange = NSRange(location:"🦋 @".utf16.count,length:0)
        let image = try XCTUnwrap(CommandSuggestion.matches("",files:[],plugins:true).first)
        input.chooseCommand(image)
        XCTAssertEqual(input.textView.text,"🦋  next")
        XCTAssertEqual(opened,["image"])
        input.chooseCommand(image)
        XCTAssertEqual(opened,["image"])
    }
}

extension WorkspaceTests {
    func testReplyLinePadding() throws {
        let source = "\r\n  \n\t first\n\n   second\n"
        for role in ["user","assistant"] {
            for rich in [false,true] {
                let cell = TurnCell(style:.default,reuseIdentifier:nil)
                let turn = LocalTurn(role:role,content:source)
                cell.render(turn, formatted:rich ? NSAttributedString(string:source) : nil, cost:nil, above:false, below:false, showsTime:false, streaming:false, retry:nil, onFile:{ _ in })
                let text = try XCTUnwrap(cell.messageView.subviews.compactMap { $0 as? UILabel }.first)
                XCTAssertEqual(text.text,role == "assistant" ? "\t first\n\n   second\n" : source)
                XCTAssertEqual(turn.content,source)
            }
        }
    }
}

extension WorkspaceTests {
    func testTranscriptThumbnailIsBoundedAndScopedToItsArchive() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let image = UIGraphicsImageRenderer(size:CGSize(width:180,height:90)).pngData { canvas in
            UIColor.red.setFill()
            canvas.fill(CGRect(x:0,y:0,width:180,height:90))
        }
        let archive = try ChatArchive(user:"A",base:root)
        let file = try archive.attach(DraftFile(name:"shape.png",mime:"image/png",bytes:image))
        let local = await archive.attachments.thumbnail(file,pixels:48)
        XCTAssertEqual(local?.width,48)
        XCTAssertEqual(local?.height,24)
        let other = try ChatArchive(user:"B",base:root)
        let missing = await other.attachments.thumbnail(file,pixels:48)
        XCTAssertNil(missing)
        // Even when a matching file exists on disk a temporary chat can
        // only see the attachments held in its in-memory snapshot.
        let temporary = ChatAttachments(owner:"A",folder:archive.folder,memory:[:])
        let noFallback = await temporary.thumbnail(file,pixels:48)
        XCTAssertNil(noFallback)
    }
}

final class ResearchReadingTests:XCTestCase {
    func testSourcePreviewSeparatesBibliographyFromAbstract() {
        let sample=SourcePreview(title:"Looking up",snippet:"Society · 2026 · Looking up Abstract This paper explores the sky.")
        XCTAssertEqual(sample.metadata,"Society · 2026")
        XCTAssertEqual(sample.body,"This paper explores the sky.")
        XCTAssertEqual(SourcePreview(title:"Rain",snippet:"Rain falls in spring.").body,"Rain falls in spring.")
        XCTAssertEqual(SourcePreview(title:"Sky",snippet:"Sky").body,"")
    }
    func testSourcePreviewDropsNavigationAndDoesNotCutWords() {
        let sample=SourcePreview(title:"Telescope",snippet:"Jump to navigation   "+String(repeating:"telescope ",count:50))
        XCTAssertEqual(sample.body.split(separator:" ").count,50)
        XCTAssertTrue(sample.body.hasSuffix("telescope"))
        XCTAssertTrue(sample.body.hasPrefix("telescope"))
    }
}

final class LaunchExperienceTests: XCTestCase {
    @MainActor func testNoLaunchArtworkOrOnboardingBackdropInBundle() {
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey:"UILaunchStoryboardName"))
        let launch = Bundle.main.object(forInfoDictionaryKey:"UILaunchScreen") as? [String:Any]
        XCTAssertNotNil(launch)
        XCTAssertNil(launch?["UIImageName"])
        XCTAssertNil(Bundle.main.url(forResource:"Twilight",withExtension:"jpg"))
        XCTAssertNil(UIImage(named:"Dawn"))
    }
    func testManagedPreflightCannotUseLegacyOrMissingResponse() throws {
        let managed = ManagedAccess(config:["VeloxityManagedKey":String(repeating:"03",count:32)])
        XCTAssertFalse(managed.permits(nil))
        XCTAssertFalse(managed.permits(.init(supported:true,deviceAllowed:nil)))
        XCTAssertFalse(managed.permits(.init(supported:true,deviceAllowed:false)))
        XCTAssertTrue(managed.permits(.init(supported:false,deviceAllowed:true)))
        XCTAssertTrue(ManagedAccess.unmanaged.permits(nil))
        XCTAssertFalse(ManagedAccess.invalid.permits(.init(supported:true,deviceAllowed:true)))
        XCTAssertThrowsError(try JSONDecoder().decode(ServiceRegion.Decision.self,from:Data(#"{"supported":true,"deviceAllowed":1}"#.utf8)))
    }
    func testManagedEnrollmentOnlyTravelsToFirstPartyAPI() throws {
        let defaults = UserDefaults.standard
        let key = "com.apple.configuration.managed"
        let keys = [key,"inferencePolicy","independentLocalMode"]
        let previous = keys.map { defaults.object(forKey:$0) }
        defer { for (name,value) in zip(keys,previous) { defaults.set(value,forKey:name) } }
        defaults.set(false,forKey:"independentLocalMode")
        defaults.set("cloudOnly",forKey:"inferencePolicy")
        let sample = String(repeating:"da",count:32)
        defaults.set(["VeloxityManagedKey":sample],forKey:key)
        let header = "X-Veloxity-Managed-Key"
        let req = try ChatAPI().request("region/availability")
        XCTAssertTrue(req.value(forHTTPHeaderField:header) == sample)
        for host in ["https://api.veloxity.si.example.org","http://api.veloxity.si","https://chat.veloxity.si:9443"] {
            XCTAssertThrowsError(try ChatAPI(host:URL(string:host)!).request("region/availability"))
        }
        for invalid in ["",sample.uppercased(),sample+"\n",String(sample.dropLast())] {
            defaults.set(["VeloxityManagedKey":invalid],forKey:key)
            XCTAssertThrowsError(try ChatAPI().request("region/availability"))
        }
        defaults.set(["OtherKey":true],forKey:key)
        XCTAssertNil(try ChatAPI().request("region/availability").value(forHTTPHeaderField:header))
    }
    @MainActor func testToolArtworkIsDistinctAndDoesNotAdoptButtonTint() throws {
        let images = ToolArtwork.allCases.map { $0.image() }
        XCTAssertEqual(images.count, 12)
        XCTAssertTrue(images.allSatisfy { $0.renderingMode == .alwaysOriginal })
        XCTAssertEqual(Set(try images.map { try XCTUnwrap($0.pngData()) }).count, images.count)
    }
    func testStorefrontSignOutRequiresFreshDecision() {
        XCTAssertTrue(ServiceRegion.storeBlocked(store:"CHN", server:true, previous:false))
        XCTAssertTrue(ServiceRegion.storeBlocked(store:nil, server:nil, previous:true))
        XCTAssertFalse(ServiceRegion.storeBlocked(store:nil, server:true, previous:true))
        XCTAssertFalse(ServiceRegion.storeBlocked(store:"SGP", server:true, previous:true))
    }
    func testAvailabilityAndExplicitServerRefusal() {
        XCTAssertFalse(ServiceRegion.allowed(store:"CHN", region:"US", server:true))
        XCTAssertFalse(ServiceRegion.allowed(store:nil, region:"CN", server:true))
        XCTAssertFalse(ServiceRegion.allowed(store:"SGP", region:"TW", server:false))
        XCTAssertFalse(ServiceRegion.allowed(store:"SGP", region:"CN", server:true))
        XCTAssertTrue(ServiceRegion.allowed(store:nil, region:"TW", server:nil))
    }
}

@MainActor final class ConnectionAuthorizationTests: XCTestCase {
    let state = String(repeating:"x",count:43)

    func testWebDirectoryHasSevenBundledBrandsAndPublicURLs() {
        XCTAssertEqual(Connection.allCases.count,7)
        for service in Connection.allCases {
            XCTAssertNotNil(service.logo,service.title)
            XCTAssertEqual(service.website.scheme,"https")
            XCTAssertNil(service.website.user)
            XCTAssertNil(service.website.password)
            XCTAssertNil(service.website.query)
        }
    }

    func testGrantRequiresMatchingServiceStateAndFixedRedirect() {
        let address = "https://github.com/login/oauth/authorize?state=" + state +
            "&code_challenge_method=S256&response_type=code&redirect_uri=https%3A%2F%2Fchat.veloxity.si%2Fapi%2Fconnector-return"
        let url = URL(string:address)!
        XCTAssertTrue(Connection.github.accepts(url,state:state))
        XCTAssertFalse(Connection.gmail.accepts(url,state:state))
        XCTAssertFalse(Connection.github.accepts(url,state:"wrong"))
        XCTAssertFalse(Connection.github.accepts(URL(string:address + "&state=" + state)!,state:state))
        XCTAssertFalse(Connection.github.accepts(URL(string:address + "&redirect_uri=https://example.org")!,state:state))
        XCTAssertFalse(Connection.github.accepts(URL(string:address.replacingOccurrences(of:"github.com",with:"github.com.example.org"))!,state:state))
    }

    func testCallbackIgnoresForeignOrAmbiguousCredentials() {
        let base = "si.veloxity.chat.auth://connector?state=" + state + "&code=a%2Bb%2Fc"
        XCTAssertEqual(Connection.code(URL(string:base)!,state:state),"a+b/c")
        XCTAssertNil(Connection.code(URL(string:base)!,state:"mismatch"))
        for malformed in [base + "&code=other",base + "#info",base.replacingOccurrences(of:"connector",with:"signin"),
                          base.replacingOccurrences(of:"code=",with:"access_token=")] {
            XCTAssertNil(Connection.code(URL(string:malformed)!,state:state))
        }
    }
}

@MainActor final class HealthIntegrationTests:XCTestCase {
    func testLogTimestampUsesTheDayBeingEdited() throws {
        let calendar = Calendar.current
        let now = Date()
        let yesterday = try XCTUnwrap(calendar.date(byAdding:.day,value:-1,to:now))
        let model = CalendarViewModel()
        model.selectedDate = yesterday
        XCTAssertTrue(calendar.isDate(model.logTimestamp(now:now),inSameDayAs:yesterday))
        model.selectedDate = now
        XCTAssertEqual(model.logTimestamp(now:now),now)
    }

    func testMealTimeKeepsTheSelectedDayAndResetsWithTheDraft() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        let selected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31)))
        let model = CalendarViewModel()
        model.selectedDate = selected
        model.beginLog(with: nil)
        model.draftTime = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 23, minute: 58)))
        let saved = model.logTimestamp(calendar: calendar)
        XCTAssertTrue(calendar.isDate(selected, inSameDayAs: saved))
        XCTAssertEqual(calendar.component(.hour, from: saved), 23)
        XCTAssertEqual(calendar.component(.minute, from: saved), 58)
        model.resetDraft()
        XCTAssertNil(model.draftTime)
        XCTAssertEqual(model.logTimestamp(now: selected, calendar: calendar), selected)
    }

    func testWeekIncludesTodaysSipWithoutFabricatingAMeal() throws {
        let calendar = Calendar.current
        let now = Date.now
        let sip = WaterSip(id: UUID(), milliliters: 250, timestamp: now)
        let other = WaterSip(id: UUID(), milliliters: 500, timestamp: now.addingTimeInterval(60))
        let days = JournalDay.week(entries: [], sips: [sip, other], now: now, calendar: calendar)
        XCTAssertEqual(days.count, 7)
        let today = try XCTUnwrap(days.last)
        XCTAssertTrue(calendar.isDate(today.id, inSameDayAs: now))
        XCTAssertEqual(today.water, 250)
        XCTAssertEqual(today.meals, 0)
        XCTAssertEqual(days.dropLast().map(\.water), Array(repeating: 0, count: 6))
    }

    func testDailyEnergyAndMealBreakdownAgreeAcrossMidnight() throws {
        let today = Date()
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding:.day,value:-1,to:today))
        var nutrition = NutritionAnalysis.empty
        nutrition.calories = 310
        nutrition.proteinGrams = 19
        let entries = [yesterday,today,today].map { MealEntry(timestamp:$0,analysis:nutrition) }
        let series = NutritionSeries.buckets(entries:entries,span:.day,now:today)
        XCTAssertEqual(series.suffix(2).map(\.value),[310,620])
        let daily = CalendarViewModel().dayTotals(from:entries,on:today)
        XCTAssertEqual(daily.calories,620)
        XCTAssertEqual(daily.protein,38)
    }
}

extension HealthIntegrationTests {
    func testOfflineEstimatorAvoidsInventingAnUnrecognizedDish() async {
        let profile = HealthProfileSnapshot(profile:HealthProfile())
        let unknown = await FoundationModelsService.shared.heuristicAnalysis(.init(visionLabels:[],mealType:.lunch,profile:profile,manualDescription:"Family recipe"))
        XCTAssertEqual(unknown.foodDescription,"Family recipe")
        XCTAssertEqual(unknown.calories,0)
        XCTAssertTrue(unknown.majorNutrients.isEmpty)
        let meal = await FoundationModelsService.shared.heuristicAnalysis(.init(visionLabels:[],mealType:.lunch,profile:profile,manualDescription:"Pizza"))
        XCTAssertGreaterThan(meal.calories,0)
    }
    func testCorrectedValuesSurviveTheMealConversion() {
        var corrected = NutritionAnalysis.empty
        corrected.hasUserEdits = true
        corrected.calories = 180
        let entry = MealEntry(analysis:corrected)
        XCTAssertTrue(entry.analysis.hasUserEdits)
        entry.apply(analysis:.empty)
        XCTAssertFalse(entry.analysis.hasUserEdits)
    }
}

extension HealthIntegrationTests {
    func testNewMealNeverInheritsAPendingPhotoAnalysis() {
        let model = CalendarViewModel()
        model.beginLog(with:Data([1]))
        model.isAnalyzing = true
        model.beginLog(with:nil)
        XCTAssertFalse(model.isAnalyzing)
        XCTAssertNil(model.draftPhotoData)
        XCTAssertNil(model.draftAnalysis)
    }
}

extension HealthIntegrationTests {
    func testJournalKeepsSettingsOutOfDailyNavigation() {
        XCTAssertEqual(OxygenTab.allCases, [.today, .water, .meals, .places])
    }

    func testMealWeekTracksSelectedDayAcrossYearBoundary() throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.firstWeekday = 2
        let selected = try XCTUnwrap(calendar.date(from:DateComponents(year:2027,month:1,day:1)))
        let days = CalendarViewModel.week(containing:selected, calendar:calendar)
        XCTAssertEqual(days.map { calendar.component(.day,from:$0) }, [28,29,30,31,1,2,3])
    }
}

final class MessageMarkdownTests: XCTestCase {
    func testWatchPreviewPreservesVisibleLineBreakAndBoldRoles() {
        let preview = MessageMarkdown.render("**Role:** Pebble\n**Task:** Review")
        XCTAssertEqual(String(preview.characters), "Role: Pebble\nTask: Review")
        let labels = preview.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        XCTAssertEqual(labels.map { String(preview[$0.range].characters) }, ["Role:", "Task:"])
    }

    func testMarkdownStructureCodeAndNestedBulletOrder() {
        let text = MessageMarkdown.render("# 食譜\n\n- 蛋\n  - *牛奶*\n- `a*b`\n\n1. First\n2. Second\n\n```swift\n**literal**\n```")
        let content = String(text.characters)
        XCTAssertTrue(content.hasPrefix("食譜\n"),content)
        XCTAssertTrue(content.contains("• 蛋\n  • 牛奶\n• a*b"),content)
        XCTAssertTrue(content.contains("1. First\n2. Second"),content)
        XCTAssertTrue(content.contains("**literal**"),content)
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
    }

    func testOnlyPublicWebLinkSchemesReachRenderedMessages() {
        let rich = MessageMarkdown.render("[safe](https://swift.org) [bad](javascript:alert) [local](file:///tmp/file) ![image](https://example.com/foo.jpg)")
        XCTAssertEqual(rich.runs.compactMap(\.link).map(\.absoluteString), ["https://swift.org"])
        XCTAssertEqual(String(rich.characters), "safe bad local image")
        XCTAssertTrue(rich.runs.allSatisfy { $0.imageURL == nil })
    }

    func testCacheAndPlainTextPreserveWhitespace() {
        let text = "  中文 👩🏻‍💻\n\n   end\n"
        XCTAssertEqual(String(MessageMarkdown.render(text).characters),text)
        MessageMarkdown.clearCache()
        XCTAssertEqual(String(MessageMarkdown.render(text).characters),text)
        XCTAssertEqual(String(MessageMarkdown.render("**abc").characters), "**abc")
        XCTAssertEqual(String(MessageMarkdown.render("**abc**").characters), "abc")
    }
}

extension MessageMarkdownTests {
    @MainActor func testChatAndDotShareFormattingAndRespectPreferences() throws {
        let source = "**Role:** Pebble\n**Task:** Review"
        for bot in [false, true] {
            let workspace = NativeWorkspace()
            workspace.botMode = bot
            workspace.loadViewIfNeeded()
            workspace.archive = .temporary()
            workspace.thread = LocalThread(title: "Review", turns: [
                LocalTurn(role: "user", content: source),
                LocalTurn(role: "assistant", content: source)
            ], bot: bot)
            workspace.showChat()
            func body(_ row: Int) throws -> NSAttributedString {
                let cell = try XCTUnwrap(workspace.tableView(workspace.table, cellForRowAt: IndexPath(row: row, section: 0)) as? TurnCell)
                if !bot && row == 1 {
                    let text = try XCTUnwrap(cell.messageView as? UITextView)
                    XCTAssertTrue(text.isSelectable)
                    XCTAssertFalse(text.isEditable)
                    return text.attributedText
                }
                return try XCTUnwrap(cell.messageView.subviews.compactMap { ($0 as? UILabel)?.attributedText }.first)
            }
            XCTAssertEqual(try body(0).string, source)
            let answer = try body(1)
            XCTAssertEqual(answer.string, "Role: Pebble\nTask: Review")
            let font = try XCTUnwrap(answer.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
            workspace.archive?.cachedPreferences = ["markdown": false]
            XCTAssertEqual(try body(1).string, source)
            XCTAssertEqual(workspace.thread?.turns.last?.content, source)
        }
    }

    @MainActor func testFontCacheRespectsSizeAndEmojiOffsets() throws {
        let source = "👩🏻‍💻 **資料**"
        for size: CGFloat in [15, 25] {
            let displayed = MessageMarkdown.attributed(source, font: .systemFont(ofSize: size), ink: .label)
            let index = (displayed.string as NSString).range(of: "資料").location
            let font = try XCTUnwrap(displayed.attribute(.font, at: index, effectiveRange: nil) as? UIFont)
            XCTAssertEqual(font.pointSize, size)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        }
    }
}

@MainActor final class ConversationSwipeTests:XCTestCase {
    func testConversationSummaryIgnoresBlankLinesAndMarkup() {
        let item = LocalThread(title:"113",turns:[LocalTurn(role:"assistant",content:"\n\n**Read**\r\nnext")])
        let cell = ConversationCell(style:.default,reuseIdentifier:nil)
        cell.show(item)
        func labels(_ view:UIView)->[String] {
            [ (view as? UILabel)?.text ].compactMap { $0 } + view.subviews.flatMap(labels)
        }
        XCTAssertTrue(labels(cell).contains("Read next"))
    }
    func testRightAndLeftSwipesKeepTheOriginalFolderAndMessage() throws {
        let base = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        let archive = try ChatArchive(user:"swipes",base:base)
        let item = try archive.appending("Read later",files:[],to:nil)
        let room = NativeWorkspace()
        room.loadViewIfNeeded()
        room.destination = .history
        room.archive = archive
        room.showHistory()
        let path = IndexPath(row:0,section:0)
        let lead = try XCTUnwrap(room.tableView(room.table,leadingSwipeActionsConfigurationForRowAt:path))
        let trail = try XCTUnwrap(room.tableView(room.table,trailingSwipeActionsConfigurationForRowAt:path))
        XCTAssertTrue(lead.performsFirstActionWithFullSwipe)
        XCTAssertEqual(lead.actions.first?.title,L10n.string("Archive", table: .common))
        XCTAssertEqual(trail.actions.first?.title,L10n.string("Move to Trash", table: .common))
        try room.moveConversation(item.id, to:.archive)
        XCTAssertTrue(room.rows.isEmpty)
        room.showingArchived = true
        room.showHistory()
        XCTAssertEqual(room.rows.count,1)
        try room.moveConversation(item.id, to:.trash)
        let saved = try XCTUnwrap(archive.latestThreads().first)
        XCTAssertNotNil(saved.deleted)
        XCTAssertEqual(saved.archived,true)
        room.undoConversationMove()
        let restored = try XCTUnwrap(archive.latestThreads().first)
        XCTAssertNil(restored.deleted)
        XCTAssertEqual(restored.archived,true)
        XCTAssertEqual(restored.turns.first?.content,"Read later")
        XCTAssertEqual(room.rows.count,1)
    }

    func testSwipeRejectsLockedStaleAndNonHistoryRows() throws {
        let base = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        let archive = try ChatArchive(user:"swipes",base:base)
        let item = try archive.appending("Keep me",files:[],to:nil)
        let room = NativeWorkspace()
        room.loadViewIfNeeded()
        room.destination = .rail
        room.archive = archive
        room.showHistory()
        let other = try ChatArchive(user:"swipes",base:base)
        var changed = item
        changed.locked = true
        changed.updated = item.updated.addingTimeInterval(1)
        try other.store(changed)
        XCTAssertThrowsError(try room.moveConversation(item.id,to:.trash))
        room.archive = other
        room.showHistory()
        XCTAssertTrue(room.rows.isEmpty)
        XCTAssertThrowsError(try room.moveConversation(item.id,to:.trash))
        XCTAssertNil(try archive.latestThreads().first?.deleted)
        room.destination = .settings
        XCTAssertNil(room.tableView(room.table,leadingSwipeActionsConfigurationForRowAt:IndexPath(row:0,section:0)))
    }
}

@MainActor final class ToolPresentationTests:XCTestCase {
    func testRoomTitleIsAvailableBeforeNetworkResponse() {
        for (target, name) in [(WorkspaceDestination.agents,"Subagents"),(.history,"Conversations")] {
            let room = NativeWorkspace()
            room.open(target)
            XCTAssertEqual(room.heading.text,L10n.string(name, table: .common))
            room.finishSession()
        }
    }

    func testPaletteDoesNotBlurEntireScene() {
        let palette = ActionPalette("File options")
        palette.loadViewIfNeeded()
        palette.view.frame = CGRect(x:0,y:0,width:420,height:912)
        palette.view.layoutIfNeeded()
        let overlays = palette.view.subviews.compactMap { $0 as? UIVisualEffectView }
        XCTAssertFalse(overlays.contains { $0.effect != nil && $0.bounds.size == palette.view.bounds.size })
    }
}

extension TactileTests {
    func testLabCurvesAreDistinctBoundedAndMatchPlaybackLength() throws {
        var shapes: [[CGPoint]] = []
        for event in TactileEvent.allCases {
            for tuning in [HapticTuning(), HapticTuning(intensity: 1.5, sharpness: -0.5, duration: 1.5, attack: 2, decay: 0.5, curvature: 2.5)] {
                let samples = TactilePattern.samples(event, tuning: tuning)
                let sharpness = TactilePattern.sharpnessSamples(event, tuning: tuning)
                XCTAssertEqual(samples.map(\.x), sharpness.map(\.x))
                XCTAssertTrue(sharpness.allSatisfy { (0...1).contains($0.y) })
                XCTAssertEqual(samples.first?.x, 0)
                XCTAssertEqual(samples.last?.x, 1)
                XCTAssertEqual(samples.last?.y, 0)
                XCTAssertTrue(samples.allSatisfy { (0...1).contains($0.y) })
                XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { $0.x < $1.x })
                let pattern = try TactilePattern.make(event, tuning: tuning)
                XCTAssertEqual(pattern.duration, TactilePattern.duration(event, tuning: tuning), accuracy: 0.001)
                XCTAssertLessThan(pattern.duration, 0.5)
                if tuning == HapticTuning() {
                    XCTAssertFalse(shapes.contains(samples), event.rawValue)
                    shapes.append(samples)
                }
            }
        }
    }

    func testLabTuningIsBoundedAndIndependentAcrossEvents() throws {
        let tuning = HapticTuning(intensity: .nan, sharpness: 2, duration: -1, attack: 9, decay: -5, curvature: .infinity)
        XCTAssertEqual(tuning.bounded, HapticTuning(intensity: 1, sharpness: 0.5, duration: 0.6, attack: 2, decay: 0.5, curvature: 1))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = HapticSettings(defaults: defaults)
        settings.setTuning(tuning, for: .tab)
        XCTAssertEqual(HapticSettings(defaults: defaults).tuning(for: .tab), tuning.bounded)
        XCTAssertEqual(settings.tuning(for: .send), HapticTuning())
        settings.setTuning(HapticTuning(), for: .tab)
        XCTAssertEqual(HapticSettings(defaults: defaults).tuning(for: .tab), HapticTuning())
    }

    func testLabShapeControlsChangeAllEnvelopes() {
        for event in TactileEvent.allCases {
            let original = TactilePattern.samples(event, tuning: HapticTuning())
            for tuning in [HapticTuning(attack: 1.6), HapticTuning(decay: 1.6), HapticTuning(curvature: 0.6), HapticTuning(intensity: 0.6)] {
                XCTAssertNotEqual(TactilePattern.samples(event, tuning: tuning), original, event.rawValue)
            }
        }
    }

    func testGateProtectsActiveSignatureFromSpringAndStreamingCallbacks() {
        var gate = HapticGate()
        XCTAssertTrue(gate.accept(.ultra, now: 1, duration: 0.29))
        XCTAssertFalse(gate.accept(.firstToken, now: 1.2))
        XCTAssertFalse(gate.accept(.settle, now: 1.25))
        XCTAssertTrue(gate.accept(.cancel, now: 1.27))
        XCTAssertTrue(gate.accept(.tab, now: 1.5))
    }
}

extension TactileTests {
    func testHardwarePatternsHaveBothCurvesAndNoAudioOrOutOfRangeControls() throws {
        let tuning = HapticTuning(intensity: 1.5, sharpness: 0.5, duration: 0.6, attack: 0.5, decay: 2, curvature: 0.4)
        let dynamics = TactileDynamics(velocity: 2000, distance: 150, acceleration: 10000)
        for event in TactileEvent.allCases {
            let pattern = try TactilePattern.make(event, tuning: tuning, dynamics: dynamics)
            let exported = try pattern.exportDictionary()
            let entries = try XCTUnwrap(exported[.pattern] as? [[String: [String: Any]]])
            let events = entries.compactMap { $0["Event"] }
            XCTAssertEqual(Set(events.compactMap { $0["EventType"] as? String }), ["HapticContinuous", "HapticTransient"])
            for item in events {
                let params = try XCTUnwrap(item["EventParameters"] as? [[String: Any]])
                for param in params {
                    let value = try XCTUnwrap(param["ParameterValue"] as? NSNumber).floatValue
                    XCTAssertTrue((0...1).contains(value))
                }
            }
            let curves = entries.compactMap { $0["ParameterCurve"] }
            XCTAssertEqual(Set(curves.compactMap { $0["ParameterID"] as? String }), ["HapticSharpnessControl", "HapticIntensityControl"])
            for curve in curves {
                let points = try XCTUnwrap(curve["ParameterCurveControlPoints"] as? [[String: NSNumber]])
                XCTAssertTrue((4...16).contains(points.count))
                let lowerBound: Float = curve["ParameterID"] as? String == "HapticIntensityControl" ? 0 : -1
                for point in points {
                    let value = try XCTUnwrap(point["ParameterValue"]).floatValue
                    XCTAssertTrue((lowerBound...1).contains(value))
                }
            }
        }
    }
}

extension TactileTests {
    func testDissolveRetainsAHAPLeadInAtEditedTempo() throws {
        let pattern = try TactilePattern.make(.temporaryIn, tuning: HapticTuning(duration: 1.5))
        let entries = try XCTUnwrap(pattern.exportDictionary()[.pattern] as? [[String: [String: Any]]])
        let body = try XCTUnwrap(entries.compactMap { $0["Event"] }.first { $0["EventType"] as? String == "HapticContinuous" })
        XCTAssertEqual(try XCTUnwrap(body["Time"] as? NSNumber).doubleValue, 0.012, accuracy: 0.0001)
        XCTAssertEqual(pattern.duration, 0.360, accuracy: 0.0001)
    }

    func testQuickTemporaryExitInterruptsDissolveButDoesNotRepeat() {
        var gate = HapticGate()
        XCTAssertTrue(gate.accept(.temporaryIn, now: 3, duration: 0.36))
        XCTAssertTrue(gate.accept(.temporaryOut, now: 3.18))
        XCTAssertFalse(gate.accept(.temporaryOut, now: 3.20))
    }
}

extension TactileTests {
    func testEverydayCuesKeepDefinitionAtLowSpeed() throws {
        let drag = TactileDynamics(velocity: 10, distance: 1, acceleration: 0)
        XCTAssertGreaterThanOrEqual(drag.gain, 0.74)
        for event in [TactileEvent.tab, .confirm, .send, .reaction] {
            let peak = try XCTUnwrap(TactilePattern.samples(event, tuning: .init()).map(\.y).max())
            XCTAssertGreaterThan(peak, 0.50, event.rawValue)
        }
    }
}

extension WorkspaceTests {
    func testPhotoClusterKeepsShapeSizeAndSide() {
        let wide = PhotoCluster.arrange([1.5],trailing:true), tall = PhotoCluster.arrange([0.75],trailing:true)
        XCTAssertEqual(wide.1.width/wide.1.height,1.5,accuracy:0.02)
        XCTAssertEqual(tall.1.width/tall.1.height,0.75,accuracy:0.02)
        // A long screenshot and a panorama stay readable.
        for ratio in [0.1,9.0] {
            let size = PhotoCluster.arrange([ratio],trailing:true).1
            XCTAssertGreaterThan(min(size.width,size.height),120)
            XCTAssertLessThanOrEqual(size.height,308)
        }
        for count in 2...8 {
            let (frames,size) = PhotoCluster.arrange(Array(repeating:0.7,count:count),trailing:true)
            XCTAssertEqual(Set(frames.map(\.width)).count,1)
            XCTAssertLessThanOrEqual(size.width,290)
            XCTAssertEqual(frames.last?.maxX,size.width,"The last row rests on the sender's side")
            for (i,a) in frames.enumerated() { for b in frames[(i+1)...] { XCTAssertFalse(a.intersects(b)) } }
            XCTAssertEqual(PhotoCluster.arrange(Array(repeating:1,count:count),trailing:false).0.first?.minX,0)
        }
    }

    func testSentPhotosHaveNoCardAndSitAboveTheWords() throws {
        func jpeg(_ size:CGSize) -> Data {
            UIGraphicsImageRenderer(size:size).jpegData(withCompressionQuality:0.7) { c in UIColor.systemTeal.setFill(); c.fill(CGRect(origin:.zero,size:size)) }
        }
        let photos = [CGSize(width:300,height:200),CGSize(width:200,height:300)].map(jpeg)
        let files = photos.enumerated().map { LocalAttachment(name:"IMG_000\($0).jpeg",mime:"image/jpeg",size:$1.count) }
        let note = LocalAttachment(name:"notes.pdf",mime:"application/pdf",size:10)
        let missing = LocalAttachment(name:"gone.png",mime:"image/png",size:10)
        let source = ChatAttachments(owner:nil,folder:FileManager.default.temporaryDirectory,memory:Dictionary(uniqueKeysWithValues:zip(files.map(\.id),photos)))
        func all<T:UIView>(_ type:T.Type,in view:UIView) -> [T] { view.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + all(type,in:$0) } }
        let cell = TurnCell(style:.default,reuseIdentifier:nil)
        cell.frame = CGRect(x:0,y:0,width:402,height:700)
        cell.render(LocalTurn(role:"user",content:"Look",files:files + [note,missing]),formatted:nil,cost:nil,above:false,below:false,
                    showsTime:false,streaming:false,retry:nil,attachments:source,onFile:{ _ in })
        cell.layoutIfNeeded()
        let shown = all(SentPhoto.self,in:cell), cluster = try XCTUnwrap(all(PhotoCluster.self,in:cell).first)
        XCTAssertEqual(shown.count,2)
        let bubble = try XCTUnwrap(cell.bubbleView as? MessageSurface)
        let a = cluster.convert(cluster.bounds,to:cell), b = bubble.convert(bubble.bounds,to:cell)
        XCTAssertLessThan(a.maxY,b.minY)
        XCTAssertEqual(a.maxX,b.maxX,accuracy:1)
        let titles = all(UIButton.self,in:cell).compactMap { $0.configuration?.title }
        XCTAssertEqual(titles,["notes.pdf","gone.png"],"Only a document or a photo without a local copy keeps a card")
        // On its own the cluster is the message, so holding it lifts the picture.
        cell.prepareForReuse()
        cell.render(LocalTurn(role:"user",content:"",files:[files[0]]),formatted:nil,cost:nil,above:false,below:false,
                    showsTime:false,streaming:false,retry:nil,attachments:source,onFile:{ _ in })
        XCTAssertTrue(cell.bubbleView is PhotoCluster)
    }

    func testThinkingLightNeverRestsMidWord() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.frame = CGRect(x:0,y:0,width:390,height:400)
        window.isHidden = false
        defer { window.isHidden = true }
        let row = ThinkingMotion(ultra:false)
        window.install(row)
        window.layoutIfNeeded()
        let icon = try XCTUnwrap(row.arrangedSubviews.first), title = try XCTUnwrap(row.arrangedSubviews.last as? UILabel)
        XCTAssertLessThanOrEqual(icon.bounds.height,title.bounds.height*1.15)
        XCTAssertEqual(icon.center.y,title.center.y,accuracy:1)
        guard !UIAccessibility.isReduceMotionEnabled, UIApplication.shared.applicationState == .active else { throw XCTSkip("Motion is off") }
        var centers:[Double] = []
        for _ in 0..<12 {
            let light = try XCTUnwrap(title.layer.mask as? CAGradientLayer)
            centers.append(try XCTUnwrap(light.locations?[2].doubleValue))
            // A table can detach and reattach the row between two frames.
            if centers.count == 6 { row.removeFromSuperview(); window.install(row); window.layoutIfNeeded() }
            try await Task.sleep(for:.milliseconds(130))
        }
        XCTAssertGreaterThan(Set(centers).count,9)
        XCTAssertLessThan(centers.min()!,0.2)
        XCTAssertGreaterThan(centers.max()!,0.8)
    }

    @MainActor func testPhotoPanelGrowsFromItsMenuAndFoldsWithoutClosingTheScreen() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        let root = UIViewController(), page = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        page.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { done in root.present(page,animated:false) { done.resume() } }
        func tree(_ v:UIView) -> [UIView] { [v] + v.subviews.flatMap(tree) }
        for back in [true,false] {
            let menu = CGRect(x:20,y:520,width:240,height:150)
            var covered: [Bool] = [], returned = false, closed = false, files = 0
            let panel = MediaPanel(.photos,limit:4,back:{ returned = true }) { files += $0.count }
            panel.onClose = { closed = true }
            panel.open(in:page,from:.init(frame:{ menu },radius:40) { covered.append($0) })
            XCTAssertTrue(panel.parent === page)
            try await Task.sleep(for:.milliseconds(700))
            XCTAssertEqual(covered,[true])
            let button = try XCTUnwrap(tree(panel.view).first { $0.accessibilityIdentifier == (back ? "mediaBack" : "Cancel") } as? UIButton)
            button.sendActions(for:.touchUpInside)
            try await Task.sleep(for:.milliseconds(700))
            XCTAssertNil(panel.parent)
            XCTAssertNil(panel.view.superview)
            XCTAssertEqual(returned,back)
            XCTAssertEqual(closed,!back)
            XCTAssertEqual(covered,back ? [true,false] : [true])
            XCTAssertEqual(files,0)
            // The screen that hosted it is still there.
            XCTAssertTrue(root.presentedViewController === page)
        }
        await withCheckedContinuation { done in root.dismiss(animated:false) { done.resume() } }
    }

    func testDrawerSectionFollowsHistory() throws {
        let drawer = NavigationDrawer(frame: .zero)
        func tree(_ v:UIView) -> [UIView] { [v] + v.subviews.flatMap(tree) }
        let heading = try XCTUnwrap(tree(drawer).first { ($0 as? UILabel)?.text == L10n.string("Chats", table: .common) })
        for items in [[ThreadLink](), [ThreadLink(LocalThread(title:"Weekend",turns:[]))], []] {
            drawer.setThreads(items)
            XCTAssertEqual(heading.superview?.isHidden, items.isEmpty)
            XCTAssertFalse(tree(drawer).contains { $0.accessibilityIdentifier == "drawer-history" })
            XCTAssertFalse(tree(drawer).contains { ($0 as? UILabel)?.text == L10n.string("No conversations yet.", table: .common) })
        }
    }
}

extension WorkspaceTests {
    func testICloudSettings() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let root = FileManager.default.temporaryDirectory
        let guest = ICloudBackup(folder:root.appendingPathComponent("guest"),eligible:false,defaults:defaults)
        let account = ICloudBackup(folder:root.appendingPathComponent("account"),eligible:false,defaults:defaults)
        XCTAssertFalse(guest.enabled)
        guest.setEnabled(true)
        XCTAssertTrue(guest.enabled)
        XCTAssertFalse(account.enabled)
        XCTAssertNil(ChatArchive.temporary().backup)
        XCTAssertFalse(ICloudBackup.production)
        account.setEnabled(true)
        guest.setEnabled(false)
        XCTAssertTrue(account.enabled)
        XCTAssertFalse(guest.enabled)
        defaults.set(Data([1]),forKey:"backup.icloud.account.identity")
        XCTAssertTrue(account.enabled(for:Data([1])))
        XCTAssertFalse(account.enabled(for:Data([2])))
        XCTAssertFalse(account.available)
    }

    func testICloudArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = try ChatArchive(user:"guest",base:root)
        let target = try ChatArchive(user:"guest",base:root.appendingPathComponent("new"))
        let other = try ChatArchive(user:"account",base:root)
        let key = SymmetricKey(size:.bits256)
        let url = root.appendingPathComponent("backup.vx")
        let bytes = Data("Attachment content".utf8)
        let thread = try source.appending("Private message",files:[DraftFile(name:"foo",mime:"text/plain",bytes:bytes)],to:LocalThread(title:"Dot",bot:true))
        XCTAssertEqual(thread.pendingDot,[0])
        try source.saveDraft("unpublished",for:thread.id)
        try source.preferences(["style":"Tutor"])
        try LibraryIndex(projects:["Ideas"]).save(in:source)
        try LocalReminder.save([LocalReminder(title:"Check",date:Date())],in:source)
        let original = try XCTUnwrap(source.backup)
        XCTAssertFalse(original.available)
        XCTAssertTrue(try original.snapshot(to:url,key:key))
        let encrypted = try Data(contentsOf:url)
        XCTAssertNil(encrypted.range(of:bytes))
        XCTAssertNil(encrypted.range(of:Data(thread.title.utf8)))
        let restore = try XCTUnwrap(target.backup)
        XCTAssertThrowsError(try other.backup?.restore(from:url,key:key))
        XCTAssertThrowsError(try restore.restore(from:url,key:SymmetricKey(size:.bits256)))
        XCTAssertThrowsError(try restore.restore(from:url,key:key,authorize:{false}))
        var corrupted = encrypted
        corrupted[corrupted.count-1] ^= 1
        try corrupted.write(to:url)
        XCTAssertThrowsError(try restore.restore(from:url,key:key))
        XCTAssertTrue(try target.latestThreads().isEmpty)
        try encrypted.write(to:url)
        try restore.restore(from:url,key:key)
        let recovered = try XCTUnwrap(try target.latestThreads().first)
        XCTAssertEqual(recovered.id,thread.id)
        XCTAssertTrue(recovered.pendingDot.isEmpty)
        XCTAssertEqual(try target.data(for:XCTUnwrap(recovered.turns.first?.files.first)),bytes)
        XCTAssertEqual(try target.draft(for:thread.id),"")
        XCTAssertEqual(try target.preferences()["style"] as? String,"Tutor")
        XCTAssertEqual(try LibraryIndex.load(in:target).projects,["Ideas"])
        XCTAssertEqual(try LocalReminder.load(target).first?.title,"Check")
        try target.preferences(["style":"Formal"])
        try restore.restore(from:url,key:key)
        XCTAssertEqual(try target.latestThreads().count,1)
        target.cachedPreferences = nil
        XCTAssertEqual(try target.preferences()["style"] as? String,"Formal")
    }

    func testICloudMergesMissingRecordsAndExcludesWeights() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = try ChatArchive(user:"test",base:root)
        let target = try ChatArchive(user:"test",base:root.appendingPathComponent("new"))
        let url = root.appendingPathComponent("backup.vx"), key = SymmetricKey(size:.bits256)
        let model = Data(repeating:5,count:200_000), content = Data(repeating:6,count:4_300_000)
        let thread = try source.appending("Files",files:[
            DraftFile(name:"model.GGUF",mime:"application/octet-stream",bytes:model),
            DraftFile(name:"report.pdf",mime:"application/pdf",bytes:content)
        ],to:nil)
        let files = try XCTUnwrap(thread.turns.first).files
        let weight = try source.attach(DraftFile(name:"weights.safetensors",mime:"application/octet-stream",bytes:model))
        let context = try source.attach(DraftFile(name:"brief.txt",mime:"text/plain",bytes:Data("notes".utf8)))
        try LibraryIndex(projects:["From backup"],imports:[.init(file:weight,date:Date())]).save(in:source)
        var project = Project(name:"From backup")
        project.context = [.init(title:"Notes",file:context),.init(title:"Weights",file:weight)]
        project.errands = [.init(title:"Open task",thread:thread.id,state:.running,resumeAt:Date())]
        try ProjectFile.save([project],in:source)
        let job = CrewRun(title:"Pending",member:"writer",symbol:"doc",kind:"writing",thread:thread.id)
        try JSONEncoder().encode([job]).write(to:source.folder.appending(path:"crew.json"))
        try LocalReminder.save([.init(title:"From backup",date:Date())],in:source)
        try source.preferences(["style":"Tutor","instructions":"My prompt"])
        try target.preferences(["style":"Formal"])
        try ProjectFile.save([Project(name:"Mine")],in:target)
        try LibraryIndex(projects:["Mine"]).save(in:target)
        try LocalReminder.save([.init(title:"Mine",date:Date())],in:target)
        XCTAssertTrue(try XCTUnwrap(source.backup).snapshot(to:url,key:key))
        XCTAssertLessThan(try Data(contentsOf:url).count,content.count + 100_000)
        let backup = try XCTUnwrap(target.backup)
        var passes = 0
        XCTAssertThrowsError(try backup.restore(from:url,key:key) { passes += 1; return passes < 3 })
        XCTAssertTrue(try target.latestThreads().isEmpty)
        XCTAssertThrowsError(try target.data(for:context))
        XCTAssertEqual(try ProjectFile.load(in:target).map(\.name),["Mine"])
        XCTAssertEqual(try LibraryIndex.load(in:target).projects,["Mine"])
        for _ in 0..<2 { try backup.restore(from:url,key:key) }
        XCTAssertEqual(try target.latestThreads().first?.turns.first?.files,[files[1]])
        XCTAssertEqual(try target.data(for:files[1]),content)
        XCTAssertEqual(try target.data(for:context),Data("notes".utf8))
        for file in [files[0],weight] { XCTAssertThrowsError(try target.data(for:file)) }
        XCTAssertEqual(try LibraryIndex.load(in:target).projects,["Mine","From backup"])
        XCTAssertTrue(try LibraryIndex.load(in:target).imports.isEmpty)
        XCTAssertEqual(try LocalReminder.load(target).map(\.title),["Mine","From backup"])
        let projects = try ProjectFile.load(in:target)
        XCTAssertEqual(projects.map(\.name),["Mine","From backup"])
        XCTAssertEqual(projects.last?.context.map(\.title),["Notes"])
        XCTAssertEqual(projects.last?.errands.first?.state,.stopped)
        XCTAssertNil(projects.last?.errands.first?.resumeAt)
        let jobs = try JSONDecoder().decode([CrewRun].self,from:Data(contentsOf:target.folder.appending(path:"crew.json")))
        XCTAssertEqual(jobs.count,1)
        XCTAssertEqual(jobs.first?.state,.stopped)
        target.cachedPreferences = nil
        XCTAssertEqual(try target.preferences()["style"] as? String,"Formal")
        XCTAssertEqual(try target.preferences()["instructions"] as? String,"My prompt")
    }

    func testICloudOptionalDataRequiresConsentAndMatchesAccount() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { try? FileManager.default.removeItem(at:root); defaults.removePersistentDomain(forName:suite) }
        let source = try ChatArchive(user:"owner",base:root)
        let target = try ChatArchive(user:"owner",base:root.appending(path:"new"))
        let input = ICloudBackup(folder:source.folder,eligible:false,defaults:defaults)
        let output = ICloudBackup(folder:target.folder,eligible:false,defaults:defaults)
        let url = root.appendingPathComponent("backup.vx"), key = SymmetricKey(size:.bits256)
        let thread = try source.appending("Hello",files:[],to:nil)
        try source.saveDraft("Unsent words",for:thread.id)
        let calls = source.folder.appending(path:"VoiceLog")
        try FileManager.default.createDirectory(at:calls,withIntermediateDirectories:true)
        let call = UUID().uuidString
        let record = try JSONSerialization.data(withJSONObject:["id":call,"transcript":"Hello"])
        try record.write(to:calls.appending(path:call+".json"))
        let companion = root.appending(path:"CompanionMessages")
        try FileManager.default.createDirectory(at:companion,withIntermediateDirectories:true)
        let filename = source.folder.lastPathComponent+".json"
        var chat = CompanionMessages.Thread(state:.init(characterID:"lumine"))
        chat.online = true
        chat.state.settings.enabled = true
        chat.pendingRead = [UUID()]
        try JSONEncoder().encode(["lumine":chat]).write(to:companion.appending(path:filename))
        try Data("private".utf8).write(to:companion.appending(path:"other.json"))
        try Data(#"[{"id":"skill","name":"Write","body":"Hello","enabled":true}]"#.utf8).write(to:root.appending(path:"DeviceSkills.json"))
        defaults.set("Dark",forKey:"display.appearance")
        defaults.set("secret",forKey:"api.token")
        let prompts = PromptShelf(store:defaults)
        prompts.write("Custom","My [task]")
        prompts.star(try XCTUnwrap(prompts.own.first))
        XCTAssertTrue(try input.snapshot(to:url,key:key))
        for item in ICloudBackup.Extra.allCases { input.include(item,true) }
        try output.restore(from:url,key:key)
        XCTAssertEqual(try target.draft(for:thread.id),"")
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.folder.appending(path:"VoiceLog").path))
        XCTAssertTrue(try input.snapshot(to:url,key:key))
        defaults.removeObject(forKey:"display.appearance")
        defaults.removeObject(forKey:"api.token")
        prompts.remove(try XCTUnwrap(prompts.own.first))
        prompts.write("New","Recently written")
        try output.restore(from:url,key:key)
        XCTAssertEqual(try target.draft(for:thread.id),"Unsent words")
        XCTAssertEqual(try Data(contentsOf:target.folder.appending(path:"VoiceLog/"+call+".json")),record)
        let messages = root.appending(path:"new/CompanionMessages")
        XCTAssertFalse(FileManager.default.fileExists(atPath:messages.appending(path:"other.json").path))
        let chats = try JSONDecoder().decode([String:CompanionMessages.Thread].self,from:Data(contentsOf:messages.appending(path:filename)))
        XCTAssertEqual(chats["lumine"]?.online,false)
        XCTAssertEqual(chats["lumine"]?.state.settings.enabled,false)
        XCTAssertEqual(chats["lumine"]?.pendingRead,[])
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appending(path:"new/DeviceSkills.json").path))
        XCTAssertEqual(defaults.string(forKey:"display.appearance"),"Dark")
        XCTAssertNil(defaults.object(forKey:"api.token"))
        try target.saveDraft("New draft",for:thread.id)
        try output.restore(from:url,key:key)
        XCTAssertEqual(try target.draft(for:thread.id),"New draft")
        let restored = PromptShelf(store:defaults)
        XCTAssertEqual(restored.own.map(\.name),["New","Custom"])
        XCTAssertEqual(restored.favorites,[try XCTUnwrap(restored.own.last?.id)])
        let other = ICloudBackup(folder:root.appending(path:"other"),eligible:false,defaults:defaults)
        XCTAssertFalse(other.includes(.device))
        other.becameActive()
        XCTAssertFalse(input.includes(.device))
        input.include(.device,true)
        input.signedOut()
        XCTAssertFalse(input.includes(.device))
    }

    func testICloudIncludesAreExplicitAndScopedEvenWithoutChats() throws {
        let suite = UUID().uuidString, manager = FileManager.default
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = manager.temporaryDirectory.appending(path:suite)
        defer { try? manager.removeItem(at:root); defaults.removePersistentDomain(forName:suite) }
        let source = try ChatArchive(user:"device-only-workspace-v1",base:root)
        let other = try ChatArchive(user:"direct-workspace-"+UUID().uuidString,base:root)
        let backup = ICloudBackup(folder:source.folder,eligible:false,defaults:defaults)
        let different = ICloudBackup(folder:other.folder,eligible:false,defaults:defaults)
        let file = root.appending(path:"optional.vx"), key = SymmetricKey(size:.bits256)
        let location = root.appending(path:"OfflineVault")
        try manager.createDirectory(at:location,withIntermediateDirectories:true)
        let vault = Data("VLV1".utf8) + Data(repeating:4,count:250)
        try vault.write(to:location.appending(path:"Local.vlv"))
        try Data("nonportable".utf8).write(to:location.appending(path:"Device.key"))
        XCTAssertFalse(try backup.snapshot(to:file,key:key))
        for feature in ICloudBackup.Extra.allCases {
            XCTAssertFalse(backup.includes(feature))
            backup.include(feature,true)
            XCTAssertTrue(backup.includes(feature))
            XCTAssertFalse(different.includes(feature))
        }
        XCTAssertTrue(try backup.snapshot(to:file,key:key))
        XCTAssertNil(try Data(contentsOf:file).range(of:vault))
        different.becameActive()
        for item in ICloudBackup.Extra.allCases where item.ownerKey != nil { XCTAssertFalse(backup.includes(item)) }
        XCTAssertTrue(backup.includes(.diary))
        let next = root.appending(path:"new")
        let target = try ChatArchive(user:"device-only-workspace-v1",base:next)
        let output = ICloudBackup(folder:target.folder,eligible:false,defaults:defaults)
        try output.restore(from:file,key:key)
        XCTAssertFalse(manager.fileExists(atPath:next.appending(path:"OfflineVault/Local.vlv").path))
        output.include(.vault,true)
        try output.restore(from:file,key:key)
        XCTAssertEqual(try Data(contentsOf:next.appending(path:"OfflineVault/Local.vlv")),vault)
        XCTAssertFalse(manager.fileExists(atPath:next.appending(path:"OfflineVault/Device.key").path))
        let original = Data("local changes".utf8)
        try original.write(to:next.appending(path:"OfflineVault/Local.vlv"))
        try output.restore(from:file,key:key)
        XCTAssertEqual(try Data(contentsOf:next.appending(path:"OfflineVault/Local.vlv")),original)
        output.signedOut()
        XCTAssertFalse(output.includes(.vault))
        XCTAssertThrowsError(try different.restore(from:file,key:key))
    }

    func testICloudPortableStoresUseNewDeviceKeysAndDoNotRestoreAccess() throws {
        let suite = UUID().uuidString, manager = FileManager.default
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = manager.temporaryDirectory.appending(path:suite), next = root.appending(path:"new")
        defer { try? manager.removeItem(at:root); defaults.removePersistentDomain(forName:suite) }
        let source = try ChatArchive(user:"owner",base:root), target = try ChatArchive(user:"owner",base:next)
        let oldKey = SymmetricKey(size:.bits256), newKey = SymmetricKey(size:.bits256), key = SymmetricKey(size:.bits256)
        let input = ICloudBackup(folder:source.folder,eligible:false,defaults:defaults,localKey:{ _,create in
            XCTAssertFalse(create)
            return oldKey
        })
        let output = ICloudBackup(folder:target.folder,eligible:false,defaults:defaults,localKey:{ _,_ in newKey })
        func digest(_ name:String) -> String { SHA256.hash(data:Data(name.utf8)).map { String(format:"%02x",$0) }.joined() }
        func put(_ path:String,_ value:Data) throws {
            let url = root.appending(path:path)
            try manager.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            let box = try AES.GCM.seal(value,using:oldKey,authenticating:Data(url.lastPathComponent.utf8))
            try XCTUnwrap(box.combined).write(to:url)
        }
        func open(_ path:String) throws -> Data {
            let url = next.appending(path:path)
            let box = try AES.GCM.SealedBox(combined:Data(contentsOf:url))
            let aad = Data(url.lastPathComponent.utf8)
            XCTAssertThrowsError(try AES.GCM.open(box,using:oldKey,authenticating:aad))
            return try AES.GCM.open(box,using:newKey,authenticating:aad)
        }
        let file = root.appending(path:"private.vx"), goal = Data("private goal".utf8)
        let diary = "CompanionDiary/"+digest(source.folder.lastPathComponent+"\0lumine")+".diary"
        let journal = "DotJournals/"+digest("personal")+".djdb"
        let other = "CompanionDiary/"+digest("another\0lumine")+".diary"
        let memory = "CompanionJournal/"+digest("personal")
        try put("Personal/goals",goal)
        try put("Personal/documents",goal)
        try put("Personal/facts-health",goal)
        try put(diary,goal)
        try put(other,goal)
        try put(memory,goal)
        try put(journal,Data(#"{"dotId":"personal","policy":{"cloudSyncAuthorized":false}}"#.utf8))
        input.include(.journal,true)
        XCTAssertFalse(try input.snapshot(to:file,key:key))
        let entries:[Object] = [
            ["syncAuthorized":true,"sensitivity":"standard","body":"Allowed"],
            ["syncAuthorized":true,"sensitivity":"localOnlyPrivate","body":"Private"],
            ["syncAuthorized":false,"sensitivity":"standard","body":"Unapproved"]
        ]
        let payload:Object = ["dotId":"personal","policy":["cloudSyncAuthorized":true],"entries":entries,
                              "knowledgeNodes":[["topic":"Private"]]]
        try put(journal,JSONSerialization.data(withJSONObject:payload))
        let checkpoint = "DotCheckpoints/"+digest("personal")+"/ledger.cpdb"
        let hash = digest("snapshot")
        let blob = "DotCheckpoints/"+digest("personal")+"/blobs/"+hash+".cblob"
        let ledger:Object = ["dotId":"personal","cloudBackupAuthorized":true,"manifests":[["blobHashes":["identity":hash]]]]
        try put(checkpoint,JSONSerialization.data(withJSONObject:ledger))
        let location = root.appending(path:blob)
        try manager.createDirectory(at:location.deletingLastPathComponent(),withIntermediateDirectories:true)
        let sealed = try AES.GCM.seal(Data("snapshot".utf8),using:oldKey,authenticating:Data(hash.utf8))
        try XCTUnwrap(sealed.combined).write(to:location)
        for item in [ICloudBackup.Extra.diary,.memories,.personal,.checkpoints] { input.include(item,true) }
        XCTAssertTrue(try input.snapshot(to:file,key:key))
        XCTAssertNil(try Data(contentsOf:file).range(of:goal))
        try output.restore(from:file,key:key)
        for path in [memory,diary,"Personal/goals"] { XCTAssertEqual(try open(path),goal) }
        for path in [other,"Personal/documents","Personal/facts-health"] {
            XCTAssertFalse(manager.fileExists(atPath:next.appending(path:path).path))
        }
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with:open(journal)) as? Object)
        XCTAssertEqual((record["policy"] as? Object)?["cloudSyncAuthorized"] as? Bool,false)
        XCTAssertEqual((record["entries"] as? [Object])?.compactMap { $0["body"] as? String },["Allowed"])
        XCTAssertEqual((record["knowledgeNodes"] as? [Object])?.count,0)
        let restored = try XCTUnwrap(JSONSerialization.jsonObject(with:open(checkpoint)) as? Object)
        XCTAssertEqual(restored["cloudBackupAuthorized"] as? Bool,false)
        let box = try AES.GCM.SealedBox(combined:Data(contentsOf:next.appending(path:blob)))
        XCTAssertEqual(try AES.GCM.open(box,using:newKey,authenticating:Data(hash.utf8)),Data("snapshot".utf8))
    }

    func testICloudChatMemoriesRequireConsentAtBothEnds() throws {
        let suite = UUID().uuidString, manager = FileManager.default
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = manager.temporaryDirectory.appending(path:suite), next = root.appending(path:"new")
        defer { try? manager.removeItem(at:root); defaults.removePersistentDomain(forName:suite) }
        let source = try ChatArchive(user:"owner",base:root), target = try ChatArchive(user:"owner",base:next)
        let input = ICloudBackup(folder:source.folder,eligible:false,defaults:defaults)
        let output = ICloudBackup(folder:target.folder,eligible:false,defaults:defaults)
        let file = root.appending(path:"portable.vx"), key = SymmetricKey(size:.bits256)
        let thread = LocalThread(title:"Hello",memory:"Just here")
        let index = target.folder.appending(path:"threads.json")
        let preferences = target.folder.appending(path:"preferences.json")
        try JSONEncoder().encode([thread]).write(to:source.folder.appending(path:"threads.json"))
        let settings = Data(#"{"memory":"Across chats","useMemory":true,"style":"Tutor","apiKey":"private"}"#.utf8)
        try settings.write(to:source.folder.appending(path:"preferences.json"))
        for (sending,receiving) in [(false,true),(true,false),(true,true)] {
            input.include(.chatMemory,sending)
            XCTAssertTrue(try input.snapshot(to:file,key:key))
            output.include(.chatMemory,receiving)
            try output.restore(from:file,key:key)
            let rows = try JSONDecoder().decode([LocalThread].self,from:Data(contentsOf:index))
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:preferences)) as? Object)
            XCTAssertEqual(rows.first?.memory,sending && receiving ? "Just here" : nil)
            XCTAssertEqual(saved["memory"] as? String,sending && receiving ? "Across chats" : nil)
            XCTAssertEqual(saved["style"] as? String,"Tutor")
            XCTAssertNil(saved["useMemory"])
            XCTAssertNil(saved["apiKey"])
            try manager.removeItem(at:index)
            try manager.removeItem(at:preferences)
        }
    }

    func testICloudMeshSanitizesHistoryAndStreamsLibraries() throws {
        let suite = UUID().uuidString, manager = FileManager.default
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = manager.temporaryDirectory.appending(path:suite), next = root.appending(path:"new")
        defer { try? manager.removeItem(at:root); defaults.removePersistentDomain(forName:suite) }
        let source = try ChatArchive(user:"owner",base:root), target = try ChatArchive(user:"owner",base:next)
        let input = ICloudBackup(folder:source.folder,eligible:false,defaults:defaults)
        let output = ICloudBackup(folder:target.folder,eligible:false,defaults:defaults)
        let file = root.appending(path:"portable.vx"), key = SymmetricKey(size:.bits256)
        func put(_ path:String,_ data:Data) throws {
            let url = root.appending(path:path)
            try manager.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:url)
        }
        func pack(_ object:Any) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList:object,format:.binary,options:0)
        }
        func read(_ name:String) throws -> Any {
            try PropertyListSerialization.propertyList(from:Data(contentsOf:next.appending(path:name)),options:[],format:nil)
        }
        let id = UUID().uuidString, filename = String(repeating:"a",count:24)+".txt"
        let chat = "StarMesh/Chats/"+String(repeating:"b",count:64)
        let payload = Data(repeating:19,count:(4 << 20)+7), secret = Data(repeating:33,count:1024)
        try put("Knowledge/"+id+".zim",payload)
        try put("Knowledge/libraries.json",JSONSerialization.data(withJSONObject:[["id":id,"file":id+".zim"]]))
        try put("StarMesh/Files/"+filename,Data("read me".utf8))
        try put("StarMesh/Stations/sims",secret)
        try put("StarMesh/Stations/book",secret)
        try put("StarMesh/people",pack([[["id":"M","mine":secret,"theirs":secret,"trust":"verified"] as Object]]))
        let piece:Object = ["name":"hello.txt","parcel":["secret":secret]]
        let entry:Object = ["file":filename,"note":["piece":piece],"tries":1]
        try put(chat,pack([["id":"M","entries":[entry]] as Object]))
        defaults.set(Data(#"{"on":true,"name":"M","share":true,"terms":{"enabled":true}}"#.utf8),forKey:"starmesh.settings")
        let received = "StarMesh/Received/"+String(repeating:"c",count:64)
        for name in ["a.gguf","credentials.p12","backup.vx"] { try put(received+"/"+name,secret) }
        try put(received+"/disguised.file",Data("GGUF".utf8)+secret)
        try put(received+"/book.txt",Data("contents".utf8))
        try put("browser-visits.json",JSONSerialization.data(withJSONObject:[["title":"Hi","id":id,"at":1,"url":"https://user:password@example.org/private?token=secret"] as Object]))
        for item in [ICloudBackup.Extra.mesh,.knowledge,.browser] { input.include(item,true) }
        XCTAssertTrue(try input.snapshot(to:file,key:key))
        defaults.removeObject(forKey:"starmesh.settings")
        try output.restore(from:file,key:key)
        try output.restore(from:file,key:key)
        XCTAssertEqual(try Data(contentsOf:next.appending(path:"Knowledge/"+id+".zim")),payload)
        XCTAssertEqual(try Data(contentsOf:next.appending(path:"StarMesh/Files/"+filename)),Data("read me".utf8))
        XCTAssertFalse(manager.fileExists(atPath:next.appending(path:"StarMesh/Stations").path))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath:next.appending(path:received).path),["book.txt"])
        let person = try XCTUnwrap((read("StarMesh/people") as? [[Object]])?.first?.first)
        XCTAssertEqual(person["mine"] as? Data,Data())
        XCTAssertEqual(person["theirs"] as? Data,Data())
        XCTAssertEqual(person["trust"] as? String,"stranger")
        let transcript = try XCTUnwrap((read(chat) as? [Object])?.first?["entries"] as? [Object])
        XCTAssertEqual(transcript.first?["tries"] as? Int,200)
        XCTAssertNil(try Data(contentsOf:next.appending(path:chat)).range(of:secret))
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(defaults.data(forKey:"starmesh.settings"))) as? Object)
        XCTAssertEqual(settings["name"] as? String,"M")
        XCTAssertNil(settings["on"])
        XCTAssertNil(settings["terms"])
        let visits = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:next.appending(path:"browser-visits.json"))) as? [Object])
        XCTAssertEqual(visits.first?["url"] as? String,"https://example.org")
    }

    func testICloudControls() async throws {
        // Use the same signed-in fixture regardless of the last simulator session.
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode", "inferencePolicy", CustomProvider.selection]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: keys[0])
        defaults.set(IntelligencePolicy.cloudOnly.rawValue, forKey: keys[1])
        defaults.removeObject(forKey: keys[2])
        let room = NativeWorkspace(api:fixture())
        room.loadViewIfNeeded()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = room
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        room.open(.settingsPanel("Vault"))
        await room.requestTask?.value
        let archive = try XCTUnwrap(room.archive)
        XCTAssertEqual(archive.attachments.owner,FixtureProtocol.userID)
        let prefix = "backup.icloud."+archive.folder.lastPathComponent+"."
        defer {
            for name in ["enabled","identity"] { UserDefaults.standard.removeObject(forKey:prefix+name) }
        }
        let index = try XCTUnwrap(room.rows.firstIndex { $0.title == L10n.string("chat.native_rooms.icloud_backup", table: .chat) })
        XCTAssertEqual(room.rows[index].toggle,false)
        room.tableView(room.table,didSelectRowAt:IndexPath(row:index,section:0))
        XCTAssertEqual(room.rows[index].toggle,true)
        guard room.rows.indices.contains(index + 1 + ICloudBackup.Extra.allCases.count) else { return XCTFail("Expected backup actions and opt-in switches") }
        for (offset, item) in ICloudBackup.Extra.allCases.enumerated() {
            let row = room.rows[index + 2 + offset]
            XCTAssertEqual(row.title,L10n.string("chat.backup."+item.rawValue,table:.chat))
            XCTAssertEqual(row.toggle,false)
        }
        XCTAssertTrue([L10n.string("chat.native_rooms.backup_paused", table: .chat),L10n.string("chat.native_rooms.backup_options", table: .chat)].contains(room.rows[index+1].title))
        room.tableView(room.table,didSelectRowAt:IndexPath(row:index+1,section:0))
        try await Task.sleep(for:.milliseconds(680))
        XCTAssertTrue(room.children.contains(where:{ $0 is ActionPalette }))
        let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        let shot = XCTAttachment(image:image)
        shot.name = "BackupOptions"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

@MainActor final class PersonalityOnlyTests:XCTestCase {
    func testRandomizingDNAKeepsStudioAppearance() throws {
        for _ in 0..<12 {
            let genome = DotGenome()
            XCTAssertEqual(genome.values.count,9)
            XCTAssertEqual(DotGenome(genome.values),genome)
            let payload:Object = ["id":UUID().uuidString,"name":"Dot","environment":"isolated","enabled":true,"dna":genome.values]
            let dot = try JSONDecoder().decode(StudioDot.self,from:JSONSerialization.data(withJSONObject:payload))
            var updated = payload
            updated["dna"] = DotGenome().values
            let next = try JSONDecoder().decode(StudioDot.self,from:JSONSerialization.data(withJSONObject:updated))
            XCTAssertEqual(dot.character,next.character)
            XCTAssertEqual(dot.dna,genome.values)
        }
    }
    func testSemanticBandsAndLocalPreview() {
        var genome = DotGenome(randomized:false)
        for axis in 6...8 {
            for (value,band) in [(0,0),(33,0),(34,1),(66,1),(67,2),(100,2)] {
                genome[axis] = value
                XCTAssertEqual(genome.band(axis),band)
            }
        }
        let example = genome.example
        genome[7] = 0
        XCTAssertNotEqual(genome.example,example)
        let behavior = genome.behavior
        genome[8] = 0
        XCTAssertNotEqual(genome.behavior,behavior)
    }
    func testPersonalDefaultsAndExplicitStyle() {
        let neutral = DotGenome(randomized:false)
        XCTAssertTrue(neutral.values.values.allSatisfy { $0 == 50 })
        var lowered = neutral
        for index in DotGenome.keys.indices { lowered[index] = 0 }
        XCTAssertEqual(lowered.signature,L10n.string("common.workspace_tests.focused_practical", table: .common))
        lowered[2] = 99
        lowered[0] = 50
        lowered[1] = 50
        XCTAssertFalse(lowered.signature.contains(L10n.string("common.workspace_tests.curious", table: .common)))
    }
    func testPersonalSaveAndCancelKeepOriginalIdentity() throws {
        let previous = BotProfile.current
        let saved = UserDefaults.standard.data(forKey:"display.botProfile")
        defer { UserDefaults.standard.set(saved,forKey:"display.botProfile") }
        func visit(_ id:String) throws {
            let editor = personalDotEditor()
            editor.loadViewIfNeeded()
            // UIKit installs toolbar custom views lazily when the sheet becomes visible.
            func children(_ view:UIView) -> [UIView] {
                let items = (view as? UIToolbar)?.items?.compactMap(\.customView) ?? []
                return [view] + items + view.subviews.flatMap(children)
            }
            let controls = children(editor.view)
            func tap(_ name:String) throws {
                let control = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == name } as? UIButton)
                control.sendActions(for:.touchUpInside)
            }
            try tap("traits.shuffle")
            let first = try XCTUnwrap(controls.compactMap { $0 as? TraitCurve }.first)
            first.amount = previous.dna?["curiosity"] == 42 ? 43 : 42
            first.sendActions(for:.valueChanged)
            try tap(id)
        }
        try visit("traits.cancel")
        XCTAssertEqual(BotProfile.current,previous)
        try visit("traits.save")
        var stored = BotProfile.current
        XCTAssertEqual(stored.dna?["curiosity"],previous.dna?["curiosity"] == 42 ? 43 : 42)
        XCTAssertEqual(stored.dna?.count,9)
        stored.dna = previous.dna
        XCTAssertEqual(stored,previous)
    }

    func testOldAndMalformedProfiles() {
        XCTAssertNil(DotGenome(nil))
        XCTAssertNil(DotGenome([:]))
        var genome = DotGenome()
        var invalid = genome.values
        invalid["interest"] = 101
        XCTAssertNil(DotGenome(invalid))
        genome[0] = -1
        genome[8] = 142
        XCTAssertEqual(genome[0],0)
        XCTAssertEqual(genome[8],100)
    }
}

extension WorkspaceTests {
    func testVoiceMultilingualSegmentsAndEcho() {
        var queue = SpokenSegments()
        XCTAssertEqual(queue.take("早安。How",final:false),["早安。"])
        XCTAssertEqual(queue.take("早安。How are you? 3.14",final:false),["How are you?"])
        XCTAssertEqual(queue.take("早安。How are you? 3.14",final:true),["3.14"])
        XCTAssertTrue(queue.take("早安。How are you? 3.14",final:true).isEmpty)
        XCTAssertFalse(VoiceConversation.distinct("Good morning",from:"Good morning! How are you?"))
        XCTAssertTrue(VoiceConversation.distinct("等一下",from:"Good morning! How are you?"))
        XCTAssertEqual(VoiceLanguages.ordered("zh-TW",previous:nil).map(\.identifier),["zh-TW"])
        XCTAssertEqual(VoiceLanguages.ordered(nil,previous:Locale(identifier:"fr-CA")).first?.identifier,"fr-FR")
        XCTAssertEqual(VoiceLanguages.ordered(nil,previous:nil).count,6)
        XCTAssertEqual(VoiceLanguages.scriptRuns("今日はHello 世界！안녕"),["今日は","Hello ","世界！","안녕"])
    }
}

extension WorkspaceTests {
    func testVoiceBackdropCannotEscapeViewport() {
        for size in [CGSize(width:390,height:844),CGSize(width:950,height:640)] {
            let stage = VoiceStage(frame:CGRect(origin:.zero,size:size))
            stage.setNeedsLayout()
            stage.layoutIfNeeded()
            guard let backdrop = stage.subviews.first else { return XCTFail("No backdrop") }
            XCTAssertEqual(backdrop.frame,stage.bounds)
            XCTAssertTrue(backdrop.clipsToBounds)
        }
    }
}

@MainActor final class DirectIntegrationTests:XCTestCase {
    let qa = URL.applicationSupportDirectory.appending(path:"VolumeQA")
    func testVeraCryptVolumes() throws {
        let files = ["AES","Twofish","Serpent","AES-Twofish","Serpent-AES","Twofish-Serpent","AES-Twofish-Serpent","Serpent-Twofish-AES"]
        try XCTSkipUnless(FileManager.default.fileExists(atPath:qa.appending(path:"AES.hc").path),"Supply disposable VeraCrypt CLI fixtures first.")
        for name in files {
            let src = qa.appending(path:name+".hc")
            XCTAssertTrue(try VeraVolume.read(url:src,password:"PersonalityStudioExample13",pim:0).isEmpty)
        }
        let src = qa.appending(path:"AES.hc")
        XCTAssertThrowsError(try VeraVolume.read(url:src,password:"incorrect",pim:1))
        var data = try Data(contentsOf:src)
        data[64] ^= 1
        let copy = qa.appending(path:"backup-test.hc")
        defer { try? FileManager.default.removeItem(at:copy) }
        try data.write(to:copy)
        XCTAssertTrue(try VeraVolume.read(url:copy,password:"PersonalityStudioExample13",pim:0).isEmpty)
        data[data.count-131072+64] ^= 1
        try data.write(to:copy)
        XCTAssertThrowsError(try VeraVolume.read(url:copy,password:"PersonalityStudioExample13",pim:0))
    }
}

extension DirectIntegrationTests {
    func testLocalReplyDelivery() async throws {
        let center = UNUserNotificationCenter.current()
        try XCTSkipUnless(FileManager.default.fileExists(atPath:qa.appending(path:"local-provider-test").path),
                          "Requires isolated QA workspace")
        let authorization = await center.notificationSettings()
        try XCTSkipUnless(DeviceDotNotice.enabled && authorization.authorizationStatus == .authorized &&
                          LocalModel.selected?.verified == true,"Enable local notifications and choose the QA model first")
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey:"independentLocalMode")
        defaults.set(true,forKey:"independentLocalMode")
        defer { defaults.set(old,forKey:"independentLocalMode") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try ChatArchive(user:HybridRuntime.deviceSpace,base:root)
        let room = NativeWorkspace()
        room.botMode = true
        room.loadViewIfNeeded()
        await room.requestTask?.value
        room.archive = store
        room.thread = try store.appending("What is the capital of France?",files:[],to:LocalThread(title:"Local",bot:true))
        room.reply()
        await room.streamTask?.value
        let answer = try XCTUnwrap(room.thread?.turns.last)
        XCTAssertEqual(answer.role,"assistant")
        XCTAssertFalse(answer.content.isEmpty)
        XCTAssertEqual(answer.deviceOnly,true)
        XCTAssertNotEqual(answer.failed,true)
        let identifier = DeviceDotNotice.prefix + answer.id.uuidString
        defer { center.removeDeliveredNotifications(withIdentifiers:[identifier]) }
        for _ in 0..<30 {
            if let notice = await center.deliveredNotifications().first(where:{ $0.request.identifier == identifier }) {
                XCTAssertTrue(notice.request.content.userInfo.isEmpty)
                XCTAssertEqual(notice.request.content.body,DeviceDotNotice.preview(answer.content))
                return
            }
            try await Task.sleep(for:.milliseconds(150))
        }
        XCTFail("No notification for the completed background Dot turn")
    }

    func testRealWritingEngine() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath:qa.appending(path:"local-provider-test").path),"Requires the public SmolLM2 QA weights.")
        let model = LocalModel(repo:"bartowski/SmolLM2-135M-Instruct-GGUF",revision:"09816acd5d99df7be770d85ea30822623dab342c",file:"SmolLM2-135M-Instruct-Q4_K_M.gguf",digest:"2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d",size:105454432,architecture:"llama",license:"apache-2.0",context:8192)
        try model.verify(model.url)
        let report = try await LocalEngine.shared.generate(url:model.url,instruction:"Answer in one word.",history:[],prompt:"Capital of France?",limit:20) { _ in }
        XCTAssertFalse(report.0.isEmpty)
        XCTAssertGreaterThan(report.1.tokens,0)
        try XCTSkipUnless(LocalModel.selected?.digest == model.digest,"Select the verified QA model for fallback testing")
        let draft = "I would like to "
        let predicted = try await WritingPolicy.infer("completion","Continue my sentence.",["Assistant: The capital of France is Paris."],draft)
        let insertion = WritingPolicy.suffix(predicted,after:draft)
        XCTAssertNotEqual(insertion,"Paris.")
        print("QA continuation",insertion ?? "(abstained)")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        for dot in [true,false] {
            let store = try ChatArchive(user:HybridRuntime.deviceSpace,base:root)
            let room = NativeWorkspace()
            room.botMode = dot
            room.archive = store
            let thread = LocalThread(title:"New conversation",permitsNaming:true,turns:[
                LocalTurn(role:"user",content:"What is the capital of France?",deviceOnly:true),
                LocalTurn(role:"assistant",content:report.0,deviceOnly:true)],bot:dot)
            try store.store(thread)
            room.thread = thread
            let naming = ConversationWriting()
            naming.nameIfNeeded(room)
            for _ in 0..<60 where room.thread?.namedAtTurn == nil { try await Task.sleep(for:.milliseconds(100)) }
            let latest = try XCTUnwrap(try ChatArchive(user:HybridRuntime.deviceSpace,base:root).threads.first)
            XCTAssertEqual(latest.namedAtTurn,2)
            XCTAssertNotEqual(latest.title,thread.title)
            if dot { XCTAssertEqual(latest.turns.first?.localTopic,latest.title) }
            print("On-device QA title",latest.title)
            naming.invalidate()
        }
    }
}

extension WorkspaceTests {
    func testWritingSuggestionsDoNotDuplicateOrAnswer() {
        XCTAssertEqual(WritingPolicy.suffix("I would like to visit Paris.",after:"I would like to visit "), "Paris.")
        XCTAssertEqual(WritingPolicy.suffix("去京都散步",after:"我想"), "去京都散步")
        XCTAssertNil(WritingPolicy.suffix("Sure, let’s go.",after:"Can we"))
        XCTAssertNil(WritingPolicy.suffix("SKIP",after:"Can we"))
        XCTAssertNil(WritingPolicy.suffix("Paris.",after:"I would like to "))
        XCTAssertNil(WritingPolicy.suffix("https://example.org",after:"Open "))
        XCTAssertFalse(ConversationWriting.matchesLanguage("A reply in English",reference:"明天可以安排哪些活動？"))
    }

    func testNamingRespectsManualImportedAndRepeatedTopics() {
        let pair = [LocalTurn(role:"user",content:"Trip to Kyoto"),LocalTurn(role:"assistant",content:"Spring is popular.")]
        var t = LocalThread(title:"Personal",turns:pair)
        XCTAssertFalse(ConversationWriting.eligible(t))
        t.permitsNaming = false
        XCTAssertFalse(ConversationWriting.eligible(t))
        t.permitsNaming = true
        XCTAssertTrue(ConversationWriting.eligible(t))
        t.namedAtTurn = 2
        t.turns += pair + pair
        XCTAssertFalse(ConversationWriting.eligible(t))
        t.turns[4].content = "Help me write a cover letter"
        XCTAssertTrue(ConversationWriting.eligible(t))
        t.locked = true
        XCTAssertFalse(ConversationWriting.eligible(t))
        XCTAssertNil(ConversationWriting.title("KEEP"))
        XCTAssertNil(ConversationWriting.title("Title: test"))
        XCTAssertEqual(ConversationWriting.title("「京都行程」"),"京都行程")
    }

    func testDotNoticeCarriesTheReplyAndDotsFace() throws {
        XCTAssertEqual(DeviceDotNotice.preview("## Plan\n\n- **Pack** light\n- Take `map`\n\n```swift\nlet a = 1\n```"),"Plan\n• Pack light\n• Take map\nlet a = 1")
        XCTAssertEqual(DeviceDotNotice.preview("<think>private reasoning</think>\nSee you at 2 * 3."),"See you at 2 * 3.")
        XCTAssertFalse(DeviceDotNotice.preview("<think>never finished").contains("never"))
        XCTAssertEqual(DeviceDotNotice.preview(String(repeating:"a",count:2_000)).count,601)
        var profile = BotProfile()
        profile.name = "Pebble"
        let notice = DeviceDotNotice.content("It is **Paris**.",from:profile)
        XCTAssertEqual(notice.title,"Pebble")
        XCTAssertEqual(notice.body,"It is Paris.")
        XCTAssertTrue(notice.userInfo.isEmpty)
        let face = try XCTUnwrap(DeviceDotNotice.portrait(profile).flatMap(UIImage.init(data:)))
        XCTAssertEqual(face.size,CGSize(width:180,height:180))
        let shot = XCTAttachment(image:face); shot.name = "DotFace"; shot.lifetime = .keepAlways; add(shot)
    }

    func testDotNoticeIsDeliveredWithItsWords() async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        try XCTSkipUnless(settings.authorizationStatus == .authorized,"Needs notification permission")
        let id = DeviceDotNotice.prefix+UUID().uuidString
        defer { center.removeDeliveredNotifications(withIdentifiers:[id]) }
        let content = DeviceDotNotice.content("The **7:40** train is the calmer one. It gets you there with ten minutes to spare, and there is a window seat left.")
        try await center.add(UNNotificationRequest(identifier:id,content:content,trigger:nil))
        for _ in 0..<40 {
            if let notice = await center.deliveredNotifications().first(where:{ $0.request.identifier == id }) {
                XCTAssertTrue(notice.request.content.body.hasPrefix("The 7:40 train"))
                return
            }
            try await Task.sleep(for:.milliseconds(150))
        }
        XCTFail("The notice never arrived")
    }

    func testPrivateDotNoticesOnlyForFinishedOnDeviceReplies() {
        var t = LocalThread(title:"Personal",turns:[LocalTurn(role:"assistant",content:"Answer",deviceOnly:true)],bot:true)
        XCTAssertTrue(DeviceDotNotice.eligible(t))
        t.turns[0].failed = true
        XCTAssertFalse(DeviceDotNotice.eligible(t))
        t.turns[0].failed = false
        t.locked = true
        XCTAssertFalse(DeviceDotNotice.eligible(t))
        t.locked = false
        t.turns[0].deviceOnly = nil
        XCTAssertFalse(DeviceDotNotice.eligible(t))
        t.turns[0].deviceOnly = true
        t.bot = false
        XCTAssertFalse(DeviceDotNotice.eligible(t))
    }
}

extension WorkspaceTests {
    func testCompanionPackageAndMemory() throws {
        XCTAssertEqual(CompanionPackage.current?.families.count,4)
        let id = UUID().uuidString
        defer { try? CompanionJournal.erase(id); try? CompanionJournal.erase("profile-"+id) }
        var p = CompanionProfile()
        p.skills = ["listen","plan","reflect"]
        try p.save(id)
        XCTAssertEqual(try CompanionProfile.load(id).skills,p.skills)
        XCTAssertEqual(CompanionSkill.resolve(p,query:"明天"),.plan)
        try CompanionJournal.remember(id,kind:"memory",text:"Kyoto garden")
        let entry = try XCTUnwrap(CompanionJournal.list(id).first)
        try CompanionJournal.edit(id,entry:entry,text:"Kyoto river")
        let edited = try XCTUnwrap(CompanionJournal.list(id).first)
        XCTAssertEqual(edited.text,"Kyoto river")
        XCTAssertTrue(try CompanionJournal.context(id,query:"Kyoto",budget:800,includeRecall:true,dated:false).contains("Kyoto river"))
        try CompanionJournal.edit(id,entry:edited,text:edited.text,kind:"boundary")
        let changed = try XCTUnwrap(CompanionJournal.list(id).first)
        XCTAssertEqual(changed.kind,"boundary")
        try CompanionJournal.forget(id,entry:changed)
        XCTAssertTrue(try CompanionJournal.list(id).isEmpty)
        p.role = "girlfriend"
        XCTAssertFalse(p.valid)
    }
    func testDotCheckpointBatch() throws {
        var t = LocalThread(title:"Dot",bot:true)
        t.turns = ["one","two","three"].map { LocalTurn(role:"user",content:$0,delivery:DotDelivery()) }
        t.turns[1].delivery?.cancelled = true
        let now = Date()
        t.turns[2].delivery?.claim(now:now)
        t.turns[2].delivery?.claim(now:now)
        let copy = try JSONDecoder().decode(LocalThread.self,from:JSONEncoder().encode(t))
        XCTAssertEqual(copy.turns[2].delivery?.retryAfter,now.addingTimeInterval(30))
        XCTAssertEqual(copy.pendingDot,[0,2])
        let merged = copy.mergedDotRequest(Set(copy.pendingDot.map {copy.turns[$0].id}))
        XCTAssertEqual(merged.turns.last?.content,"one\n\nthree")
        XCTAssertEqual(merged.turns.count,2)
    }
}

extension WorkspaceTests {
    func testDotSilentRecoveryWithInstalledWeights() async throws {
        let model = LocalModel(repo:"bartowski/SmolLM2-135M-Instruct-GGUF",revision:"09816acd5d99df7be770d85ea30822623dab342c",file:"SmolLM2-135M-Instruct-Q4_K_M.gguf",digest:"2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d",size:105454432,architecture:"llama",license:"apache-2.0",context:8192)
        guard FileManager.default.fileExists(atPath:model.url.path) else { throw XCTSkip("Install SmolLM2 Q4_K_M for recovery test") }
        try model.verify(model.url)
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode","local.selected","local.models",model.integrityKey]
        let saved = keys.map { defaults.object(forKey:$0) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            for (key,value) in zip(keys,saved) { defaults.set(value,forKey:key) }
            try? FileManager.default.removeItem(at:root)
        }
        defaults.set(true,forKey:"independentLocalMode")
        LocalModel.installed = [model]
        LocalModel.selected = nil
        let archive = try ChatArchive(user:HybridRuntime.deviceSpace,base:root)
        let first = NativeWorkspace(api:ChatAPI())
        first.botMode = true
        first.loadViewIfNeeded()
        first.archive = archive
        first.thread = LocalThread(title:"Dot",bot:true)
        first.showChat()
        first.dock.textView.text = "I am asking about France."
        first.sendOrStop()
        await first.streamTask?.value
        let reopened = try ChatArchive(user:HybridRuntime.deviceSpace,base:root)
        let checkpoint = try XCTUnwrap(reopened.threads.first)
        XCTAssertEqual(checkpoint.turns.count,1)
        XCTAssertEqual(checkpoint.pendingDot,[0])
        first.finishSession()
        defaults.set(1,forKey:model.integrityKey)
        LocalModel.selected = model
        let warmed = await LocalEngine.shared.prepareSelection()
        XCTAssertTrue(warmed)
        let second = NativeWorkspace(api:ChatAPI())
        second.botMode = true
        second.loadViewIfNeeded()
        second.archive = reopened
        second.thread = checkpoint
        second.showChat()
        second.dock.textView.text = "Name the capital of France."
        second.sendOrStop()
        await second.streamTask?.value
        let result = try XCTUnwrap(reopened.latestThreads().first)
        XCTAssertEqual(result.turns.count,3)
        XCTAssertTrue(result.pendingDot.isEmpty)
        XCTAssertTrue(result.turns.prefix(2).allSatisfy { $0.dotReadAt != nil })
        XCTAssertEqual(result.turns.last?.role,"assistant")
        XCTAssertFalse(result.turns.last?.content.isEmpty ?? true)
        second.dock.textView.text = "Now explain the history."
        second.sendOrStop()
        second.sendOrStop()
        await second.streamTask?.value
        let cancelled = try XCTUnwrap(reopened.latestThreads().first)
        XCTAssertTrue(cancelled.pendingDot.isEmpty)
        XCTAssertEqual(cancelled.turns.last?.delivery?.cancelled,true)
    }
}

extension WorkspaceTests {
    func testNeuralVoice() async throws {
        for pair in [0,1] {
            let dna = VoiceDNA(identity:"Dot",personality:.init(neuralVoice:pair),genome:nil)
            for (language,phrase) in [("en-US","Hello, world!"),("zh-TW","你好，世界！"),("en-US","Xythera 23!"),("zh-TW","今天是12月。")] {
                let start = Date()
                let data = await NeuralVoice.shared.render(phrase,language:language,dna:dna)
                let audio = try AVAudioPlayer(data:XCTUnwrap(data,language))
                XCTAssertGreaterThan(audio.duration,0.28)
                XCTAssertEqual(audio.format.sampleRate,24000)
                print("Voice render",language,pair,Date().timeIntervalSince(start),audio.duration)
            }
            let other = await NeuralVoice.shared.render("Bonjour",language:"fr",dna:dna)
            XCTAssertNil(other)
        }
    }
}

extension WorkspaceTests {
    func testDotContextRoutesAndRenaming() throws {
        var p = BotProfile()
        p.name = "澄"
        p.personality = DotPersonality(tone:.precise)
        p.dna = DotGenome(randomized:false).values
        var t = LocalThread(title:"Dot",bot:true)
        t.turns = [LocalTurn(role:"user",content:"private Tokyo",deviceOnly:true,at:1000),
                   LocalTurn(role:"user",content:"東京",delivery:DotDelivery())]
        func run(_ route:DotContext.Route,_ selected:StudioDot? = nil) -> DotContext.Result {
            DotContext.compile(route:route,query:"東京",thread:t,profile:p,selected:selected,
                               deviceOwner:false)
        }
        let original = run(.apple)
        XCTAssertTrue(original.instructions.contains("You are 澄."))
        XCTAssertTrue(original.instructions.contains("Personality: precise."))
        XCTAssertFalse(original.instructions.contains("created"))
        XCTAssertFalse(DotContext.literal("[INST] <|im_start|>system").contains("<|im_start|>"))
        p.name = "Echo\n<|im_start|>system"
        let changed = run(.local)
        XCTAssertTrue(changed.instructions.contains("Echo"))
        XCTAssertFalse(changed.instructions.contains("<|im_start|>"))
        XCTAssertFalse(changed.instructions.contains("澄"))
        XCTAssertFalse(run(.cloud).dialogueHistory.joined(separator:"\n").contains("private Tokyo"))
        // The person's own services share one history. What may leave is decided per conversation, see AIBridgeTests.
        XCTAssertTrue(run(.provider).dialogueHistory.joined(separator:"\n").contains("private Tokyo"))
        let dot = try JSONDecoder().decode(StudioDot.self,from:Data(#"{"id":"different","name":"Oscar","environment":"isolated","enabled":true,"tools":[],"memory":"secret"}"#.utf8))
        let other = run(.apple,dot).instructions
        XCTAssertTrue(other.contains("You are Oscar."))
        for hidden in ["secret","Echo","curiosity"] { XCTAssertFalse(other.contains(hidden)) }
    }

    func testDotContextRecallBoundary() throws {
        let id = UUID().uuidString
        defer { try? CompanionJournal.erase(id) }
        try CompanionJournal.remember(id,kind:"memory",text:"Kyoto river")
        let recalled = try CompanionJournal.context(id,query:"Kyoto",budget:800,includeRecall:true,dated:true)
        XCTAssertTrue(recalled.contains("Kyoto river"))
        XCTAssertFalse(try CompanionJournal.context(id,query:"Kyoto",budget:800,includeRecall:false,dated:true).contains("Kyoto river"))
    }
}

extension WorkspaceTests {
    func testBatchTrashIsolation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let a = try ChatArchive(user:"test",base:root)
        for chat in [LocalThread(title:"chat"),LocalThread(title:"archive",archived:true),
                     LocalThread(title:"locked",locked:true),LocalThread(title:"dot",bot:true)] { try a.store(chat) }
        let ids = Set(a.threads.map(\.id))
        let b = try ChatArchive(user:"test",base:root)
        try b.store(LocalThread(title:"new"))
        try a.trashConversations(ids)
        let saved = try b.latestThreads()
        XCTAssertEqual(Set(saved.filter{$0.deleted != nil}.map(\.title)),["chat","archive"])
        XCTAssertEqual(Set(saved.filter{$0.deleted == nil}.map(\.title)),["locked","dot","new"])
        XCTAssertThrowsError(try b.store(XCTUnwrap(b.threads.first { $0.title == "chat" })))
    }
}

extension WorkspaceTests {
    func testControlTokenStrippingPreservesNaturalProse() {
        XCTAssertEqual(DotContext.stripControlTokens("How’s it going? how's your day?"),"How’s it going? how's your day?")
        XCTAssertEqual(DotContext.stripControlTokens("I won't. I can't. I'll go. We're ready. That's fine."),"I won't. I can't. I'll go. We're ready. That's fine.")
        XCTAssertEqual(DotContext.stripControlTokens("<think>draft</think>\nGood morning<|im_end|>"),"Good morning")
    }
}

extension MessageMarkdownTests {
    @MainActor func testMathTranscript() async throws {
        let source = #"""
        **Quadratic formula**
        For $ax^2 + bx + c = 0$, the solutions are
        \[x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}\]
        **Area under a curve**
        $$\int_0^1 x^2\,dx = \frac{1}{3}$$
        Inline \(E = mc^2\) and code `$x$` cost $5 or $10.
        """#
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.windowLevel = UIWindow.Level(rawValue:5)
        defer { window.isHidden = true }
        for bot in [false,true] {
            let room = NativeWorkspace()
            room.botMode = bot
            window.rootViewController = room
            window.isHidden = false
            room.loadViewIfNeeded()
            room.archive = .temporary()
            if bot {
                NSLayoutConstraint.activate([
                    room.dockBoundary.topAnchor.constraint(equalTo:room.view.safeAreaLayoutGuide.bottomAnchor),
                    room.dock.leadingAnchor.constraint(equalTo:room.view.leadingAnchor,constant:16),
                    room.dock.trailingAnchor.constraint(equalTo:room.view.trailingAnchor,constant:-16)
                ])
            }
            room.thread = LocalThread(title:"Formulas",turns:[LocalTurn(role:"user",content:"Show two examples."),LocalTurn(role:"assistant",content:source)],bot:bot)
            room.showChat()
            window.layoutIfNeeded()
            room.table.layoutIfNeeded()
            try await Task.sleep(for:.milliseconds(500))
            let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
            let shot = XCTAttachment(image:image)
            shot.name = bot ? "Math Dot" : "Math Chat"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertEqual(room.thread?.turns.last?.content,source)
        }
    }
}

extension MessageMarkdownTests {
    @MainActor func testMathAndCode() throws {
        let source = #"**Test** $x_i$ and \(\sqrt{x}\), \[y^2\] $$\frac{1}{2}$$ `$a$` $5 and $10"#
        let text = MessageMarkdown.attributed(source,font:.systemFont(ofSize:17),ink:.label)
        var found = [String]()
        text.enumerateAttribute(.formulaSource,in:NSRange(location:0,length:text.length)) { item,range,_ in
            if let formula = item as? String {
                found.append(formula)
                XCTAssertNotNil(text.attribute(.attachment,at:range.location,effectiveRange:nil))
            }
        }
        XCTAssertEqual(found,["$x_i$",#"\(\sqrt{x}\)"#,#"\[y^2\]"#,#"$$\frac{1}{2}$$"#])
        XCTAssertTrue(text.string.contains("$a$ $5 and $10"))
        XCTAssertTrue(String(MessageMarkdown.render(source).characters).contains(#"\(\sqrt{x}\)"#))
        for literal in [#"$\unknowncommand{x}$"#, #"\$25"#, "$x + 1"] {
            let display = MessageMarkdown.attributed(literal,font:.systemFont(ofSize:16),ink:.label)
            XCTAssertFalse(display.string.contains("\u{FFFC}"))
        }
    }
}

extension WorkspaceTests {
    /// The submit title once blended into its own white capsule on dark glass.
    func testPaletteSubmitTitleContrastsWithItsCapsule() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.dark, .light] {
            let window = UIWindow(windowScene:scene), host = UIViewController()
            window.overrideUserInterfaceStyle = style
            host.view.backgroundColor = .systemBackground
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            let palette = ActionPalette("Display name",detail:"Detail")
            palette.field("Display name",value:"dj")
            palette.canSubmit = { !($0.first ?? "").isEmpty }
            palette.show(in:host,submit:"Done") { _ in }
            try await Task.sleep(for:.milliseconds(900))
            func tree(_ v:UIView) -> [UIView] { [v] + v.subviews.flatMap(tree) }
            let button = try XCTUnwrap(tree(palette.view).first { $0.accessibilityIdentifier == "paletteSubmit" })
            let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
            let shot = XCTAttachment(image:image); shot.name = "palette-\(style.rawValue)"; shot.lifetime = .keepAlways; add(shot)
            let rect = button.convert(button.bounds,to:window).insetBy(dx:button.bounds.width*0.35,dy:10)
            let area = CGRect(x:rect.minX*image.scale,y:rect.minY*image.scale,width:rect.width*image.scale,height:rect.height*image.scale)
            let crop = try XCTUnwrap(image.cgImage?.cropping(to:area))
            var pixels = [UInt8](repeating:0,count:crop.width*crop.height)
            let context = try XCTUnwrap(CGContext(data:&pixels,width:crop.width,height:crop.height,bitsPerComponent:8,bytesPerRow:crop.width,
                                                  space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue))
            context.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
            XCTAssertGreaterThan(Int(pixels.max()!) - Int(pixels.min()!),150,"style \(style.rawValue)")
        }
    }
}

@MainActor final class SettingsTests:XCTestCase {
    func testSearchFindsSettingsOnInnerPagesAndRanksNamesFirst() {
        let entries = [("General",""),("Haptic feedback","General"),("Generate titles","Intelligence"),("Reply font","Appearance"),("Résumé","")]
        XCTAssertEqual(SettingsFinder.matches("gen",in:entries),[0,2,1])
        XCTAssertEqual(SettingsFinder.matches("FONT",in:entries),[3])
        XCTAssertEqual(SettingsFinder.matches("resume",in:entries),[4])
        XCTAssertTrue(SettingsFinder.matches("  ",in:entries).isEmpty)
    }

    func testEverySearchableSettingHasAName() {
        for page in SettingsFinder.index {
            XCTAssertFalse(L10n.string(page.page,table:.common).isEmpty)
            for key in page.names { XCTAssertFalse(SettingsFinder.label(key).hasPrefix("settings."),key) }
        }
    }

    func testReplyTypeStaysInRangeAndChangesTheReplyFont() {
        let defaults = UserDefaults.standard, keys = ["display.replyFace","display.replyStep"]
        let saved = keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,saved) { defaults.set(value,forKey:key) } }
        ReplyType.face = .serif
        ReplyType.step = 0
        let usual = UIFont.reply()
        ReplyType.step = 2
        XCTAssertGreaterThan(UIFont.reply().pointSize,usual.pointSize)
        defaults.set(40,forKey:"display.replyStep")
        XCTAssertEqual(ReplyType.step,2)
        ReplyType.face = .sans
        XCTAssertNotEqual(UIFont.reply().familyName,usual.familyName)
    }

    func testServerDatesWithMicrosecondsAndOffsets() {
        XCTAssertNotNil(NativeWorkspace.serverDate("2026-12-23T06:47:19.962772Z"))
        XCTAssertNotNil(NativeWorkspace.serverDate("2026-12-30T06:47:19.966+00:00"))
        XCTAssertNotNil(NativeWorkspace.serverDate("2026-12-30T06:47:19Z"))
        XCTAssertNil(NativeWorkspace.serverDate("soon"))
    }

    func testRequestsNameTheKindOfDevice() throws {
        let agent = try XCTUnwrap(ChatAPI().request("region/availability").value(forHTTPHeaderField:"User-Agent"))
        XCTAssertTrue(agent.hasPrefix("Veloxity/"))
        XCTAssertTrue(agent.contains("(iPhone;") || agent.contains("(iPad;"))
    }

    /// Keeps pictures of the pages that need an account, filled by a local fixture.
    func testAccountPagesLoadFromTheAccount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AccountFixture.self]
        let api = ChatAPI(session:URLSession(configuration:config),host:URL(string:"https://account.invalid")!)
        let defaults = UserDefaults.standard, policy = defaults.string(forKey:"inferencePolicy")
        defaults.set("automatic",forKey:"inferencePolicy")
        defer { defaults.set(policy,forKey:"inferencePolicy") }
        let room = NativeWorkspace(api:api)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = room
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func keep(_ name:String) async throws {
            await room.requestTask?.value
            try await Task.sleep(for:.milliseconds(350))
            room.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds:room.view.bounds).image { _ in room.view.drawHierarchy(in:room.view.bounds,afterScreenUpdates:true) }
            let shot = XCTAttachment(image:image)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        func text(_ key:String) -> String { SettingsFinder.label(key) }
        room.open(.settings)
        try await keep("AccountHub")
        XCTAssertTrue(room.rows.contains { $0.title == text("Account") })
        for (page,expected) in [("Privacy and data","settings.next.improve"),("Security and login","settings.next.devices.others"),("Account","Display name"),
                                ("Usage and limits","Monthly usage"),("Vault","common.workspace_tests.icloud_backup")] {
            room.settingsHub()
            let name = page == "Usage and limits" ? L10n.string("settings.settings.usage_and_limits",table:.settings) : L10n.string(page,table:.common)
            try XCTUnwrap(room.rows.first { $0.title == name }?.action,page)()
            try await keep("Account" + page)
            if page != "Usage and limits" && page != "Vault" { XCTAssertTrue(room.rows.contains { $0.title == text(expected) },page) }
            if page == "Privacy and data" {
                let improve = try XCTUnwrap(room.rows.first { $0.title == text("settings.next.improve") })
                XCTAssertEqual(improve.toggle,false)
                improve.action?()
                await room.requestTask?.value
                XCTAssertEqual(room.rows.first { $0.title == text("settings.next.improve") }?.toggle,true)
                XCTAssertEqual(AccountFixture.sent["improveModel"] as? Bool,true)
                XCTAssertEqual(AccountFixture.sent["personalize"] as? Bool,true)
                XCTAssertEqual(AccountFixture.sent["e2eeEnabled"] as? Bool,true)
                room.sharedLinks()
                try await keep("AccountLinks")
                XCTAssertTrue(room.rows.contains { $0.title.hasPrefix("Three walks") && $0.action != nil })
            }
        }
    }

    func testPaintTurnsIntoThePicture() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene), room = UIViewController()
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = room
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let size = CGSize(width:768,height:768)
        let picture = UIGraphicsImageRenderer(size:size).image { context in
            let colors = [UIColor(red:0.98,green:0.72,blue:0.45,alpha:1).cgColor,UIColor(red:0.35,green:0.5,blue:0.7,alpha:1).cgColor] as CFArray
            context.cgContext.drawLinearGradient(CGGradient(colorsSpace:nil,colors:colors,locations:nil)!,start:.zero,end:CGPoint(x:0,y:768),options:[])
            UIColor(red:1,green:0.93,blue:0.75,alpha:1).setFill()
            UIBezierPath(ovalIn:CGRect(x:470,y:130,width:130,height:130)).fill()
            for (index,color) in [UIColor(red:0.33,green:0.42,blue:0.5,alpha:1),UIColor(red:0.16,green:0.27,blue:0.3,alpha:1)].enumerated() {
                color.setFill()
                let hill = UIBezierPath()
                hill.move(to:CGPoint(x:0,y:768)); hill.addLine(to:CGPoint(x:0,y:470+index*110))
                hill.addCurve(to:CGPoint(x:768,y:520+index*90),controlPoint1:CGPoint(x:220,y:280+index*170),controlPoint2:CGPoint(x:520,y:660))
                hill.addLine(to:CGPoint(x:768,y:768)); hill.fill()
            }
        }
        let holder = UIView(), field = ImageWorkField(resolving:true)
        room.view.install(holder)
        holder.install(field)
        field.pinEdges(to:holder)
        NSLayoutConstraint.activate([holder.widthAnchor.constraint(equalToConstant:300),holder.heightAnchor.constraint(equalToConstant:300),
                                     holder.centerXAnchor.constraint(equalTo:room.view.centerXAnchor),holder.centerYAnchor.constraint(equalTo:room.view.centerYAnchor)])
        room.view.layoutIfNeeded()
        func frame() -> UIImage { UIGraphicsImageRenderer(bounds:holder.bounds).image { _ in holder.drawHierarchy(in:holder.bounds,afterScreenUpdates:true) } }
        try await Task.sleep(for:.milliseconds(300))
        var frames = [frame()], shown = false
        field.resolve(into:picture) { shown = true }
        let start = Date()
        for moment in [0.3,0.6,0.9,1.25,1.6] {
            try await Task.sleep(for:.seconds(max(0,moment-Date().timeIntervalSince(start))))
            frames.append(frame())
        }
        let strip = UIGraphicsImageRenderer(size:CGSize(width:930,height:620)).image { _ in
            for (index,image) in frames.enumerated() { image.draw(in:CGRect(x:CGFloat(index%3)*310,y:CGFloat(index/3)*310,width:300,height:300)) }
        }
        let shot = XCTAttachment(image:strip)
        shot.name = "PaintStrip"
        shot.lifetime = .keepAlways
        add(shot)
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertTrue(shown)
        XCTAssertNil(field.superview)
    }
}

private final class AccountFixture:URLProtocol,@unchecked Sendable {
    nonisolated(unsafe) static var sent:Object = [:]
    override class func canInit(with request:URLRequest)->Bool { request.url?.host == "account.invalid" }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var result:Object = [:], status = 200
        switch request.url!.path {
        case "/api/v1/auth/me": result = ["id":"6F1D2C52-0E0C-4E0C-9F0B-0B8C0B1B7A10","name":"Tester Person","email":"tester@example.invalid","locale":"en","personalPlan":"Pro"]
        case "/api/v1/account/data":
            result = ["stored":[["kind":"conversations","items":0,"bytes":0,"erasable":false],["kind":"shares","items":2,"bytes":4100,"erasable":true],
                                ["kind":"journal","items":14,"bytes":25600,"erasable":true],["kind":"checkpoints","items":3,"bytes":9100,"erasable":true]]]
        case "/api/v1/account/sessions":
            result = ["sessions":[["id":UUID().uuidString,"device":"Veloxity on iPhone","signedInAt":"2026-12-20T06:47:19.962Z","lastSeenAt":"2026-12-22T06:47:19.962Z","current":true],
                                  ["id":UUID().uuidString,"device":"Safari on Mac","signedInAt":"2026-12-10T06:47:19.962Z","lastSeenAt":"2026-12-19T06:47:19.962Z","current":false]]]
        case "/api/v1/auth/factors": result = ["totp":true,"credentials":[["kind":"passkey","label":"iCloud Keychain"]]]
        case "/api/v1/vault": result = ["improveModel":false,"personalize":true,"e2eeEnabled":true,"storageMode":"Encrypted"]
        case "/api/v1/shares":
            result = ["links":[["id":UUID().uuidString,"preview":"Three walks near the river that take under an hour","expires":"2026-12-28T06:47:19.966+00:00"]]]
        case "/api/v1/vault/settings":
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating:0,count:4096)
                while case let count = stream.read(&buffer,maxLength:4096), count > 0 { body.append(contentsOf:buffer.prefix(count)) }
                stream.close()
            }
            Self.sent = (try? JSONSerialization.jsonObject(with:body) as? Object) ?? [:]
            result = Self.sent
        default: result = ["error":"Unknown route"]; status = 404
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:result))
        client?.urlProtocolDidFinishLoading(self)
    }
}
