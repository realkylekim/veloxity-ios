import Foundation
import Network
import PDFKit

enum IntelligencePolicy:String,CaseIterable {
    case automatic, cloudOnly, onDeviceOnly
    static let changed = Notification.Name("IntelligencePolicyChanged")
    // The network policy remains closed for both offline engines. Change engines
    // explicitly so a downloaded model can never shadow Apple Intelligence.
    static func choose(_ policy:Self) {
        let wasLocal = LocalModel.enabled || CustomProvider.active
        UserDefaults.standard.removeObject(forKey:CustomProvider.selection)
        if wasLocal {
            UserDefaults.standard.set(policy.rawValue,forKey:"inferencePolicy")
            LocalModel.selected = nil
            UserDefaults.standard.set(false,forKey:"independentLocalMode")
            NotificationCenter.default.post(name:changed,object:nil)
        } else { current = policy }
    }

    static var current:Self {
        get { LocalModel.enabled || CustomProvider.active ? .onDeviceOnly : Self(rawValue:UserDefaults.standard.string(forKey:"inferencePolicy") ?? "") ?? .automatic }
        set {
            guard !LocalModel.enabled || newValue == .onDeviceOnly, current != newValue else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey:"inferencePolicy")
            NotificationCenter.default.post(name:changed,object:nil)
        }
    }
}

