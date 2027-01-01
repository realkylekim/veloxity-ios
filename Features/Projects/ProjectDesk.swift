import UIKit
import UserNotifications

/// Holds the projects of one account and runs their tasks. The same object
/// serves every window, so a task keeps going while its project is closed.
@MainActor final class ProjectDesk {
    static let shared = ProjectDesk()
    /// Posted after any change to a project or to one of its tasks.
    static let changed = Notification.Name("ProjectDesk.changed")

    struct Answer { var text:String; var files:[DraftFile] = []; var micros = 0 }
    typealias Update = @MainActor (String) -> Void
    typealias Think = @MainActor (LocalThread,String,ChatAttachments,String,@escaping Update) async throws -> Answer

    private(set) var owner:String?
    private(set) var projects:[Project] = []
    private let base:URL?
    private let think:Think
    private let width:() -> Int
    private var jobs:[UUID:Task<Void,Never>] = [:]
    private var stopping = Set<UUID>()
    /// Main conversations that are writing an answer. Results wait for them.
    private var held = Set<UUID>()
    private var letters:[(project:UUID,turn:LocalTurn)] = []
    /// Conversations on screen. Their project does not become unread, and a
    /// task that is being watched saves its text as it grows.
    var watching = Set<UUID>()
    private var assertion = UIBackgroundTaskIdentifier.invalid

    init(base:URL? = nil,width:(() -> Int)? = nil,think:Think? = nil) {
        self.base = base
        // One model on this device answers one request at a time.
        self.width = width ?? { HybridRuntime.requiresDevice && !CustomProvider.active ? 1 : 3 }
        self.think = think ?? Self.answer
    }

    // MARK: Storage

    private func archive() throws -> ChatArchive {
        guard let owner else { throw HybridRuntime.needsCloud }
        return try ChatArchive(user:owner,base:base)
    }
    /// Opens the projects of this account and picks up tasks that were cut off.
    func connect(_ user:String) throws {
        if owner != user {
            jobs.values.forEach { $0.cancel() }
            jobs = [:]; stopping = []; held = []; letters = []; projects = []
            owner = nil
        }
        let store = try ChatArchive(user:user,base:base)
        var list = try ProjectFile.load(in:store)
        let names = try LibraryIndex.load(in:store).names(in:store.threads)
        for name in names where !list.contains(where:{ $0.name == name }) {
            var found = Project(name:name)
            found.pinned = false
            found.lead = store.threads.first { $0.desk == LocalThread.leadRole && $0.project == name && $0.deleted == nil }?.id
            found.touched = store.threads.first { $0.project == name }?.updated ?? found.touched
            list.append(found)
        }
        for index in list.indices {
            for errand in list[index].errands.indices where list[index].errands[errand].state == .running
                && jobs[list[index].errands[errand].id] == nil {
                list[index].errands[errand].state = .waiting
            }
        }
        owner = user
        projects = list
        NotificationCenter.default.post(name:Self.changed,object:self)
        pump()
        wake()
    }
    func disconnect() {
        jobs.values.forEach { $0.cancel() }
        jobs = [:]; stopping = []; held = []; letters = []; projects = []; watching = []
        owner = nil
        NotificationCenter.default.post(name:Self.changed,object:self)
    }
    func project(_ id:UUID) -> Project? { projects.first { $0.id == id } }
    func errand(_ id:UUID) -> (project:Project,errand:Project.Errand)? {
        for project in projects { if let match = project.errands.first(where:{ $0.id == id }) { return (project,match) } }
        return nil
    }
    func isWorking(on thread:UUID) -> Bool {
        projects.contains { $0.errands.contains { $0.thread == thread && $0.isOpen } }
    }

    private func commit(_ list:[Project]) throws {
        try ProjectFile.save(list,in:archive())
        projects = list
        NotificationCenter.default.post(name:Self.changed,object:self)
    }
    func update(_ id:UUID,_ change:(inout Project)->Void) throws {
        var list = projects
        guard let index = list.firstIndex(where:{ $0.id == id }) else { return }
        change(&list[index])
        guard list[index] != projects[index] else { return }
        try commit(list)
    }
    private func change(_ id:UUID,_ edit:(inout Project.Errand)->Void) {
        guard let owner = errand(id)?.project.id else { return }
        try? update(owner) { project in
            guard let index = project.errands.firstIndex(where:{ $0.id == id }) else { return }
            edit(&project.errands[index])
        }
    }

