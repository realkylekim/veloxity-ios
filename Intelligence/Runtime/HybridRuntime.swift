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
    static var deviceSpace:String { CustomProvider.selected.map { "direct-workspace-" + $0 } ?? "device-only-workspace-v1" }
    private final class Connectivity: @unchecked Sendable {
        let monitor = NWPathMonitor()
        private let lock = NSLock()
        private var disconnected = false
        var offline:Bool { lock.withLock { disconnected } }
        init() {
            // Ignore the placeholder path before the first real callback.
            monitor.pathUpdateHandler = { [weak self] path in
                self?.lock.withLock { self?.disconnected = path.status == .unsatisfied }
            }
            monitor.start(queue:DispatchQueue(label:"si.veloxity.connectivity",qos:.utility))
        }
    }
    private static let connectivity = Connectivity()
    static var offline:Bool { connectivity.offline }
    static var ready:Bool { CustomProvider.active || (LocalModel.enabled ? LocalModel.selected != nil : AppleModel.available) }
    static var requiresDevice:Bool {
        IntelligencePolicy.current == .onDeviceOnly || (IntelligencePolicy.current == .automatic && offline)
    }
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
        let policy = IntelligencePolicy.current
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
    static func archiveID(_ api:ChatAPI) async throws -> String {
        guard let account = try await account(api) else { return deviceSpace }
        guard let id = Service.accountID(account) else { throw ChatFault(status:403,message:L10n.string("errors.hybrid_runtime.this_account_cannot_use_chat", table: .errors)) }
        return id
    }
    static func checkDevice() throws {
        try Task.checkCancellation()
        guard IntelligencePolicy.current != .cloudOnly, !ServiceRegion.unavailable,
              ManagedAccess.current == .unmanaged else { throw needsCloud }
    }

    static func local(instruction:String,history:[String],prompt:String,images:[Data],mode:String,effort:String = "auto",
                      sampling:SamplingProfile? = nil,update:@escaping AppleModel.Update) async throws -> String {
        try checkDevice()
        // Only explicit outbound operations enter this branch. Shortcuts, summaries
        // and background actions retain the device-only implementation.
        if CustomProvider.active, ["voice","study"].contains(mode) {
            let input = CustomProvider.Prompt(instruction:instruction,history:history,text:prompt,images:images,mode:mode,effort:effort)
            return try await CustomProvider.routed { try await $0.complete(input,update:update) }
        }
        if LocalModel.enabled, let model = LocalModel.selected {
            let adapter = images.isEmpty ? nil : model.vision
            guard images.isEmpty || adapter != nil else { throw LocalFailure("Install a matching vision adapter in Local Model Hub.") }
            let isVoice = mode == "voice"
            let limit = isVoice ? 256 : LocalEngine.tokenBudget(effort)
            let tier = ModelTier.classify(route:.local,modelName:model.name,contextLength:model.context)
            let resolvedSampling = sampling ?? SamplingProfile.resolve(tier:tier,mode:mode,effort:effort,voice:isVoice)
            let enableThinking:Bool? = ["qwen3","qwen35"].contains(model.architecture) ? (!isVoice && effort != "fast") : nil
            return try await LocalEngine.shared.generate(url:model.url,instruction:instruction,history:history,prompt:prompt,limit:limit,images:images,projector:adapter?.url,thinking:enableThinking,sampling:resolvedSampling,update:update).0
        }
        if LocalModel.enabled { throw LocalFailure("Choose an installed model in Local Model Hub.") }
        let resolvedSampling = sampling ?? SamplingProfile.resolve(tier:.appleFoundation,mode:mode,effort:effort,voice:mode == "voice")
        return try await AppleModel.generate(instruction:instruction,history:history,prompt:prompt,images:images,mode:mode,sampling:resolvedSampling,update:update)
    }
    static func study(instruction:String,history:[String],prompt:String) async throws -> AppleModel.Card {
        try checkDevice()
        if CustomProvider.active {
            let input = CustomProvider.Prompt(instruction:instruction,history:history,text:prompt,mode:"study")
            return try await CustomProvider.routed { provider in
                do { return try await provider.exercise(input) }
                catch let fault as ChatFault where [400,404,422].contains(fault.status) {
                    var plain = input
                    plain.instruction += " Respond on three lines only: question, hint, answer. Omit labels."
                    let response = try await provider.complete(plain)
                    let parts = response.split(separator:"\n").map(String.init)
                    guard parts.count >= 3 else { throw LocalFailure("The model did not return a complete exercise.") }
                    return (parts[0],parts[1],parts.dropFirst(2).joined(separator:" "))
                }
            }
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
                      dot:Bool = false, voice:Bool = false, reason:String = "message", pendingCount:Int? = nil, prepared:(@MainActor () -> Void)? = nil, onLocal:()->Void, snapshot:@escaping @MainActor @Sendable (String)->Void,
                      event:@MainActor (Object)->Void) async throws {
        guard let last = thread.turns.last, last.role == "user" else { throw ChatFault(status:400,message:L10n.string("errors.chat_api.no_message_to_send", table: .errors)) }
        @MainActor func context(_ route:DotContext.Route) -> DotContext.Result? {
            guard (dot || thread.bot == true) && !temporary else { return nil }
            return DotContext.compile(route:route,query:last.inferenceText,thread:thread,rules:instruction,
                                      deviceOwner:source?.owner == deviceSpace,reason:reason,voice:voice,effort:effort,pendingCount:pendingCount,hasImages:last.files.contains { $0.mime.hasPrefix("image/") })
        }
        let policy = IntelligencePolicy.current
        if let owner = source?.owner, owner.hasPrefix("direct-workspace-"),owner != deviceSpace { throw needsCloud }
        if CustomProvider.active {
            let selected = CustomProvider.selected
            guard source?.owner == deviceSpace else { throw needsCloud }
            try checkDevice()
            onLocal()
            let content = try await prepare(last,source,temporary)
            let compiled = context(.provider)
            let history = compiled?.dialogueHistory ?? thread.turns.dropLast().suffix(40).filter { $0.failed != true && !$0.content.isEmpty }
                .map { ($0.role == "user" ? "User: " : "Assistant: ") + $0.inferenceText }
            let mode = voice ? "voice" : (thread.bot == true ? "dot" : "chat")
            let input = CustomProvider.Prompt(instruction:compiled?.instructions ?? instruction,history:history,text:content.text,images:content.images,
                                              mode:mode,effort:effort,temperature:compiled.map { Double($0.sampling.temperature) })
            guard selected == CustomProvider.selected else { throw CancellationError() }
            _ = try await CustomProvider.routed { provider in
                try await provider.complete(input) { text in await snapshot(text) }
            }
            return
        }
        let privateRequest = last.deviceOnly == true || source?.owner == deviceSpace
        if privateRequest && policy == .cloudOnly { throw ChatFault(status:403,message:L10n.string("errors.hybrid_runtime.use_on_device_only_to", table: .errors)) }
        if !privateRequest && !requiresDevice {
            var started = false
            do {
                let compiled = context(.cloud)
                let rules = compiled?.instructions ?? instruction
                let activeTurns: [LocalTurn]
                if let compiled, !thread.turns.isEmpty {
                    let drop = min(compiled.analysis.coherentHistoryStartIndex, max(0, thread.turns.count - 1))
                    activeTurns = Array(thread.turns.dropFirst(drop))
                } else {
                    activeTurns = thread.turns
                }
                let cloudTemp = compiled.map { Double($0.sampling.temperature) }
                try await api.stream(activeTurns,instruction:rules,temporary:temporary,attachments:source,temperature:cloudTemp) { record in
                    #if DEBUG
                    if let stats = record["usage"] as? Object,let count = stats["prompt_tokens"] as? Int {
                        DotContextInspector.measured(rules,tokens:count)
                    }
                    #endif
                    let delta = (record["choices"] as? [Object])?.first?["delta"] as? Object
                    if record["file"] != nil || record["activity"] != nil || record["usage"] != nil ||
                        !(delta?["content"] as? String ?? "").isEmpty || delta?["tool_calls"] != nil { started = true }
                    event(record)
                }
                guard started else { throw URLError(.networkConnectionLost) }
                return
            } catch {
                guard canRetry(policy,error,started:started), ready, ManagedAccess.current == .unmanaged else { throw error }
            }
        }
        try checkDevice()
        onLocal()
        if LocalModel.enabled && LocalModel.selected == nil { throw LocalFailure("Choose an installed model in Local Model Hub.") }
        guard ready else { throw AppleModel.Failure(key:AppleModel.status) }
        let input = try await prepare(last,source,temporary)
        let compiled = context(.device)
        let history = compiled?.dialogueHistory ?? thread.turns.dropLast().suffix(40).filter { $0.failed != true && !$0.content.isEmpty }
            .map { ($0.role == "user" ? "User: " : "Assistant: ") + $0.inferenceText }
        try Task.checkCancellation()
        prepared?()
        let isSummary = last.content.hasPrefix(L10n.string("intelligence.hybrid_runtime.summarize_this_text", table: .intelligence))
        let mode = isSummary ? "summary" : (voice ? "voice" : "chat")
        _ = try await local(instruction:compiled?.instructions ?? instruction,history:history,prompt:input.text,images:input.images,mode:mode,effort:effort,sampling:compiled?.sampling) { text in
            await snapshot(text)
        }
    }
    private static func prepare(_ turn:LocalTurn,_ source:ChatAttachments?,_ temporary:Bool) async throws -> Input {
        try Input.make(turn,source,temporary:temporary)
    }
}
