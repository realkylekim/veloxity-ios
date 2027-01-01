import ActivityKit
import AppIntents
import Foundation

/// StarMesh on the Lock Screen and in the Dynamic Island. Only counts that were really measured, and never who wrote or
/// what: anyone can see a locked screen.
nonisolated struct MeshActivityAttributes:ActivityAttributes {
    nonisolated enum Phase:String,Codable,Hashable,Sendable { case looking, linked, saving, hot }
    nonisolated struct ContentState:Codable,Hashable,Sendable {
        var phase = Phase.looking
        var near = 0, unread = 0
        /// How much of what is being received has arrived.
        var part:Double?
    }
}

/// The button on the Lock Screen. It runs inside the app, which is awake as long as there is something to pause.
struct MeshPauseIntent:LiveActivityIntent {
    static let title:LocalizedStringResource = "Pause StarMesh"
    static let isDiscoverable = false
    @MainActor static var act:(()->Void)?
    func perform() async throws -> some IntentResult { await MainActor.run { Self.act?() }; return .result() }
}
