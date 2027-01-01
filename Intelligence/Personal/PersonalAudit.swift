import Foundation

/// A record of each time personal data was used. It names the kind and the amount, never the words.
struct PersonalUse:Codable,Identifiable,Equatable,Sendable {
    var id = UUID()
    var at = Date()
    var source:PersonalSource
    var tool:String
    var count:Int
    /// The service that received it. Nil when it stayed here.
    var service:String?
    var changed:Bool
    var agent:String
    /// Changed without asking, under the person's own rules.
    var alone = false
}
actor PersonalAudit {
    static let shared = PersonalAudit(box:.shared)
    static let changed = Notification.Name("personal.audit")
    private let box:PersonalBox
    private var list:[PersonalUse]?
    init(box:PersonalBox) { self.box = box }

    func all() -> [PersonalUse] {
        if let list { return list }
        let kept = (try? box.read([PersonalUse].self,"audit")) ?? []
        list = kept
        return kept
    }
    func add(_ use:PersonalUse) {
        list = Array(([use] + all()).prefix(600))
        try? box.write(list!,"audit")
        NotificationCenter.default.post(name:Self.changed,object:nil)
    }
    func last(_ source:PersonalSource) -> Date? { all().first { $0.source == source }?.at }
    /// Changes made without asking, today.
    func alone(since day:Date) -> Int { all().filter { $0.alone && $0.at >= day }.count }
    func erase() { list = []; box.remove("audit") }
}