    /// The reason a name cannot be used, or nil.
    func objection(to name:String,except id:UUID? = nil) -> String? {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= Project.limit else { return L10n.string("errors.library.use_1_80_characters_for",table:.errors) }
        guard !projects.contains(where:{ $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            return L10n.string("errors.library.a_project_already_has_this",table:.errors)
        }
        return nil
    }
    @discardableResult func create(_ draft:Project,files:[UUID:DraftFile] = [:],greeting person:String?) throws -> Project {
        var project = draft
        project.name = draft.name.trimmingCharacters(in:.whitespacesAndNewlines)
        if let objection = objection(to:project.name) { throw ChatFault(status:0,message:objection) }
        let store = try archive()
        for index in project.context.indices {
            if let file = files[project.context[index].id] { project.context[index].file = try store.attach(file) }
        }
        let hello = person.map { L10n.format("Hi %@ 👋 welcome to your new project. Give me one thing or a whole list. I’ll split the work into threads and bring the results back here.",table:.common,$0) }
            ?? L10n.string("Hi 👋 welcome to your new project. Give me one thing or a whole list. I’ll split the work into threads and bring the results back here.",table:.common)
        var thread = LocalThread(title:project.name,permitsNaming:false,project:project.name,desk:LocalThread.leadRole)
        thread.turns = [LocalTurn(role:"assistant",content:hello)]
        if project.goal.isEmpty { thread.turns.append(LocalTurn(role:"assistant",content:L10n.string("What would you like to start with?",table:.common))) }
        try store.store(thread)
        project.lead = thread.id
        try name(project.name,replacing:nil,in:store)
        try commit([project] + projects)
        return project
    }
    /// The library keeps the plain list of names that chats are filed under.
    private func name(_ next:String?,replacing old:String?,in store:ChatArchive) throws {
        var library = try LibraryIndex.load(in:store)
        library.projects.removeAll { $0 == old || $0 == next }
        if let next { library.projects.append(next) }
        try library.save(in:store)
    }
    /// Keeps a file for every task of the project to read.
    func add(_ file:DraftFile,to id:UUID) throws {
        guard let project = project(id), project.context.filter({ $0.file != nil }).count < 6, file.bytes.count <= 8 * 1024 * 1024 else {
            throw ChatFault(status:0,message:L10n.string("Up to 6 files, 8 MB each",table:.common))
        }
        let kept = try archive().attach(file)
        try update(id) { $0.context.append(Project.Note(title:file.name,file:kept)) }
    }
    func edit(_ id:UUID,to draft:Project,files:[UUID:DraftFile]) throws {
        guard let old = project(id) else { return }
        var next = draft
        next.name = draft.name.trimmingCharacters(in:.whitespacesAndNewlines)
        if let objection = objection(to:next.name,except:id) { throw ChatFault(status:0,message:objection) }
        let store = try archive()
        for index in next.context.indices {
            if let file = files[next.context[index].id] { next.context[index].file = try store.attach(file) }
        }
        if next.name != old.name {
            if let lead = old.lead, held.contains(lead) { throw ChatFault(status:0,message:L10n.string("Wait for the answer to finish, then rename the project.",table:.common)) }
            for thread in store.threads where thread.project == old.name {
                var moved = thread
                moved.project = next.name
                if thread.id == old.lead { moved.title = next.name }
                moved.updated = Date(timeIntervalSince1970:thread.updated.timeIntervalSince1970 + 0.001)
                try store.store(moved)
            }
            try name(next.name,replacing:old.name,in:store)
        }
        try update(id) { project in
            project.name = next.name; project.icon = next.icon; project.tint = next.tint
            project.goal = next.goal; project.context = next.context
            project.instructions = next.instructions; project.leadModel = next.leadModel; project.taskModel = next.taskModel
            project.place = next.place; project.resumes = next.resumes; project.talks = next.talks
            project.notifies = next.notifies; project.warns = next.warns
        }
    }
    /// The project's own threads go to the trash. Chats that were only filed
    /// under it stay where they are.
    func delete(_ id:UUID) throws {
        guard let project = project(id) else { return }
        for errand in project.errands { jobs.removeValue(forKey:errand.id)?.cancel() }
        letters.removeAll { $0.project == id }
        let store = try archive()
        for thread in store.threads where thread.project == project.name {
            var copy = thread
            copy.project = nil
            if thread.belongsToDesk { copy.desk = nil; copy.deleted = thread.deleted ?? Date() }
            copy.updated = Date()
            try store.store(copy)
        }
        try name(nil,replacing:project.name,in:store)
        try commit(projects.filter { $0.id != id })
        pump()
    }
    /// Projects that began as a folder of chats get their main conversation on
    /// the first visit.
    func lead(of id:UUID) throws -> UUID {
        guard let project = project(id) else { throw CocoaError(.fileNoSuchFile) }
        let store = try archive()
        if let lead = project.lead, store.threads.contains(where:{ $0.id == lead && $0.deleted == nil }) { return lead }
        var thread = LocalThread(title:project.name,permitsNaming:false,project:project.name,desk:LocalThread.leadRole)
        thread.turns = [LocalTurn(role:"assistant",content:L10n.string("What would you like to start with?",table:.common))]
        try store.store(thread)
        try update(id) { $0.lead = thread.id }
        return thread.id
    }
    func chats(in id:UUID) -> [ThreadLink] {
        guard let project = project(id), let store = try? archive() else { return [] }
        return ThreadLink.visible(store.threads.filter { $0.project == project.name })
    }

    // MARK: The lead

    /// Answers a message in the main conversation. Work it hands out starts at once.
    func reply(in id:UUID,thread:LocalThread,personal:String,effort:String,update:@escaping Update) async throws -> (text:String,errands:[UUID]) {
        guard let project = project(id), let last = thread.turns.last else { throw CocoaError(.fileNoSuchFile) }
        let store = try archive()
        var request = thread
        request.turns = Self.alternating(thread.turns)
        request.turns[request.turns.count - 1].files = Self.files(last.files,project)
        let began = Date(), others = projects.filter { $0.id != id && $0.talks == true && $0.archived != true }
        let raw = try await HybridRuntime.$placement.withValue(Self.placement(project,project.leadModel)) {
            try await think(request,Self.leadRules(project,personal,others:project.talks == true ? others.map(\.name) : []),store.attachments,effort) { update(ProjectBrief.shown($0)) }
        }
        try Task.checkCancellation()
        var brief = ProjectBrief(raw.text)
        guard owner != nil, self.project(id) != nil else { throw CancellationError() }
        if brief.words.isEmpty {
            brief.words = brief.jobs.isEmpty ? raw.text : L10n.string("I’m on it. The results will come back here.",table:.common)
        }
        var errands:[Project.Errand] = []
        for job in brief.jobs {
            var task = LocalThread(title:job.title,permitsNaming:false,project:project.name,desk:LocalThread.errandRole)
            task.instruction = Self.taskRules(project)
            task.turns = [LocalTurn(role:"user",content:job.brief,files:Self.files(last.files,project),deviceOnly:last.deviceOnly)]
            try store.store(task)
            errands.append(Project.Errand(title:job.title,thread:task.id))
        }
        try self.update(id) { $0.errands += errands; $0.touched = Date(); $0.spend(began,raw,task:false) }
        if project.talks == true {
            for letter in brief.letters.prefix(3) {
                guard let other = others.first(where:{ $0.name.localizedCaseInsensitiveCompare(letter.to) == .orderedSame }) else { continue }
                _ = try? lead(of:other.id)
                post(LocalTurn(role:"assistant",content:"**" + project.name + "**\n\n" + String(letter.text.prefix(1200))),to:other.id)
            }
        }
        pump()
        return (brief.words,errands.map(\.id))
    }
    private static func files(_ own:[LocalAttachment],_ project:Project) -> [LocalAttachment] {
        var seen = Set<UUID>()
        return Array((own + project.context.compactMap(\.file)).filter { seen.insert($0.id).inserted }.prefix(8))
    }
    /// The greeting and several results in a row are fine on screen. A model
    /// expects the person first and then turns that alternate.
    static func alternating(_ turns:[LocalTurn]) -> [LocalTurn] {
        var result:[LocalTurn] = []
        for turn in turns.drop(while:{ $0.role != "user" }) where turn.failed != true && !turn.excerpt.isEmpty {
            if let last = result.last, last.role == turn.role {
                var joined = turn
                joined.content = [last.content,turn.content].filter { !$0.isEmpty }.joined(separator:"\n\n")
                joined.files = last.files + turn.files
                result[result.count - 1] = joined
            } else { result.append(turn) }
        }
        return result
    }
    private static func background(_ project:Project) -> String {
        var parts:[String] = []
        if !project.goal.isEmpty { parts.append("What the person wants from it: " + String(project.goal.prefix(2000))) }
        var room = 12_000
        for note in project.context {
            guard let text = note.text, room > 0 else { continue }
            let piece = String(text.prefix(min(6000,room)))
            room -= piece.count
            parts.append("Background, for reference only:\n" + piece)
        }
        return parts.joined(separator:"\n\n")
    }
    /// Where this project's work runs. A model that is no longer installed counts as the default.
    static func placement(_ project:Project,_ model:String?) -> HybridRuntime.Placement {
        let chosen = model.flatMap { id in LocalModel.installed.first { $0.digest == id && !$0.invalid && $0.issue == nil && !$0.adapter } }
        return .init(policy:project.place == .device ? .onDeviceOnly : project.place == .cloud ? .cloudOnly : nil,model:project.place == .cloud ? nil : chosen)
    }
    private static func leadRules(_ project:Project,_ personal:String,others:[String]) -> String {
        let state = project.errands.suffix(12).map { "- " + $0.title + " [" + $0.state.rawValue + "]" }.joined(separator:"\n")
        return [personal,"""
        You lead the project "\(project.name)". You talk with the person here, and separate assistants do the work in threads of their own.
        Write in the person's language, in at most three short sentences.
        When the message asks for work, split it into one to \(ProjectBrief.most) tasks that can run at the same time. Nobody working on a task sees the other tasks or this conversation, so each one needs everything it depends on.
        After your sentences, write each task on one line of its own in exactly this form:
        TASK: short title | complete instructions
        For a question or small talk, just answer and write no task line. Ask one question instead when you can't tell what the person wants.
        Never say that a task is finished. The app reports that itself.
        """,project.instructions ?? "",others.isEmpty ? "" : """
        Other projects can receive a note from you: \(others.joined(separator:"; ")).
        Only when the person asks for it, or a result clearly matters there, add a line in exactly this form:
        TELL: project name | the note
        """,background(project),state.isEmpty ? "" : "Tasks so far:\n" + state].filter { !$0.isEmpty }.joined(separator:"\n\n")
    }
    private static func taskRules(_ project:Project) -> String {
        ["""
        You are working on one task of the project "\(project.name)". Do all of it now, in the language of the task.
        You can't ask questions first. Where something is missing, make a sensible assumption and say so.
        Begin with one or two sentences that state the outcome. Then give the full work.
        """,project.instructions ?? "",background(project)].filter { !$0.isEmpty }.joined(separator:"\n\n")
    }

    // MARK: Tasks

    private func pump() {
        guard owner != nil else { return }
        for project in projects {
            for errand in project.errands where errand.state == .waiting && (errand.resumeAt ?? .distantPast) <= Date() {
                guard jobs.count < max(1,width()) else { return }
                guard jobs[errand.id] == nil else { continue }
                start(errand,in:project)
            }
        }
    }
    private var alarm:Task<Void,Never>?
    /// Looks again when the next usage limit is due to have passed.
    private func wake() {
        alarm?.cancel()
        guard let next = projects.flatMap(\.errands).filter({ $0.state == .waiting }).compactMap(\.resumeAt).filter({ $0 > Date() }).min() else { return }
        alarm = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(next.timeIntervalSinceNow + 1)) } catch { return }
            self?.pump()
        }
    }
    private func start(_ errand:Project.Errand,in project:Project) {
        change(errand.id) { $0.state = .running; $0.problem = nil; $0.resumeAt = nil }
        if assertion == .invalid {
            assertion = UIApplication.shared.beginBackgroundTask(withName:"Project tasks") { [weak self] in self?.rest() }
        }
        let account = owner
        jobs[errand.id] = Task { [weak self] in
            guard let self else { return }
            var outcome = Project.Errand.State.done, problem:String?, text = "", limited = false
            let began = Date()
            do {
                let store = try archive()
                guard var thread = store.threads.first(where:{ $0.id == errand.thread && $0.deleted == nil }) else { throw CocoaError(.fileNoSuchFile) }
                // An attempt that was cut off leaves part of an answer behind.
                if thread.turns.last?.role == "assistant" { thread.turns.removeLast() }
                let draft = LocalTurn(role:"assistant",content:"")
                var saved = Date()
                let personal = (try? store.preferences()["instructions"] as? String) ?? ""
                let answer = try await HybridRuntime.$placement.withValue(Self.placement(project,project.taskModel)) {
                    try await think(thread,[personal,thread.instruction].filter { !$0.isEmpty }.joined(separator:"\n\n"),store.attachments,"auto") { [weak self] partial in
                    guard let self, watching.contains(errand.thread), Date().timeIntervalSince(saved) > 1.5 else { return }
                    saved = Date()
                    var turn = draft
                    turn.content = partial
                    try? write(turn,to:errand.thread)
                } }
                try? update(project.id) { $0.spend(began,answer,task:true) }
                try Task.checkCancellation()
                guard owner == account else { return }
                guard !answer.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !answer.files.isEmpty else {
                    throw ChatFault(status:0,message:L10n.string("errors.native_workspace.no_reply_received",table:.errors))
                }
                var turn = draft
                turn.content = answer.text
                turn.files = try answer.files.map(store.attach)
                turn.at = Int64(Date().timeIntervalSince1970 * 1000)
                try write(turn,to:errand.thread)
                text = answer.text
            } catch {
                guard owner == account else { return }
                let stopped = stopping.contains(errand.id)
                // The account changed or the project went away.
                if Task.isCancelled && !stopped { return }
                outcome = stopped ? .stopped : .failed
                if !stopped {
                    problem = NativeWorkspace.readableError(error)
                    limited = (error as? ChatFault)?.status == 429 && self.project(project.id)?.resumes == true
                }
            }
            if limited {
                jobs[errand.id] = nil
                change(errand.id) { $0.state = .waiting; $0.problem = problem; $0.resumeAt = Date().addingTimeInterval(15 * 60) }
                wake()
                if jobs.isEmpty { rest() }
                return
            }
            finish(errand,in:project.id,outcome,problem,text)
        }
    }
    private func finish(_ errand:Project.Errand,in id:UUID,_ outcome:Project.Errand.State,_ problem:String?,_ text:String) {
        jobs[errand.id] = nil
        stopping.remove(errand.id)
        change(errand.id) { $0.state = outcome; $0.problem = problem }
        if let project = project(id), outcome == .done && project.notifies == true || outcome == .failed && project.warns == true { announce(errand,project,outcome,problem) }
        switch outcome {
        case .done:
            post(LocalTurn(role:"assistant",content:"**" + errand.title + "**\n\n" + ProjectBrief.digest(text),errands:[errand.id]),to:id)
        case .failed:
            post(LocalTurn(role:"assistant",content:L10n.format("“%@” didn’t finish.",table:.common,errand.title) + (problem.map { " " + $0 } ?? ""),errands:[errand.id]),to:id)
        default: break
        }
        pump()
        if jobs.isEmpty { rest() }
    }
    /// Told only when the project is not on screen.
    private func announce(_ errand:Project.Errand,_ project:Project,_ outcome:Project.Errand.State,_ problem:String?) {
        let open = project.lead.map(watching.contains) == true || watching.contains(errand.thread)
        guard !(open && UIApplication.shared.applicationState == .active) else { return }
        let content = UNMutableNotificationContent()
        content.title = project.name
        content.body = outcome == .done ? errand.title : L10n.format("“%@” didn’t finish.",table:.common,errand.title)
        content.threadIdentifier = project.id.uuidString
        UNUserNotificationCenter.current().add(.init(identifier:"project." + errand.id.uuidString,content:content,trigger:nil),withCompletionHandler:nil)
    }
    private func rest() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
    func stop(_ id:UUID) {
        if let job = jobs[id] { stopping.insert(id); job.cancel() }
        else { change(id) { if $0.isOpen { $0.state = .stopped } } }
    }
    func retry(_ id:UUID) {
        change(id) { if !$0.isOpen || $0.resumeAt != nil { $0.state = .waiting; $0.problem = nil; $0.resumeAt = nil } }
        pump()
    }

    /// Adds the turn, or fills it in when it is already there.
    private func write(_ turn:LocalTurn,to id:UUID) throws {
        let store = try archive()
        guard var thread = store.threads.first(where:{ $0.id == id && $0.deleted == nil }) else { return }
        if let index = thread.turns.firstIndex(where:{ $0.id == turn.id }) { thread.turns[index] = turn }
        else {
            if thread.desk == LocalThread.errandRole, thread.turns.last?.role == "assistant", thread.turns.count == 2 { thread.turns.removeLast() }
            thread.turns.append(turn)
        }
        thread.updated = Date()
        try store.store(thread)
    }
    private func post(_ turn:LocalTurn,to id:UUID) {
        letters.append((id,turn))
        deliver()
    }
    private func deliver() {
        for letter in letters {
            guard let project = project(letter.project), let lead = project.lead else { continue }
            guard !held.contains(lead) else { continue }
            do { try write(letter.turn,to:lead) } catch { continue }
            letters.removeAll { $0.turn.id == letter.turn.id }
            try? update(project.id) { $0.touched = Date(); if !watching.contains(lead) { $0.unread = true } }
        }
    }
    /// The main conversation is writing, or has just stopped.
    func hold(_ thread:UUID,_ writing:Bool) {
        if writing { held.insert(thread); return }
        guard held.remove(thread) != nil else { return }
        // The room saves its own answer first, later in this same turn.
        Task { [weak self] in self?.deliver() }
    }

    // MARK: Model

    private final class Draft { var text = ""; var files:[DraftFile] = []; var micros = 0 }
    static func answer(_ thread:LocalThread,_ rules:String,_ source:ChatAttachments,_ effort:String,_ update:@escaping Update) async throws -> Answer {
        let draft = Draft()
        let agent = AgentKit.session(asking:thread.turns.last?.content ?? "",effort:effort)
        try await AgentRuntime.$session.withValue(agent) { try await HybridRuntime.reply(api:ChatAPI(),thread:thread,instruction:rules,temporary:false,source:source,effort:effort,onLocal:{},snapshot:{ text in
            draft.text = text
            update(text)
        }) { event in
            if let delta = ((event["choices"] as? [Object])?.first?["delta"] as? Object)?["content"] as? String, !delta.isEmpty {
                draft.text += delta
                update(draft.text)
            }
            if let cost = (event["usage"] as? Object)?["cost_micros"] as? Int { draft.micros = max(draft.micros,cost) }
            if let file = event["file"] as? Object, let name = file["name"] as? String, let encoded = file["data"] as? String, let bytes = Data(base64Encoded:encoded) {
                draft.files.append(DraftFile(name:name,mime:file["mediaType"] as? String ?? "application/octet-stream",bytes:bytes))
            }
        } }
        if let notice = await agent?.researchNotice { draft.text += "\n\n" + notice }
        return Answer(text:draft.text,files:draft.files,micros:draft.micros)
    }
}
