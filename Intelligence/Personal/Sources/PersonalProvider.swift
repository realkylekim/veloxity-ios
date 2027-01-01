import Foundation

/// What iOS currently allows. The person's own choice in the app comes on top of this.
enum PersonalGrant:Equatable,Sendable {
    case granted
    /// Part of it, such as chosen photos or calendars that can only be added to.
    case limited
    case notAsked, refused
    /// The device or this build cannot do it.
    case missing(String)
    var usable:Bool { self == .granted || self == .limited }
}

/// One kind of data. A provider never keeps anything itself: what is indexed goes to the graph.
protocol PersonalProvider:Sendable {
    var source:PersonalSource { get }
    func grant() async -> PersonalGrant
    func ask() async -> PersonalGrant
    /// Facts worth keeping for search. Called with a size that suits the moment.
    func facts() async throws -> [PersonalFact]
}
extension PersonalProvider {
    func facts() async throws -> [PersonalFact] { [] }
}

enum PersonalSources {
    static let all:[any PersonalProvider] = [PhotoSource(),CalendarSource.shared,ReminderSource(),ContactSource(),HealthSource(),PlaceSource(),MotionSource(),WeatherSource(),MapSource(),
                                             DocumentSource(),MusicSource(),HomeSource(),NoticeSource(),MemorySource()]
    static func provider(_ source:PersonalSource) -> any PersonalProvider { all.first { $0.source == source }! }
}

extension AgentProblem {
    static func closed(_ what:String) -> Self { Self("iOS does not allow access to \(what) right now. The person can change that in the Settings app.") }
}
