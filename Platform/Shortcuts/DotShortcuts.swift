import AppIntents
import Foundation

/// Do not donate memory, work history or supplied reference material to Siri.
struct ShortcutDot: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name:"Dot")
    static let defaultQuery = ShortcutDotQuery()
    let id:String
    let name:String
    var displayRepresentation:DisplayRepresentation { .init(title:"\(name)") }
}

struct ShortcutDotQuery:EntityStringQuery {
    func entities(for identifiers:[String]) async throws -> [ShortcutDot] {
        let available = try await suggestedEntities()
        return identifiers.compactMap { id in available.first { $0.id == id } }
    }

    func entities(matching string:String) async throws -> [ShortcutDot] {
        let available = try await suggestedEntities()
        let exact = available.filter { $0.name.localizedCaseInsensitiveCompare(string) == .orderedSame }
        return exact.isEmpty ? available.filter { $0.name.localizedStandardContains(string) } : exact
    }

    func suggestedEntities() async throws -> [ShortcutDot] {
        guard IntelligencePolicy.current != .onDeviceOnly else { return [] }
        do {
            return try await DotCommand.workspace().dots.filter(\.enabled).map { .init(id:$0.id,name:$0.name) }
        } catch is URLError {
            // Network errors can carry NWPath, which AppIntents cannot encode over XPC.
            return []
        } catch let fault as ChatFault where fault.status == 401 {
            // An expired session must not leave old Dot names in Siri suggestions.
            return []
        }
    }
}

struct DotCommand {
    let dot:ShortcutDot
    let task:String
    static func workspace(api:ChatAPI = ChatAPI()) async throws -> StudioSnapshot {
        try requireCloud()
        return try StudioSnapshot.parse(await api.json("dots"))
    }
    private static func requireCloud() throws {
        guard IntelligencePolicy.current != .onDeviceOnly else {
            throw ChatFault(status: 0, message: L10n.string("errors.dot_shortcuts.dot_tasks_need_cloud_access", table: .errors))
        }
    }
    private static func validate(_ text:String) throws -> String {
        let task = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !task.isEmpty && task.utf16.count <= 3000 else {
            throw ChatFault(status:400,message:L10n.string("errors.dot_shortcuts.enter_a_task_of_up", table: .errors))
        }
        return task
    }
    static func parse(_ input:String,among dots:[ShortcutDot]) throws -> DotCommand {
        let phrase = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let separators = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn:",，、:："))
        let matches:[(ShortcutDot,String)] = dots.compactMap { dot in
            guard let match = phrase.range(of:dot.name,options:[.caseInsensitive,.anchored]),
                  let next = phrase[match.upperBound...].unicodeScalars.first,
                  separators.contains(next) else { return nil }
            let tail = phrase[match.upperBound...].unicodeScalars.drop(while:separators.contains)
            return (dot,String(tail))
        }.sorted { $0.0.name.count > $1.0.name.count }
        guard let first = matches.first,
              matches.dropFirst().first?.0.name.count != first.0.name.count else {
            throw ChatFault(status:400,message:L10n.string("errors.dot_shortcuts.start_with_one_unique_dot", table: .errors))
        }
        return DotCommand(dot:first.0,task:try validate(first.1))
    }

    func send(api:ChatAPI = ChatAPI(),requestID:UUID = UUID(),conversationID:UUID? = nil) async throws -> String {
        try Self.requireCloud()
        var body:Object = ["requestId":requestID.uuidString,"dotId":dot.id,"task":try Self.validate(task)]
        if let conversationID { body["conversationId"] = conversationID.uuidString }
        let receipt = try await api.json("dots/runs","POST",body)
        guard let id = receipt["id"] as? String, UUID(uuidString:id) != nil else {
            throw ChatFault(status:502,message:L10n.string("errors.dot_shortcuts.check_dot_studio_before_retrying", table: .errors))
        }
        return id
    }
}

struct AskDotIntent:AppIntent {
    static let title:LocalizedStringResource = "Ask a Dot"
    static let description = IntentDescription("Assign work to a Dot in Veloxity. Model usage may incur charges.")
    static let authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Dot") var dot:ShortcutDot
    @Parameter(title:"Task", requestValueDialog:"What should your Dot do?") var task:String
    static var parameterSummary:some ParameterSummary {
        Summary("Ask \(\.$dot) to \(\.$task)")
    }
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let id = try await DotCommand(dot:dot,task:task).send()
        return .result(value:id,dialog:"\(dot.name) received your task.")
    }
}

