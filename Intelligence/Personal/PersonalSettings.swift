import Foundation

/// The kinds of personal data. Each has its own switch and starts closed.
enum PersonalSource:String,Codable,CaseIterable,Sendable,Identifiable {
    case photos, calendar, reminders, contacts, health, location, motion, weather, maps, documents, music, home, notifications, memory
    var id:String { rawValue }
    /// Some data can be changed as well as read.
    var writes:Bool { [.calendar,.reminders,.music,.home,.notifications,.memory].contains(self) }
    /// Kept in an index on this device.
    var indexed:Bool { [.photos,.calendar,.reminders,.contacts,.documents,.memory].contains(self) }
    var modes:[AgentAccess] { writes ? AgentAccess.allCases : [.disabled,.read] }
    var first:AgentAccess { writes ? .ask : .read }
}

/// Everything the person decides. Nothing here is personal data itself.
struct PersonalSettings:Codable,Equatable,Sendable {
    var on = false
    private(set) var access:[String:AgentAccess] = [:]
    /// What a Dot other than the main one may use. No entry means nothing.
    var dots:[String:Set<String>] = [:]
    var photos = Photos()
    var ahead = Ahead()
    var rules = Rules()
    /// Services that may receive a kind of data without asking again.
    var cloud:[String:Set<String>] = [:]
    var background = true
    /// Whether lasting facts may be suggested for memory.
    var learns = true

    struct Photos:Codable,Equatable,Sendable {
        /// Empty means every album.
        var albums:[String] = []
        var excluded:[String] = []
        var since:Date?
        var until:Date?
        var hidden = false
        var sensitive = false
        var videos = true
        var paused = false
    }
    struct Ahead:Codable,Equatable,Sendable {
        var on = false
        var morning = true, evening = false, weekly = false
        var reminders = true, suggestions = true, planning = true
        var morningAt = 8 * 60, eveningAt = 21 * 60
        var quietFrom = 22 * 60, quietTo = 7 * 60 + 30
        var daily = 3
        /// 0 quiet, 1 balanced, 2 eager.
        var reach = 1
    }
    struct Rules:Codable,Equatable,Sendable {
        var events = true, tasks = true, finishing = false
        var daily = 5
        /// Unattended changes only touch what the assistant made itself.
        var ownOnly = true
    }

    /// The main Dot and ordinary chats share one entry.
    static let main = "main"
    /// Every companion character shares one entry.
    static let companion = "companion"

    func mode(_ source:PersonalSource,for agent:String = main) -> AgentAccess {
        guard on, agent == Self.main || dots[agent]?.contains(source.rawValue) == true else { return .disabled }
        let mode = access[source.rawValue] ?? .disabled
        return source.modes.contains(mode) ? mode : .read
    }
    /// What was chosen, whether or not the whole thing is on.
    func chosen(_ source:PersonalSource) -> AgentAccess { access[source.rawValue] ?? .disabled }
    mutating func set(_ mode:AgentAccess,for source:PersonalSource) { access[source.rawValue] = mode == .disabled ? nil : mode }
    func open(for agent:String = main) -> [PersonalSource] { PersonalSource.allCases.filter { mode($0,for:agent) != .disabled } }

    static let key = "personal.settings"
    static func load(_ store:UserDefaults = .standard) -> Self {
        store.data(forKey:key).flatMap { try? JSONDecoder().decode(Self.self,from:$0) } ?? Self()
    }
    func save(_ store:UserDefaults = .standard) { store.set(try? JSONEncoder().encode(self),forKey:Self.key) }
}

extension PersonalSettings.Ahead {
    /// Quiet hours can run past midnight.
    func isQuiet(_ minute:Int) -> Bool {
        guard quietFrom != quietTo else { return false }
        return quietFrom < quietTo ? (quietFrom..<quietTo).contains(minute) : minute >= quietFrom || minute < quietTo
    }
}