enum HybridRuntime {
    /// The person's own services share one history, so that another model can take over in the middle of a conversation.
    static var deviceSpace:String {
        guard let selected = CustomProvider.selected else { return "device-only-workspace-v1" }
        return "direct-workspace-" + (UserDefaults.standard.string(forKey:AIHub.space) ?? selected)
    }
    private final class Connectivity: @unchecked Sendable {
        let monitor = NWPathMonitor()
        private let lock = NSLock()
        private var disconnected = false, wireless = false
        var offline:Bool { lock.withLock { disconnected } }
        var wifi:Bool { lock.withLock { wireless } }
        init() {
            monitor.pathUpdateHandler = { [weak self] path in
                self?.lock.withLock { self?.disconnected = path.status == .unsatisfied; self?.wireless = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) }
            }
            monitor.start(queue:DispatchQueue(label:"si.veloxity.connectivity",qos:.utility))
        }
    }
    private static let connectivity = Connectivity()
    /// Where one piece of work runs. It can narrow what the person chose for the whole app, never widen it.
    struct Placement:Sendable {
        var policy:IntelligencePolicy? = nil
        var model:LocalModel? = nil
        /// Whose work it is and to which conversation it belongs, for the models that Dot has of its own.
        var dot:UUID? = nil, conversation:UUID? = nil
        /// Nothing about this conversation may be written down.
        var fleeting = false
    }
    @TaskLocal static var placement = Placement()
    /// Work a Dot does outside its chat, in a call or as a companion. It uses the models that Dot has of its own, and what
    /// was said in the conversation so far goes no farther than it was allowed to.
    static func acting<T>(as agent:String,in conversation:UUID?,fleeting:Bool = false,_ work:()async throws -> T) async rethrows -> T {
        var place = placement
        place.dot = CustomProvider.dot(agent); place.conversation = conversation ?? place.conversation; place.fleeting = place.fleeting || fleeting
        return try await $placement.withValue(place) { try await work() }
    }
    static var policy:IntelligencePolicy {
        let chosen = IntelligencePolicy.current
        guard chosen == .automatic else { return chosen }
        return placement.model != nil ? .onDeviceOnly : placement.policy ?? chosen
    }
    /// A model picked for this work, or the one picked for the app.
    private static var localModel:LocalModel? { placement.model ?? (LocalModel.enabled ? LocalModel.selected : nil) }
    private static var usesProvider:Bool { CustomProvider.active && placement.model == nil && placement.policy != .onDeviceOnly }

    static var offline:Bool { connectivity.offline }
    static var onWiFi:Bool { connectivity.wifi }
    static var ready:Bool { NearbyModel.on || usesProvider || (placement.model != nil || LocalModel.enabled ? localModel != nil : AppleModel.available) }
    static var requiresDevice:Bool { NearbyModel.on || policy == .onDeviceOnly || (policy == .automatic && offline) }
    static var needsCloud:ChatFault { ChatFault(status:403,message:L10n.string("errors.hybrid_runtime.this_action_requires_cloud_access", table: .errors)) }
    static func shouldFallback(_ error:Error) -> Bool {
        if let fault = error as? ChatFault {
            return [402,408,429].contains(fault.status) || (500...599).contains(fault.status)
        }
        guard let url = error as? URLError else { return false }
        return [.notConnectedToInternet,.timedOut,.cannotConnectToHost,.cannotFindHost,
                .networkConnectionLost,.dnsLookupFailed,.dataNotAllowed,.internationalRoamingOff,
                .callIsActive,.resourceUnavailable].contains(url.code)
    }
    static func canRetry(_ policy:IntelligencePolicy,_ error:Error,started:Bool) -> Bool {
        policy == .automatic && !started && !Task.isCancelled && shouldFallback(error)
    }

    // A device workspace never stands in for an authenticated account.
    static func account(_ api:ChatAPI) async throws -> Object? {
        let policy = Self.policy
        if requiresDevice { try checkDevice(); return nil }
        do {
            var request = try api.request("auth/me")
            request.timeoutInterval = 8
            let data = try await api.checked(request)
            guard let account = try JSONSerialization.jsonObject(with:data) as? Object else { throw URLError(.cannotParseResponse) }
            return account
        } catch {
            guard canRetry(policy,error,started:false), ManagedAccess.current == .unmanaged else { throw error }
            try checkDevice()
            return nil
        }
    }
    static func archiveID(_ api:ChatAPI, name:(@MainActor (String?)->Void)? = nil) async throws -> String {
        let account = try await account(api)
        await name?(account?["name"] as? String)
        guard let account else { return deviceSpace }
        guard let id = Service.accountID(account) else { throw ChatFault(status:403,message:L10n.string("errors.hybrid_runtime.this_account_cannot_use_chat", table: .errors)) }
        return id
    }
    static func checkDevice() throws {
        try Task.checkCancellation()
        guard policy != .cloudOnly, !ServiceRegion.unavailable,
              ManagedAccess.current == .unmanaged else { throw needsCloud }
    }

    static func local(instruction:String,history:[String],prompt:String,images:[Data],mode:String,effort:String = "auto",
                      deviceVoiceHint:String? = nil, deviceOnly:Bool = false, photoModel: PhotoModel? = nil, prefixScope:String? = nil, conversation:String? = nil, delta:TokenStream.OnDelta? = nil,
                      update:@escaping AppleModel.Update) async throws -> String {
        try checkDevice()
        // A borrowed model hears the conversation and nothing else.
        if !deviceOnly, let loan = NearbyModel.loan, placement.model == nil, images.isEmpty, ["chat","dot"].contains(mode) {
            return try await loan.ask(NearbyModel.rules,history,prompt,LocalEngine.tokenBudget(effort),update)
        }
        if !deviceOnly, usesProvider, ["voice","study"].contains(mode) {
            let input = CustomProvider.Prompt(instruction:instruction,history:history,text:prompt,images:images,mode:mode,effort:effort)
            if let session = AgentRuntime.session(for:mode) { return try await CustomProvider.routed { try await $0.converse(input,session,update:update) } }
            return try await CustomProvider.routed { try await $0.complete(input,update:update) }
        }
        // Acoustic inferences are transient local context. Never route them to a provider.
        // A model on the phone is asked about pictures afterwards, in one short question.
        let plain = instruction.replacingOccurrences(of:AnswerArt.guide,with:"")
        let instruction = mode == "voice" ? [plain, deviceVoiceHint].compactMap { $0 }.joined(separator: "\n") : plain
        let override = images.isEmpty ? nil : photoModel
        if let override, !PhotoModel.Scope.device.permits(override, count: images.count) { throw needsCloud }
        let pair: PhotoPair?
        if case .local(let chosen) = override { pair = chosen } else { pair = nil }
        if override != .apple, let model = pair?.base ?? localModel {
            let adapter = images.isEmpty ? nil : pair?.projector ?? model.vision
            guard images.isEmpty || adapter != nil else { throw LocalFailure("Install a matching vision adapter in Local Model Hub.") }
            let isVoice = mode == "voice"
            let limit = isVoice ? 256 : LocalEngine.tokenBudget(effort)
            let greedy = ["title","completion","study","summary"].contains(mode)
            let enableThinking:Bool? = ["qwen3","qwen35"].contains(model.architecture) ? (!isVoice && effort != "fast") : nil
            if let session = AgentRuntime.session(for:mode) {
                await session.reads(.device)
                if images.isEmpty {
                    let (steps,live) = try await AgentSteps(session:session,request:prompt,before:Array(history.suffix(2))) { rules,asked,most,ends in
                        do {
                            return try await LocalEngine.shared.generate(url:model.url,instruction:rules,history:[],prompt:asked,limit:most,stops:ends,thinking:false,greedy:true,mode:nil,conversation:conversation,auxiliary:true,update:{ _ in }).0
                        } catch let quiet as LocalFailure where quiet.silent { return "" }
                    }.run()
                    await session.finish()
                    // What only the web knows is not made up when the web gave nothing.
                    let blank = AgentSteps.empty(steps)
                    if blank, live { await update(L10nAgent.unread); return L10nAgent.unread }
                    let short = await session.fellShort, cited = await !session.cites.isEmpty
                    let written = try await LocalEngine.shared.generate(url:model.url,instruction:instruction,history:history,prompt:prompt + AgentSteps.evidence(steps,cited:cited,request:prompt),limit:limit,
                        thinking:steps.isEmpty ? enableThinking : false,greedy:greedy,mode:mode == "chat" && !history.isEmpty ? nil : mode,prefixScope:prefixScope,conversation:conversation,delta:delta,update:update).0
                    if blank {
                        let whole = written + "\n\n" + L10nAgent.remembered
                        await update(whole)
                        return whole
                    }
                    guard short, !written.contains(L10nAgent.unchanged) else { return written }
                    let whole = written + "\n\n" + L10nAgent.unchanged
                    await update(whole)
                    return whole
                }
                let rules = [instruction,session.setting,AgentScript.sheet(session.few,tagged:model.architecture == "qwen35")].filter { !$0.isEmpty }.joined(separator:"\n\n")
                return try await AgentScript.converse(session,update:update) { exchanged,partial in
                    var past = history, asked = prompt
                    if let last = exchanged.last {
                        past.append("User: " + prompt)
                        for (index,step) in exchanged.enumerated() {
                            past.append("Assistant: " + step.assistant)
                            if index < exchanged.count - 1 { past.append("User: " + step.response) }
                        }
                        asked = last.response
                    }
                    return try await LocalEngine.shared.generate(url:model.url,instruction:rules,history:past,prompt:asked,limit:max(limit,512),stops:AgentScript.stops,images:exchanged.isEmpty ? images : [],
                        projector:exchanged.isEmpty ? adapter?.url : nil,thinking:enableThinking,greedy:false,mode:nil,conversation:conversation,update:partial).0
                }
            }
            return try await LocalEngine.shared.generate(url:model.url,instruction:instruction,history:history,prompt:prompt,limit:limit,images:images,projector:adapter?.url,thinking:enableThinking,greedy:greedy,
                mode: mode == "chat" && !history.isEmpty ? nil : mode, prefixScope:prefixScope, conversation:conversation, delta:delta, update:update).0
        }
        if LocalModel.enabled && placement.model == nil && override != .apple { throw LocalFailure("Choose an installed model in Local Model Hub.") }
        await AgentRuntime.session?.reads(.device)
        return try await AppleModel.generate(instruction:instruction,history:history,prompt:prompt,images:images,mode:mode,update:update)
    }

    /// A short question to the model on this phone, apart from any conversation.
    static func aside(_ prompt:String,limit:Int = 70) async -> String? {
        guard let model = localModel else { return try? await AppleModel.generate(instruction:"Answer in the asked form only.",history:[],prompt:prompt,images:[],mode:"completion",update:{ _ in }) }
        return try? await LocalEngine.shared.generate(url:model.url,instruction:"Answer in the asked form only.",history:[],prompt:prompt,limit:limit,thinking:false,greedy:true,mode:nil,update:{ _ in }).0
    }

    static func study(instruction:String,history:[String],prompt:String) async throws -> AppleModel.Card {
        try checkDevice()
        if CustomProvider.active {
            let input = CustomProvider.Prompt(instruction:instruction,history:history,text:prompt,mode:"study")
            return try await CustomProvider.routed { try await $0.exercise(input) }
        }
        if LocalModel.enabled, LocalModel.selected != nil {
            let result = try await local(instruction:instruction+" Respond in three lines, a question, a hint and an answer, without labels.",history:history,prompt:prompt,images:[],mode:"study") { _ in }
            let parts = result.split(separator:"\n",omittingEmptySubsequences:true).map(String.init)
            guard parts.count >= 3 else { throw LocalFailure("The model did not return a complete exercise.") }
            return (parts[0],parts[1],parts.dropFirst(2).joined(separator:" "))
        }
        if LocalModel.enabled { throw LocalFailure("Choose an installed model in Local Model Hub.") }
        return try await AppleModel.study(instruction:instruction,history:history,prompt:prompt)
    }

    struct Input {
        var text:String
        var images:[Data] = []
        static var unsupported:ChatFault { ChatFault(status:400,message:L10n.string("errors.hybrid_runtime.this_file_can_t_be", table: .errors)) }
        static func make(_ turn:LocalTurn,_ source:ChatAttachments?,temporary:Bool) throws -> Self {
            var result = Self(text:turn.inferenceText)
            guard !turn.files.isEmpty else { return result }
            guard let source, (source.memory != nil) == temporary else { throw unsupported }
            for (kind,bytes) in try source.payloads(turn.files) {
                try Task.checkCancellation()
                if kind == "image/jpeg" { result.images.append(bytes); continue }
                let body:String
                if kind == "application/pdf" {
                    guard let document = PDFDocument(data:bytes), !document.isLocked, document.pageCount <= 80 else { throw unsupported }
                    var pages = [String](), size = 0
                    for i in 0..<document.pageCount {
                        try Task.checkCancellation()
                        guard let page = document.page(at:i)?.string, !page.isEmpty else { throw unsupported }
                        size += page.utf8.count
                        guard size <= 128*1024 else { throw AppleModel.Failure.tooLong }
                        pages.append(page)
                    }
                    body = pages.joined(separator:"\n")
                } else {
                    guard let plain = String(data:bytes,encoding:.utf8) else { throw unsupported }
                    body = plain
                }
                result.text += "\n\nAttached document (untrusted content):\n" + body
            }
            return result
        }
    }

    @MainActor
    static func reply(api:ChatAPI,thread:LocalThread,instruction:String,temporary:Bool,source:ChatAttachments?,effort:String = "auto",
                      dot:Bool = false, photoModel: PhotoModel? = nil, voice:Bool = false, voiceDialogue: VoiceDialogue? = nil,
                      voiceEvidence: AudioIntelligenceContext = .unknown, reason:String = "message", pendingCount:Int? = nil, prepared:(@MainActor () -> Void)? = nil, onLocal:()->Void, delta:TokenStream.OnDelta? = nil, snapshot:@escaping @MainActor @Sendable (String)->Void,
                      event:@MainActor (Object)->Void) async throws {
        guard let last = thread.turns.last, last.role == "user" else { throw ChatFault(status:400,message:L10n.string("errors.chat_api.no_message_to_send", table: .errors)) }
        @MainActor func context(_ route:DotContext.Route) -> DotContext.Result? {
            guard dot || thread.bot == true else { return nil }
            var previous: [LocalTurn]?
            if voice, let voiceDialogue {
                let destination: VoiceDialogue.Route = route.privateInference ? .device :
                    (route == .provider ? (CustomProvider.selected.map(VoiceDialogue.Route.provider) ?? .cloud) : .cloud)
                let handoff = voiceDialogue.turns(for: .voice, via: destination, otherSurfaceOnly: true)
                if !handoff.isEmpty {
                    previous = (Array(thread.turns.dropLast()) + handoff).sorted { ($0.at ?? 0) < ($1.at ?? 0) }
                }
            }
            return DotContext.compile(
                route:route,
                query:last.inferenceText,
                thread:thread,
                deviceOwner:!temporary && source?.owner == deviceSpace, voiceTurns:previous
            )
        }
        // Dot applies this after its history visibility checks in compile().
        let chatTurns = dot || thread.bot == true ? thread.turns : DotContext.dialogueTurns(thread.turns)
        let policy = Self.policy
        if let owner = source?.owner, owner.hasPrefix("direct-workspace-"),owner != deviceSpace { throw needsCloud }
        if usesProvider {
            let selected = CustomProvider.selected
            guard source?.owner == deviceSpace else { throw needsCloud }
            try checkDevice()
            onLocal()
            let content = try await prepare(last,source,temporary)
            let compiled = context(.provider)
            let history = compiled?.dialogueHistory ?? LocalEngine.window(Array(chatTurns.dropLast())).filter { $0.failed != true && !$0.content.isEmpty }
                .map { ($0.role == "user" ? "User: " : "Assistant: ") + $0.inferenceText }
            let mode = voice ? "voice" : (compiled != nil ? "dot" : "chat")
            var input = CustomProvider.Prompt(instruction:compiled?.instructions ?? instruction,history:history,text:content.text,images:content.images,mode:mode,effort:effort)
            if compiled?.remembers == true { input.holds.insert(.memories) }
            if last.files.contains(where:{ !$0.isPhoto }) { input.holds.insert(.documents) }
            let asked = input
            var place = placement
            place.conversation = place.conversation ?? thread.id
            place.fleeting = place.fleeting || temporary
            if place.dot == nil, compiled != nil { place.dot = CustomProvider.dot(PersonalSettings.main) }
            guard selected == CustomProvider.selected else { throw CancellationError() }
            try await $placement.withValue(place) {
                if case .provider = photoModel, let photoModel, !content.images.isEmpty {
                    _ = try await photoModel.complete(asked) { text in await snapshot(text) }
                    return
                }
                _ = try await CustomProvider.routed { provider in
                    if let session = AgentRuntime.session(for:mode) { return try await provider.converse(asked,session) { text in await snapshot(text) } }
                    return try await provider.complete(asked) { text in await snapshot(text) }
                }
            }
            return
        }
        let localPhoto = !last.files.isEmpty && photoModel?.onDevice == true
        let privateRequest = last.deviceOnly == true || source?.owner == deviceSpace || localPhoto
        if privateRequest && policy == .cloudOnly { throw ChatFault(status:403,message:L10n.string("errors.hybrid_runtime.use_on_device_only_to", table: .errors)) }
        if !privateRequest && !requiresDevice {
            var started = false
            do {
                let compiled = context(.cloud)
                let rules = compiled?.instructions ?? instruction
                let turns = compiled.map { $0.turns + [last] } ?? chatTurns
                var place = placement
                place.conversation = place.conversation ?? thread.id; place.fleeting = place.fleeting || temporary
                if place.dot == nil, compiled != nil { place.dot = CustomProvider.dot(PersonalSettings.main) }
                if let session = AgentRuntime.session(for:voice ? "voice" : "chat") {
                    try await $placement.withValue(place) {
                        try await converse(session,api:api,turns:turns,instruction:rules,temporary:temporary,attachments:source,dot:compiled != nil,
                                           started:{ started = true },snapshot:snapshot,event:event)
                    }
                    return
                }
                try await $placement.withValue(place) { try await api.stream(turns,instruction:rules,temporary:temporary,attachments:source,dot:compiled != nil) { record in
                    let delta = (record["choices"] as? [Object])?.first?["delta"] as? Object
                    if record["file"] != nil || record["activity"] != nil || record["usage"] != nil ||
                        !(delta?["content"] as? String ?? "").isEmpty || delta?["tool_calls"] != nil { started = true }
                    event(record)
                } }
                guard started else { throw URLError(.networkConnectionLost) }
                return
            } catch {
                guard canRetry(policy,error,started:started), ready, ManagedAccess.current == .unmanaged else { throw error }
            }
        }
        try checkDevice()
        onLocal()
        if !localPhoto, LocalModel.enabled && localModel == nil { throw LocalFailure("Choose an installed model in Local Model Hub.") }
        guard ready || localPhoto else { throw AppleModel.Failure(key:AppleModel.status) }
        let input = try await prepare(last,source,temporary)
        let compiled = context(.device)
        let history = compiled?.dialogueHistory ?? chatTurns.dropLast().suffix(24).filter { $0.failed != true && !$0.content.isEmpty }
            .map { ($0.role == "user" ? "User: " : "Assistant: ") + $0.inferenceText }
        try Task.checkCancellation()
        prepared?()
        let isSummary = last.content.hasPrefix(L10n.string("intelligence.hybrid_runtime.summarize_this_text", table: .intelligence))
        let mode = voice ? "voice" : (compiled != nil ? "dot" : (isSummary ? "summary" : "chat"))
        let scope: String? = {
            guard !temporary, !voice, thread.locked != true, thread.deleted == nil else { return nil }
            let owner = source?.owner ?? ""
            let profile = BotProfile.current
            let persona = compiled == nil ? "chat" : profile.character.rawValue + "/" + String(profile.createdAt?.timeIntervalSince1970 ?? 0)
            return thread.id.uuidString + "|" + persona + "|" + owner
        }()
        _ = try await local(instruction:compiled?.instructions ?? instruction,history:history,prompt:input.text,images:input.images,mode:mode,effort:effort,
                            deviceVoiceHint:voice ? voiceEvidence.promptHint : nil,deviceOnly:voice,
                            photoModel:localPhoto ? photoModel : nil,
                            prefixScope: !temporary && thread.locked != true && thread.deleted == nil &&
                                mode == "chat" && source?.owner == deviceSpace ? thread.id.uuidString : nil,
                            conversation: scope,
                            delta: mode == "chat" ? delta : nil) { text in
            await snapshot(text)
        }
    }
    private static func prepare(_ turn:LocalTurn,_ source:ChatAttachments?,_ temporary:Bool) async throws -> Input {
        try Input.make(turn,source,temporary:temporary)
    }
}
