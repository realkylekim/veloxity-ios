import WatchConnectivity
import Speech
import UIKit

/// Dot commands and tasks are live, paired requests only. The separate health channel
/// accepts only local, timestamped water pours for deferred delivery.
final class WatchRelay:NSObject, WCSessionDelegate {
    static let shared = WatchRelay()
    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated, let snapshot = OxygenStore.loadSnapshot() {
            push(snapshot)
        }
    }

    func push(_ snapshot: OxygenDaySnapshot) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        try? session.updateApplicationContext([WatchCommand.snapshot: data])
    }

    private static func waterSip(_ message: [String: Any]) -> WaterSip? {
        guard message[WatchCommand.action] as? String == WatchCommand.logWater,
              let data = message[WatchCommand.sip] as? Data, data.count < 1024,
              let sip = try? JSONDecoder().decode(WaterSip.self, from: data),
              sip.milliliters == WatchCommand.defaultMilliliters,
              sip.timestamp <= Date().addingTimeInterval(300) else { return nil }
        return sip
    }

    @MainActor private static func log(_ sip: WaterSip) {
        // A lost acknowledgement may result in both live and queued delivery.
        OxygenStore.addWater(milliliters: sip.milliliters, at: sip.timestamp, id: sip.id)
        DietLibrary.shared.reloadFromStoreAndPublish()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        let sip = Self.waterSip(message)
        guard sip != nil || message[WatchCommand.action] as? String == WatchCommand.refresh else {
            replyHandler([:])
            return
        }
        Task { @MainActor in
            if let sip { Self.log(sip) }
            guard let context = OxygenModels.container?.mainContext else {
                replyHandler([:])
                return
            }
            let snapshot = OxygenPublisher.makeSnapshot(context: context)
            guard let data = try? JSONEncoder().encode(snapshot) else {
                replyHandler([:])
                return
            }
            replyHandler([WatchCommand.snapshot: data])
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let sip = Self.waterSip(userInfo) else { return }
        Task { @MainActor in Self.log(sip) }
    }

    func sessionDidBecomeInactive(_ session:WCSession) {}
    func sessionDidDeactivate(_ session:WCSession) { session.activate() }
    func session(_ session:WCSession,didReceiveMessageData data:Data,replyHandler:@escaping (Data)->Void) {
        Task {
            let payload:WristReply
            do {
                let request = try WristRequest.decode(data)
                payload = try await Self.handle(request)
            } catch let fault as ChatFault {
                payload = .init(error:Self.failureCode(status:fault.status))
            } catch {
                payload = .init(error:"unavailable")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let encoded = try? encoder.encode(payload)
            if let encoded,encoded.count < 60_000 { replyHandler(encoded) }
            else { replyHandler((try? JSONEncoder().encode(WristReply(error:"size"))) ?? Data()) }
        }
    }

    static func failureCode(status:Int) -> String {
        switch status {
        case 401: return "login"
        case 403,451: return "denied"
        case 404: return "missing"
        default: return "unavailable"
        }
    }

    private static func localReplies(_ threads:[LocalThread]) -> [(LocalTurn,Date)] {
        threads.filter { $0.bot == true && $0.locked != true && $0.archived != true && $0.deleted == nil }
            .sorted { $0.updated > $1.updated }.prefix(10).flatMap { thread in
                thread.turns.reversed().filter {
                    $0.role == "assistant" && !$0.content.isEmpty && $0.failed != true
                }.prefix(10).map { ($0,$0.at.map { Date(timeIntervalSince1970:Double($0)/1000) } ?? thread.updated) }
            }
    }

    // Bound arbitrary strings, including long grapheme clusters, before encoding.
    private static func excerpt(_ text:String,limit:Int = 96) -> String {
        var result = ""
        for character in text.prefix(limit) {
            let next = String(character)
            guard result.utf8.count + next.utf8.count <= 384 else { break }
            if character.isNewline || character == "\t" { result.append("\n") }
            else if !next.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) }) {
                result.append(character)
            }
        }
        if result.utf8.count < text.utf8.count { result.append("…") }
        return result
    }

    private static func isIndividual(_ run:StudioRun,dot:String) -> Bool {
        run.dotId == dot && run.groupId == nil && (run.participantIds?.allSatisfy { $0 == dot } ?? true)
    }

    private static func summary(_ run:StudioRun,dot:String,date:Date?) -> WristMessage {
        let display = run.displayTask
        let marker = "\nCurrent request:\n"
        let request: String
        if display.hasPrefix("Earlier voice exchanges (context only):"), let boundary = display.range(of:marker,options:.backwards) {
            request = String(display[boundary.upperBound...])
        } else { request = display }
        return .init(id:run.id,dot:dot,text:excerpt(request),status:run.status,date:date,steps:run.steps)
    }

    private static let visibleEvents:Set<String> = [
        "queued","started","pause","resume","intervene","cancel","recovered","evidence","tools",
        "discovery","lookup","plugin","retry","work","final","completed","failed"
    ]

    static func activity(_ run:StudioRun,dot:String) -> WristReply {
        guard isIndividual(run,dot:dot) else { return .init(error:"missing") }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ value:String?) -> Date? {
            value.flatMap { full.date(from:$0) ?? plain.date(from:$0) }
        }
        let message = summary(run,dot:dot,date:date(run.updatedAt))
        // A task trace includes intermediate inference, tools and intervention bodies.
        // Emit stage identifiers only, plus discoveries scoped to this one Dot.
        let events = (run.events ?? []).suffix(60).compactMap { event -> WristEvent? in
            guard visibleEvents.contains(event.type),event.dotId == nil || event.dotId == dot else { return nil }
            let text = event.type == "discovery" && event.dotId == dot ? event.text.map { excerpt($0,limit:220) } : nil
            return WristEvent(type:event.type,date:date(event.createdAt),text:text)
        }
        return WristReply(messages:[message],events:events)
    }

    private static func individualRun(_ id:String,dot:String,api:ChatAPI) async throws -> StudioRun? {
        guard UUID(uuidString:id) != nil, UUID(uuidString:dot) != nil else { return nil }
        let data = try await api.checked(api.request("dots/runs/" + id))
        let run = try JSONDecoder().decode(StudioRun.self,from:data)
        return run.id == id && isIndividual(run,dot:dot) ? run : nil
    }

    // Cache only rendered character artwork. Dot ID deterministically selects the
    // bundled character and dye. No task, user name or authentication is cached.
    private static let portraits:NSCache<NSString,NSData> = {
        let cache = NSCache<NSString,NSData>()
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    private static func portrait(_ dot:StudioDot,pixels:Int) async -> Data? {
        let key = "\(dot.id)-\(pixels)" as NSString
        if let cached = portraits.object(forKey:key) { return cached as Data }
        let image = await MainActor.run {
            dot.portrait(CGFloat(pixels) / UIGraphicsImageRendererFormat.default().scale)
        }
        guard let data = image.pngData() else { return nil }
        portraits.setObject(data as NSData,forKey:key,cost:data.count)
        return data
    }

    static func inbox(_ workspace:StudioSnapshot,threads:[LocalThread]) -> WristReply {
        let dots = workspace.dots.map { WristDot(id:$0.id,name:$0.name,enabled:$0.enabled) }
        let ids = Set(dots.map(\.id))
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var messages:[WristMessage] = []
        for run in workspace.runs {
            guard let dot = run.dotId,ids.contains(dot),isIndividual(run,dot:dot) else { continue }
            let date = run.updatedAt.flatMap { full.date(from:$0) ?? plain.date(from:$0) }
            messages.append(summary(run,dot:dot,date:date))
        }
        for (turn,date) in localReplies(threads).prefix(10) {
            messages.append(.init(id:turn.id.uuidString,dot:"local",text:excerpt(turn.content),status:"completed",date:date))
        }
        messages.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        // Recent completed tasks must not push older active runs off the watch.
        let open = messages.filter { $0.control != nil }
        let recent = messages.filter { $0.control == nil }
        return WristReply(dots:dots,messages:Array((open + recent).prefix(40)))
    }

    static func handle(_ request:WristRequest,api:ChatAPI = ChatAPI()) async throws -> WristReply {
        switch request {
        case .desk,.hand,.answer,.act,.follow: return await WristDesk.handle(request)
        default: break
        }
        guard IntelligencePolicy.current != .onDeviceOnly else { return .init(error:"offline") }
        guard let owner = Service.accountID(try await api.json("auth/me")) else { return .init(error:"login") }
        switch request {
        case let .transcribe(audio,locale):
            guard !audio.isEmpty, audio.count <= 60_000, locale.utf8.count <= 100 else { return .init(error:"invalid") }
            do {
                let text = try await WatchVoice.transcribe(audio,locale:locale)
                return .init(text:text)
            } catch {
                return .init(error:SFSpeechRecognizer.authorizationStatus() == .authorized ? "silent" : "speech")
            }
        case let .portrait(id):
            guard UUID(uuidString:id) != nil,
                  let dot = try await DotCommand.workspace(api:api).dots.first(where:{ $0.id == id }) else {
                return .init(error:"missing")
            }
            for pixels in [184,164,144,120,96] {
                guard let image = await portrait(dot,pixels:pixels),image.count <= 43_000 else { continue }
                return .init(dots:[WristDot(id:dot.id,name:dot.name,enabled:dot.enabled,portrait:image)])
            }
            return .init(error:"size")
        case let .activity(dot,id):
            guard let run = try await individualRun(id,dot:dot,api:api) else { return .init(error:"missing") }
            return activity(run,dot:dot)
        case let .control(dot,id,action):
            guard ["pause","resume"].contains(action),
                  let run = try await individualRun(id,dot:dot,api:api),
                  summary(run,dot:dot,date:nil).control == action else { return .init(error:"invalid") }
            let response = try await api.json("dots/runs/" + id + "/" + action,"POST",[:])
            guard response["id"] as? String == id else { return .init(error:"missing") }
            return .init(receipt:id)
        case .inbox:
            let workspace = try await DotCommand.workspace(api:api)
            let local = (try? ChatArchive(user:owner).threads) ?? []
            var reply = inbox(workspace,threads:local)
            // Read a bounded number of results on demand. The general list endpoint
            // intentionally never includes reply bodies.
            var seen = Set<String>()
            let picks = reply.messages.filter { $0.dot != "local" && seen.insert($0.dot).inserted && $0.status == "completed" }
            await withTaskGroup(of:(String,String?).self) { group in
                for message in picks.prefix(3) {
                    group.addTask {
                        guard let run = try? await individualRun(message.id,dot:message.dot,api:api),
                              let body = run.result else {
                            return (message.id,nil)
                        }
                        return (message.id,excerpt(body))
                    }
                }
                for await (id,preview) in group {
                    if let index = reply.messages.firstIndex(where:{ $0.id == id }) { reply.messages[index].preview = preview }
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            var remaining = 58_000 - (try encoder.encode(reply)).count
            for (index,dot) in workspace.dots.enumerated() where remaining > 1024 {
                let budget = remaining / max(1,workspace.dots.count - index)
                let sizes = budget > 9000 ? [64,40,28] : budget > 3500 ? [40,28,20] : [24,18]
                for pixels in sizes {
                    guard let image = await portrait(dot,pixels:pixels) else { continue }
                    let bytes = 4 * ((image.count + 2) / 3) + 16
                    guard bytes < budget else { continue }
                    reply.dots[index].portrait = image
                    remaining -= bytes
                    break
                }
            }
            return reply
        case .desk,.hand,.answer,.act,.follow: return .init(error:"invalid")
        case let .read(dot,id,offset):
            guard UUID(uuidString:id) != nil else { return .init(error:"missing") }
            if dot == "local" {
                let replies = localReplies(try ChatArchive(user:owner).threads)
                guard let turn = replies.first(where:{ $0.0.id.uuidString == id })?.0 else { return .init(error:"missing") }
                return .page(turn.content,offset:offset)
            }
            guard let run = try await individualRun(id,dot:dot,api:api) else { return .init(error:"missing") }
            guard let answer = run.result,!answer.isEmpty else {
                let status = run.status
                return .init(error:["failed","cancelled"].contains(status) ? status : "pending")
            }
            return .page(answer,offset:offset)
        case .send:
            let workspace = try await DotCommand.workspace(api:api)
            let dots = workspace.dots.map { WristDot(id:$0.id,name:$0.name,enabled:$0.enabled) }
            guard let command = request.instruction(in:dots) else { return .init(error:"invalid") }
            let destination = ShortcutDot(id:command.dot.id,name:command.dot.name)
            let receipt = try await DotCommand(dot:destination,task:command.text).send(api:api,requestID:command.key)
            return .init(receipt:receipt)
        }
    }
}
