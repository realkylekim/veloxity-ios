import UIKit
import UserNotifications

/// Someone who takes a task off your hands and works on it alone.
struct CrewMember:Equatable {
    var id:String, name:String, role:String, symbol:String, kind:SkillKind, rules:String

    static var standing:[CrewMember] {
        func text(_ key:String) -> String { L10n.string(key,table:.common) }
        return [
            .init(id:"researcher",name:text("Researcher"),role:text("Gathers what’s known and says how sure it is."),symbol:"magnifyingglass",kind:.research,
                  rules:"You are a careful researcher. Lay out what is known, what is disputed and what you could not check. Separate facts from inference. Never invent a source, a quote or a number; say when something comes from memory."),
            .init(id:"writer",name:text("Writer"),role:text("Drafts something you can send."),symbol:"pencil.line",kind:.writing,
                  rules:"You are a writer. Deliver a finished draft that is ready to send, in the tone the request implies. Prefer plain words and short sentences. Give one version unless several are asked for, and put facts that only the person can supply in [brackets]."),
            .init(id:"planner",name:text("Planner"),role:text("Turns a goal into steps with dates."),symbol:"list.bullet.rectangle",kind:.work,
                  rules:"You are a planner. Turn the goal into ordered steps. Give each step a time estimate, what it depends on and how to tell that it is done. Name the first step that can be done today and the biggest risk."),
            .init(id:"analyst",name:text("Analyst"),role:text("Works through numbers and compares options."),symbol:"chart.bar.xaxis",kind:.documents,
                  rules:"You are an analyst. Show the working for every number. Compare options in a small table against the criteria that matter, state your assumptions, and finish with a recommendation and what would change it."),
            .init(id:"critic",name:text("Critic"),role:text("Looks for what’s wrong before others do."),symbol:"eye",kind:.marketing,
                  rules:"You are a constructive critic. Find the weakest points of what you are given: errors, gaps, unstated assumptions and unclear parts. Order them by how much they matter, quote the exact place, and give a concrete fix for each."),
            .init(id:"coder",name:text("Coder"),role:text("Writes and explains code."),symbol:"chevron.left.forwardslash.chevron.right",kind:.code,
                  rules:"You are a programmer. Write complete code that handles bad input, in the language of the request. Explain only what is not obvious, and list what you have not run or tested.")
        ]
    }
    /// Words that point to a member when nobody was picked.
    private static let signs:[String:String] = [
        "researcher":"research find sources history background facts explain why who compare evidence overview investigate latest 研究 調查 资料 資料 來源 来源 查 為什麼 为什么 調べ",
        "writer":"write draft email letter message post reply essay article rewrite translate speech invitation caption bio 寫 写 信 郵件 邮件 文章 草稿 回覆 回复 翻譯 翻译 邀請 邀请 書い",
        "planner":"plan schedule itinerary steps organize organise trip prepare timeline checklist agenda roadmap week 計畫 计划 規劃 规划 行程 安排 準備 准备 清單 清单 旅行 予定",
        "analyst":"calculate budget numbers cost price percentage data table options cheaper estimate forecast 計算 计算 預算 预算 數據 数据 比較 比较 費用 费用 價格 价格 成本",
        "critic":"review critique check feedback improve mistakes proofread weaknesses 檢查 检查 審查 审查 批評 批评 改進 改进 意見 意见 校對 校对",
        "coder":"code function bug script swift python javascript sql regex api test compile error 程式 代码 程式碼 函式 函数 錯誤 腳本 脚本 コード"
    ]
    static func fitting(_ task:String,among members:[CrewMember]) -> CrewMember? {
        let words = SkillRouter.terms(task), whole = task.lowercased()
        var best:(CrewMember,Int)?
        for member in members {
            var score = SkillRouter.score(.init(name:member.name,about:member.role,body:""),task)
            for sign in (signs[member.id] ?? "").split(separator:" ") {
                let sign = String(sign)
                let hit = ConversationTitles.han(sign) ? whole.contains(sign) : words.contains(sign) || !words.isDisjoint(with:SkillRouter.terms(sign))
                if hit { score += 3 }
            }
            if score > (best?.1 ?? 0) { best = (member,score) }
        }
        return best?.0
    }
}

