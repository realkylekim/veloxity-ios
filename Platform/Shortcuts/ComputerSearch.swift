import AppIntents
import CoreSpotlight
import UniformTypeIdentifiers
import UIKit

/// Computers and their programs in the search of the system. Only their names are there: no addresses, no files, nothing that
/// was done on them. Off in Settings, everything is taken out again.
@MainActor enum ComputerSearch {
    private static let domain = "computers", key = "computer.search"
    static var on:Bool { get { UserDefaults.standard.object(forKey:key) as? Bool ?? true } set { UserDefaults.standard.set(newValue,forKey:key); refresh() } }
    private static func item(_ id:String,_ title:String,_ about:String) -> CSSearchableItem {
        let one = CSSearchableItemAttributeSet(contentType:.item); one.title = title; one.contentDescription = about
        return CSSearchableItem(uniqueIdentifier:id,domainIdentifier:domain,attributeSet:one)
    }
    static func refresh() {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let all = on ? ComputerBook.shared.all.filter { !$0.passing } : []
        var items = all.map { item($0.id.uuidString,$0.name,ComputerAgent.say("Computer")) }
        for computer in all { items += (UserDefaults.standard.dictionary(forKey:names(computer.id)) as? [String:String] ?? [:]).map { item(computer.id.uuidString + "|" + $0.key,$0.value,computer.name) } }
        let made = items
        Task.detached { let index = CSSearchableIndex.default(); try? await index.deleteSearchableItems(withDomainIdentifiers:[domain]); if !made.isEmpty { try? await index.indexSearchableItems(made) } }
    }
    private static func names(_ id:UUID) -> String { "computer.programs." + id.uuidString }
    /// A computer said which programs it has.
    static func learn(_ programs:[SeamProgram],_ id:UUID) {
        let now = Dictionary(programs.prefix(80).map { ($0.id,$0.name) }) { one,_ in one }
        guard !now.isEmpty, now != UserDefaults.standard.dictionary(forKey:names(id)) as? [String:String] else { return }
        UserDefaults.standard.set(now,forKey:names(id)); refresh()
    }
    static func forget(_ id:UUID) { UserDefaults.standard.removeObject(forKey:names(id)); refresh() }
    /// Somebody chose one in the search.
    static func open(_ activity:NSUserActivity) -> Bool {
        guard activity.activityType == CSSearchableItemActionType, let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return false }
        let parts = id.split(separator:"|",maxSplits:1).map(String.init)
        guard let computer = parts.first.flatMap(UUID.init), ComputerBook.shared[computer] != nil else { return false }
        ComputerStage.shared.open(computer,program:parts.count > 1 ? parts[1] : nil)
        return true
    }
}

struct ShortcutComputer:AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name:LocalizedStringResource("Computer",table:"Computer"))
    static let defaultQuery = ShortcutComputers()
    let id:UUID
    let name:String
    var displayRepresentation:DisplayRepresentation { .init(title:"\(name)") }
}
struct ShortcutComputers:EntityStringQuery {
    @MainActor func entities(for ids:[UUID]) async throws -> [ShortcutComputer] { ids.compactMap { id in ComputerBook.shared[id].map { ShortcutComputer(id:id,name:$0.name) } } }
    @MainActor func entities(matching text:String) async throws -> [ShortcutComputer] { try await suggestedEntities().filter { $0.name.localizedStandardContains(text) } }
    @MainActor func suggestedEntities() async throws -> [ShortcutComputer] { ComputerBook.shared.all.map { ShortcutComputer(id:$0.id,name:$0.name) } }
}
struct OpenComputerIntent:AppIntent {
    static let title:LocalizedStringResource = LocalizedStringResource("Open a computer",table:"Computer")
    static let description = IntentDescription(LocalizedStringResource("Opens one of your computers so that you can use it yourself.",table:"Computer"))
    static let openAppWhenRun = true
    static let authenticationPolicy:IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title:LocalizedStringResource("Computer",table:"Computer")) var computer:ShortcutComputer
    static var parameterSummary:some ParameterSummary { Summary("Open \(\.$computer)") }
    @MainActor func perform() async throws -> some IntentResult { ComputerStage.shared.open(computer.id); return .result() }
}
