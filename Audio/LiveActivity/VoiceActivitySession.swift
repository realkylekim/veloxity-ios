import ActivityKit
import UIKit

@MainActor final class VoiceActivitySession {
    typealias Phase = VoiceActivityAttributes.ContentState
    private typealias Session = Activity<VoiceActivityAttributes>
    private var activity: Session?
    private var previous: Phase?
    private var refreshAt = Date.distantPast
    private var pending: Task<Void,Never>?

    static func finishOrphans() {
        for orphan in Session.activities {
            Task { await orphan.end(ActivityContent(state:.ended,staleDate:nil),dismissalPolicy:.immediate) }
        }
    }

    func update(_ phase: Phase, startedAt: Date) {
        let now = Date()
        guard previous != .ended, phase != previous || now >= refreshAt else { return }
        // The system renders elapsed time. Only renew the stale date on a
        // long, uninterrupted session, never send per-second clock updates.
        refreshAt = now.addingTimeInterval(5*60)
        let content = ActivityContent(state:phase,staleDate:now.addingTimeInterval(10*60))
        guard let activity else {
            guard phase != .paused, UIApplication.shared.applicationState == .active,
                  ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            // This optional surface must never prevent starting a voice session.
            self.activity = try? Session.request(attributes:.init(startedAt:startedAt),content:content,pushType:nil)
            if self.activity != nil { previous = phase }
            return
        }
        previous = phase
        // Serialize state changes so an earlier microphone event can't overtake
        // a pause when iOS moves the app into the background.
        pending = Task { [pending] in
            await pending?.value
            await activity.update(content)
        }
    }

    func finish() {
        previous = .ended
        guard let activity else { return }
        self.activity = nil
        Task { [pending] in
            await pending?.value
            await activity.end(ActivityContent(state:.ended,staleDate:nil),dismissalPolicy:.immediate)
        }
        pending = nil
    }
}