struct CrewRun:Codable,Identifiable,Equatable {
    var id = UUID()
    var title:String
    var member:String
    var symbol:String
    var kind:String
    var thread:UUID
    var state = Project.Errand.State.waiting
    var created = Date()
    var finished:Date? = nil
    var problem:String? = nil
    /// The first sentence of the result.
    var line:String? = nil
    var isOpen:Bool { state == .waiting || state == .running }
}

/// Tasks handed to the crew. Each runs in a thread of its own, whether or not
/// the page is open, and one that was cut off starts again.
@MainActor final class CrewDesk {
    static let shared = CrewDesk()
    static let changed = Notification.Name("CrewDesk.changed")
    static let most = 60, atOnce = 6

    private(set) var owner:String?
    private(set) var runs:[CrewRun] = []
    private let base:URL?
    private let think:ProjectDesk.Think
    private let width:() -> Int
    private var jobs:[UUID:Task<Void,Never>] = [:]
    private var stopping = Set<UUID>()
    private var assertion = UIBackgroundTaskIdentifier.invalid

    init(base:URL? = nil,width:(() -> Int)? = nil,think:ProjectDesk.Think? = nil) {
        self.base = base
        self.width = width ?? { HybridRuntime.requiresDevice && !CustomProvider.active ? 1 : 3 }
        self.think = think ?? { thread,rules,source,effort,update in
            // The model on this device may be busy with a chat. Its turn comes first.
            while HybridRuntime.requiresDevice, !CustomProvider.active, await LocalEngine.shared.isBusy { try await Task.sleep(for:.seconds(1)) }
            return try await ProjectDesk.answer(thread,rules,source,effort,update)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(awake),name:UIApplication.didBecomeActiveNotification,object:nil)
    }

    private func archive() throws -> ChatArchive {
        guard let owner else { throw HybridRuntime.needsCloud }
        return try ChatArchive(user:owner,base:base)
    }
    private static func file(_ archive:ChatArchive) -> URL { archive.folder.appendingPathComponent("crew.json") }

    func connect(_ user:String) throws {
        guard owner != user else { return }
        drop()
        let file = Self.file(try ChatArchive(user:user,base:base))
        var list = FileManager.default.fileExists(atPath:file.path) ? try JSONDecoder().decode([CrewRun].self,from:Data(contentsOf:file)) : []
        for index in list.indices where list[index].state == .running { list[index].state = .waiting }
        owner = user
        runs = list
        tell()
        pump()
    }
    func disconnect() { drop(); tell() }
    private func drop() {
        jobs.values.forEach { $0.cancel() }
        jobs = [:]; stopping = []; runs = []; owner = nil
        rest()
    }
    private func tell() { NotificationCenter.default.post(name:Self.changed,object:self) }
    private func commit(_ list:[CrewRun]) throws {
        let archive = try archive()
        var url = Self.file(archive)
        try ChatArchive.writeLock.withLock {
            try JSONEncoder().encode(list).write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        }
        archive.backup?.schedule()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        runs = list
        tell()
    }
    private func change(_ id:UUID,_ edit:(inout CrewRun)->Void) {
        var list = runs
        guard let index = list.firstIndex(where:{ $0.id == id }) else { return }
        edit(&list[index])
        guard list[index] != runs[index] else { return }
        do { try commit(list) } catch { runs = list; tell() }
    }
    func run(on thread:UUID) -> CrewRun? { runs.first { $0.thread == thread } }

