import UIKit

/// Tasks handed over from the wrist run on the same desk as the ones from the
/// phone, so they work without an account and show up in Subagents.
@MainActor enum WristDesk {
    /// A lost reply makes the watch send again. The same key never runs twice.
    private static var taken:[(UUID,String)] = []
    private static func remember(_ key:UUID,_ id:String) {
        taken.append((key,id))
        if taken.count > 40 { taken.removeFirst(taken.count - 40) }
    }

    static func handle(_ request:WristRequest,desk:CrewDesk = .shared,owner:(()async throws -> String)? = nil) async -> WristReply {
        do {
            if desk.owner == nil {
                let id:String
                if let owner { id = try await owner() } else { id = try await HybridRuntime.archiveID(ChatAPI()) }
                if desk.owner == nil { try desk.connect(id) }
            }
        } catch { return .init(error:"login") }
        switch request {
        case .desk:
            desk.wake()
            return list(desk)
        case let .hand(raw,key):
            if let known = taken.first(where:{ $0.0 == key }) { return .init(receipt:known.1) }
            guard let text = trimmed(raw) else { return .init(error:"invalid") }
            guard let run = try? desk.hand(text,to:[],among:CrewMember.standing).first else { return .init(error:"unavailable") }
            remember(key,run.id.uuidString)
            var reply = list(desk)
            reply.receipt = run.id.uuidString
            return reply
        case let .answer(id,offset):
            guard let uuid = UUID(uuidString:id), let run = desk.runs.first(where:{ $0.id == uuid }) else { return .init(error:"missing") }
            guard run.state == .done else { return .init(tasks:[task(run)],text:run.problem) }
            var page = WristReply.page(desk.answer(uuid) ?? "",offset:offset)
            page.tasks = [task(run)]
            return page
        case let .act(id,action):
            guard let uuid = UUID(uuidString:id), desk.runs.contains(where:{ $0.id == uuid }) else { return .init(error:"missing") }
            switch action {
            case "stop": desk.stop(uuid)
            case "retry": desk.retry(uuid)
            default: return .init(error:"invalid")
            }
            var reply = list(desk)
            reply.receipt = id
            return reply
        case let .follow(id,raw,key):
            if let known = taken.first(where:{ $0.0 == key }) { return .init(receipt:known.1) }
            guard let uuid = UUID(uuidString:id), let run = desk.runs.first(where:{ $0.id == uuid }) else { return .init(error:"missing") }
            guard !run.isOpen, let text = trimmed(raw) else { return .init(error:"invalid") }
            do { try desk.follow(uuid,text) } catch { return .init(error:"missing") }
            remember(key,id)
            var reply = list(desk)
            reply.receipt = id
            return reply
        default: return .init(error:"invalid")
        }
    }
    private static func trimmed(_ raw:String) -> String? {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        return text.isEmpty || text.utf16.count > 3000 ? nil : text
    }
    private static func list(_ desk:CrewDesk) -> WristReply {
        let runs = desk.runs.filter(\.isOpen) + desk.runs.filter { !$0.isOpen }
        return .init(tasks:runs.prefix(12).map(task),held:!desk.mayRun && desk.runs.contains(where:\.isOpen))
    }
    private static func task(_ run:CrewRun) -> WristTask {
        // One character can hold thousands of scalars, so bytes are bounded too.
        func short(_ text:String,_ limit:Int) -> String {
            let cut = String(text.prefix(limit))
            return cut.utf8.count <= limit * 6 ? cut : String(decoding:cut.utf8.prefix(limit * 6),as:UTF8.self)
        }
        return .init(id:run.id.uuidString,title:short(run.title,80),who:short(run.member,40),state:run.state.rawValue,
                     line:run.line.map { short($0,160) },date:run.finished ?? run.created)
    }
}