/// Useful for Dictate Text, the Action button, and a single utterance with a name.
struct DispatchDotIntent:AppIntent {
    static let title:LocalizedStringResource = "Give a Dot a task"
    static let description = IntentDescription("Say the Dot’s name followed by the task. Model usage may incur charges.")
    static let authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Name and task", requestValueDialog:"Say the Dot’s name, then the task.") var command:String
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let roster = try await DotCommand.workspace().dots.filter(\.enabled)
        let request = try DotCommand.parse(command,among:roster.map { ShortcutDot(id:$0.id,name:$0.name) })
        let id = try await request.send()
        return .result(value:id,dialog:"\(request.dot.name) received your task.")
    }
}

struct DotProgressIntent:AppIntent {
    static let title:LocalizedStringResource = "Check Dot progress"
    static let authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Dot") var dot:ShortcutDot
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let workspace = try await DotCommand.workspace()
        guard workspace.dots.contains(where:{ $0.id == dot.id && $0.enabled }) else {
            throw ChatFault(status:404,message:L10n.string("errors.dot_calls.dot_unavailable", table: .errors))
        }
        let runs = workspace.runs(for:.dot(dot.id))
        let active = runs.filter { !StudioRun.actions($0.status).isEmpty }
        if let run = (active.isEmpty ? runs : active).first {
            let state = run.statusLabel
            return .result(value:state,dialog:"\(dot.name) · \(state)")
        }
        return .result(value:L10n.string("No tasks", table: .common),dialog:"\(dot.name) has no tasks yet.")
    }
}

private enum LocalShortcut {
    static func run(_ input: String, summarizing: Bool) async throws -> String {
        guard IntelligencePolicy.current != .cloudOnly else {
            throw ChatFault(status: 0, message: L10n.string("errors.dot_shortcuts.choose_automatic_or_on_device", table: .errors))
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ChatFault(status: 400, message: L10n.string("errors.dot_shortcuts.enter_text_to_continue", table: .errors)) }
        let instruction = summarizing
            ? "Summarize the text below."
            : "You are \(BotProfile.current.name)."
        return try await HybridRuntime.local(instruction: instruction, history: [], prompt: text, images: [],
                                             mode: summarizing ? "summary" : "chat", update: { _ in })
    }
}

struct LocalAskIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask on Device"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Question", requestValueDialog: "What would you like to ask?") var question: String
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let response = try await LocalShortcut.run(question, summarizing: false)
        return .result(value: response, dialog: "\(response)")
    }
}

struct LocalSummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Summarize on Device"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Text", requestValueDialog: "What text should I summarize?") var text: String
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let summary = try await LocalShortcut.run(text, summarizing: true)
        return .result(value: summary, dialog: "\(summary)")
    }
}

struct VeloxityShortcuts:AppShortcutsProvider {
    static func refresh() { updateAppShortcutParameters() }
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LocalAskIntent(), phrases: [
            "Ask \(.applicationName) on device"
        ], shortTitle: "Ask on Device", systemImageName: "brain")
        AppShortcut(intent: LocalSummaryIntent(), phrases: [
            "Summarize on device with \(.applicationName)"
        ], shortTitle: "Summarize on Device", systemImageName: "text.alignleft")
        AppShortcut(intent:AskDotIntent(),phrases:[
            "Ask \(\.$dot) in \(.applicationName)",
            "Give \(\.$dot) a task in \(.applicationName)"
        ],shortTitle:"Ask a Dot",systemImageName:"waveform")
        AppShortcut(intent:DispatchDotIntent(),phrases:[
            "Assign a task in \(.applicationName)"
        ],shortTitle:"Give a Dot a task",systemImageName:"text.bubble")
        AppShortcut(intent:DotProgressIntent(),phrases:[
            "Check \(\.$dot) in \(.applicationName)"
        ],shortTitle:"Check Dot progress",systemImageName:"checklist")
        AppShortcut(
            intent: LogWaterIntent(),
            phrases: [
                "Log water in \(.applicationName)",
                "Add water with \(.applicationName)",
            ],
            shortTitle: "Log Water",
            systemImageName: "drop.fill"
        )
        AppShortcut(
            intent: CaloriesTodayIntent(),
            phrases: [
                "How many calories in \(.applicationName)",
                "Calories today in \(.applicationName)",
            ],
            shortTitle: "Calories Today",
            systemImageName: "fork.knife"
        )
        AppShortcut(
            intent: NextMealIntent(),
            phrases: [
                "What's my next meal in \(.applicationName)",
                "Next meal in \(.applicationName)",
            ],
            shortTitle: "Next Meal",
            systemImageName: "calendar"
        )
        AppShortcut(
            intent: SuggestMealIntent(),
            phrases: [
                "Suggest a meal with \(.applicationName)",
                "What should I eat in \(.applicationName)",
            ],
            shortTitle: "Suggest a Meal",
            systemImageName: "sparkles"
        )
    }
}