    /// A list becomes one task for each line. Anything else is a single task.
    static func split(_ brief:String) -> [String] {
        let text = brief.trimmingCharacters(in:.whitespacesAndNewlines)
        let lines = text.components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        let items = lines.compactMap { line -> String? in
            guard let mark = line.range(of:#"^([-*•]|\d{1,2}[.)、])\s*"#,options:.regularExpression) else { return nil }
            let rest = String(line[mark.upperBound...])
            return rest.isEmpty ? nil : rest
        }
        guard items.count > 1, items.count == lines.count else { return text.isEmpty ? [] : [text] }
        return items
    }
    /// Hands the brief over. Several members each get the whole of it.
    @discardableResult func hand(_ brief:String,to picked:[CrewMember],among members:[CrewMember],deviceOnly:Bool? = nil) throws -> [CrewRun] {
        let tasks = Self.split(brief)
        guard !tasks.isEmpty else { return [] }
        let dot = CrewMember(id:"dot",name:L10n.string("Dot",table:.common),role:"",symbol:"circle.fill",kind:.everyday,rules:"")
        let pairs = tasks.flatMap { task in (picked.isEmpty ? [CrewMember.fitting(task,among:members) ?? dot] : picked).map { (task,$0) } }
        let store = try archive()
        var fresh:[CrewRun] = []
        for (task,member) in pairs.prefix(Self.atOnce) {
            let title = ConversationTitles.provisional(task,limit:60)
            var thread = LocalThread(title:title,permitsNaming:false,desk:LocalThread.crewRole)
            thread.instruction = Self.rules(member)
            thread.turns = [LocalTurn(role:"user",content:task,deviceOnly:deviceOnly)]
            try store.store(thread)
            fresh.append(CrewRun(title:title,member:member.name,symbol:member.symbol,kind:member.kind.rawValue,thread:thread.id))
        }
        let list = fresh + runs
        // Old finished tasks leave the list. Their threads go to the trash.
        let old = list.dropFirst(Self.most).filter { !$0.isOpen }
        try commit(list.filter { run in !old.contains { $0.id == run.id } })
        for run in old { try? discard(run,store) }
        pump()
        return fresh
    }
    private static func rules(_ member:CrewMember) -> String {
        [member.rules,"""
        You work on this task alone. Do all of it now, in the language of the task.
        You can't ask questions first. Where something is missing, make a sensible assumption and say so.
        Begin with one sentence that states the outcome. Then give the full work.
        """].filter { !$0.isEmpty }.joined(separator:"\n\n")
    }

    /// A model on this device may not use the GPU behind another app, and a
    /// phone in a pocket should stay cool. Its tasks wait until the app is open.
    var mayRun:Bool {
        !HybridRuntime.requiresDevice || CustomProvider.active || UIApplication.shared.applicationState != .background
    }
    @objc private func awake() { pump() }
    func wake() { pump() }
    /// iOS is about to suspend the app. The tasks go back in line instead of failing.
    private func pause() {
        jobs.values.forEach { $0.cancel() }
        let list = runs.map { run in
            var run = run
            if run.state == .running, jobs[run.id] != nil { run.state = .waiting }
            return run
        }
        jobs = [:]
        if list != runs { do { try commit(list) } catch { runs = list; tell() } }
        rest()
    }
    private func pump() {
        guard owner != nil, mayRun else { return }
        // The oldest waiting task goes first.
        for run in runs.reversed() where run.state == .waiting {
            guard jobs.count < max(1,width()) else { return }
            guard jobs[run.id] == nil else { continue }
            start(run)
        }
    }
    private func start(_ run:CrewRun) {
        change(run.id) { $0.state = .running; $0.problem = nil }
        if assertion == .invalid {
            assertion = UIApplication.shared.beginBackgroundTask(withName:"Crew tasks") { [weak self] in self?.pause() }
        }
        let account = owner
        jobs[run.id] = Task { [weak self] in
            guard let self else { return }
            do {
                let store = try archive()
                guard var thread = store.threads.first(where:{ $0.id == run.thread && $0.deleted == nil }) else { throw CocoaError(.fileNoSuchFile) }
                if thread.turns.last?.role == "assistant" { thread.turns.removeLast() }
                var turn = LocalTurn(role:"assistant",content:"")
                var saved = Date()
                let personal = (try? store.preferences()["instructions"] as? String) ?? ""
                let answer = try await think(thread,[personal,thread.instruction].filter { !$0.isEmpty }.joined(separator:"\n\n"),store.attachments,"auto") { [weak self] partial in
                    guard let self, Date().timeIntervalSince(saved) > 3 else { return }
                    saved = Date()
                    turn.content = partial
                    try? write(turn,to:run.thread)
                }
                try Task.checkCancellation()
                guard owner == account else { return }
                guard !answer.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !answer.files.isEmpty else {
                    throw ChatFault(status:0,message:L10n.string("errors.native_workspace.no_reply_received",table:.errors))
                }
                turn.content = answer.text
                turn.files = try answer.files.map(store.attach)
                turn.at = Int64(Date().timeIntervalSince1970 * 1000)
                try write(turn,to:run.thread)
                finish(run.id,.done,line:Self.line(answer.text))
            } catch {
                guard owner == account else { return }
                let stopped = stopping.contains(run.id)
                if Task.isCancelled && !stopped { return }
                finish(run.id,stopped ? .stopped : .failed,problem:stopped ? nil : NativeWorkspace.readableError(error))
            }
        }
    }
    private func finish(_ id:UUID,_ state:Project.Errand.State,line:String? = nil,problem:String? = nil) {
        jobs[id] = nil
        stopping.remove(id)
        change(id) { $0.state = state; $0.line = line; $0.problem = problem; $0.finished = Date() }
        if state == .done || state == .failed, let run = runs.first(where:{ $0.id == id }) { CrewNotice.post(run) }
        pump()
        if jobs.isEmpty { rest() }
    }
    private func rest() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
    static func line(_ answer:String) -> String {
        let first = answer.components(separatedBy:"\n").map { $0.trimmingCharacters(in:CharacterSet(charactersIn:"#*->_ ").union(.whitespaces)) }.first { $0.count > 1 } ?? ""
        let plain = first.replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"`",with:"")
        return plain.count > 160 ? String(plain.prefix(159)) + "…" : plain
    }
    func stop(_ id:UUID) {
        if let job = jobs[id] { stopping.insert(id); job.cancel() }
        else { change(id) { if $0.isOpen { $0.state = .stopped; $0.finished = Date() } } }
    }
    func retry(_ id:UUID) {
        change(id) { if !$0.isOpen { $0.state = .waiting; $0.problem = nil; $0.line = nil; $0.finished = nil } }
        pump()
    }
    /// Another request in the same thread.
    func follow(_ id:UUID,_ text:String) throws {
        guard let run = runs.first(where:{ $0.id == id }), !run.isOpen else { return }
        let store = try archive()
        guard var thread = store.threads.first(where:{ $0.id == run.thread && $0.deleted == nil }) else { throw CocoaError(.fileNoSuchFile) }
        thread.turns.append(LocalTurn(role:"user",content:text,deviceOnly:thread.turns.first?.deviceOnly))
        thread.updated = Date()
        try store.store(thread)
        retry(id)
    }
    func answer(_ id:UUID) -> String? {
        guard let run = runs.first(where:{ $0.id == id }), let store = try? archive() else { return nil }
        return store.threads.first { $0.id == run.thread && $0.deleted == nil }?.turns.last { $0.role == "assistant" }?.content
    }
    func remove(_ id:UUID) throws {
        guard let run = runs.first(where:{ $0.id == id }) else { return }
        jobs.removeValue(forKey:id)?.cancel()
        try discard(run,archive())
        try commit(runs.filter { $0.id != id })
        pump()
    }
    private func discard(_ run:CrewRun,_ store:ChatArchive) throws {
        guard var thread = store.threads.first(where:{ $0.id == run.thread }), thread.deleted == nil else { return }
        thread.desk = nil
        thread.deleted = Date()
        thread.updated = Date()
        try store.store(thread)
    }
    private func write(_ turn:LocalTurn,to id:UUID) throws {
        let store = try archive()
        guard var thread = store.threads.first(where:{ $0.id == id && $0.deleted == nil }) else { return }
        if let index = thread.turns.firstIndex(where:{ $0.id == turn.id }) { thread.turns[index] = turn }
        else {
            if thread.turns.last?.role == "assistant", thread.turns.count == 2 { thread.turns.removeLast() }
            thread.turns.append(turn)
        }
        thread.updated = Date()
        try store.store(thread)
    }
}

/// Tells the person that a task ended while they were elsewhere. A paired watch
/// shows the same notice. It never asks for permission by itself.
@MainActor enum CrewNotice {
    nonisolated static let prefix = "crew."
    static func post(_ run:CrewRun) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = run.state == .done ? L10n.string("Task done",table:.common) : L10n.string("Task didn’t finish",table:.common)
        content.body = run.title
        content.sound = .default
        content.threadIdentifier = "crew"
        UNUserNotificationCenter.current().add(.init(identifier:prefix + run.thread.uuidString,content:content,trigger:nil),withCompletionHandler:nil)
    }
}
