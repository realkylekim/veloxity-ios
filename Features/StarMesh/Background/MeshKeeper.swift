import ActivityKit
import CoreLocation
import UIKit
import UserNotifications

/// Keeps StarMesh running while Veloxity is not on screen. iOS lets an app run on while it uses the location, so the
/// keeper asks for it, for this reason alone: the places are dropped where they arrive, never stored and never sent.
/// iOS may still end the app at any time, and nothing here pretends otherwise.
@MainActor @Observable final class MeshKeeper:NSObject,CLLocationManagerDelegate {
    enum Leave { case unasked, refused, open, always }
    private(set) var leave = Leave.unasked
    /// The app is held awake right now.
    private(set) var awake = false
    /// Paused on the Lock Screen, until the app is opened.
    private(set) var paused = false
    @ObservationIgnored private let hub:MeshHub
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var session:CLBackgroundActivitySession?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var rousing = false
    @ObservationIgnored private var card:Activity<MeshActivityAttributes>?
    @ObservationIgnored private var drawing:Task<Void,Never>?

    init(_ hub:MeshHub) {
        self.hub = hub
        super.init()
        manager.delegate = self
        leave = Self.read(manager.authorizationStatus)
    }
    private static func read(_ status:CLAuthorizationStatus) -> Leave {
        switch status { case .authorizedAlways: .always; case .authorizedWhenInUse: .open; case .notDetermined: .unasked; default: .refused }
    }
    private var allowed:Bool { leave == .open || leave == .always }

    /// Called once when the app has opened, also when iOS opened it in the background.
    func wake() {
        started = true
        MeshPauseIntent.act = { [weak self] in self?.pause() }
        // A card of an earlier run knows nothing of this one.
        card = Activity<MeshActivityAttributes>.activities.first
        for old in Activity<MeshActivityAttributes>.activities.dropFirst() { Task { await old.end(nil,dismissalPolicy:.immediate) } }
        follow()
    }
    func come() {
        paused = false
        MeshNotice.badge(hub)
        follow()
    }
    private func pause() { paused = true; follow() }

    // MARK: Asking

    /// Turned on by the person. iOS asks about the location and about notifications the first time.
    func turn(_ on:Bool) {
        hub.settings.asked = true; hub.settings.keep = on
        guard on else { return }
        if leave == .unasked { manager.requestWhenInUseAuthorization() }
        MeshNotice.ask()
    }
    func rouse(_ on:Bool) {
        hub.settings.rouse = on
        if on, leave != .always { manager.requestAlwaysAuthorization() }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) {
        let now = manager.authorizationStatus
        MainActor.assumeIsolated { leave = Self.read(now); follow() }
    }
    /// Only being called matters. Where the device is, is not looked at.
    nonisolated func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]) {}
    nonisolated func locationManager(_ manager:CLLocationManager,didFailWithError error:any Error) {}

    // MARK: Staying awake

    /// Compares what should be with what is. Called whenever a setting, the battery or a permission changes.
    func follow() {
        guard started else { return }
        let wanted = hub.settings.on && hub.settings.keep && allowed
        hold(wanted && !paused && hub.resting == nil)
        let rouse = wanted && hub.settings.rouse && leave == .always
        if rouse != rousing { rousing = rouse; if rouse { manager.startMonitoringSignificantLocationChanges() } else { manager.stopMonitoringSignificantLocationChanges() } }
        show(wanted && !paused)
    }
    private func hold(_ on:Bool) {
        guard on != awake else { return }
        awake = on
        if on {
            // iOS suspends apps that ask for less than this, or only for longer distances.
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = kCLDistanceFilterNone
            manager.pausesLocationUpdatesAutomatically = false
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            manager.startUpdatingLocation()
            session = CLBackgroundActivitySession()
            hub.kept = true
            return
        }
        // The others are told before iOS stops the app.
        var job = UIBackgroundTaskIdentifier.invalid
        let end = { if job != .invalid { UIApplication.shared.endBackgroundTask(job); job = .invalid } }
        job = UIApplication.shared.beginBackgroundTask(withName:"starmesh.rest") { end() }
        hub.kept = false
        Task {
            await hub.settle()
            if !awake { manager.stopUpdatingLocation(); manager.allowsBackgroundLocationUpdates = false; session?.invalidate(); session = nil }
            end()
        }
    }

    // MARK: The Lock Screen

    private var now:MeshActivityAttributes.ContentState {
        let near = hub.running ? hub.map.nodes.values.count { $0.steps != nil } : 0
        let live = hub.getting.filter { $0.state == .running || $0.state == .checking }, all = live.reduce(Int64(0)) { $0 + $1.parcel.bytes }
        let phase:MeshActivityAttributes.Phase = switch hub.resting { case .heat: .hot; case .some: .saving; case nil: near > 0 ? .linked : .looking }
        return .init(phase:phase,near:near,unread:hub.unread,part:all > 0 ? (Double(live.reduce(Int64(0)) { $0 + $1.done }) / Double(all) * 50).rounded() / 50 : nil)
    }
    private func show(_ on:Bool) {
        guard on else {
            drawing?.cancel(); drawing = nil
            if let card { self.card = nil; Task { await card.end(nil,dismissalPolicy:.immediate) } }
            return
        }
        // iOS ends a card after some hours. A new one can only be made while the app is open.
        if card == nil || card?.activityState == .ended || card?.activityState == .dismissed {
            card = nil
            guard ActivityAuthorizationInfo().areActivitiesEnabled, UIApplication.shared.applicationState != .background else { return }
            card = try? Activity.request(attributes:MeshActivityAttributes(),content:content(now),pushType:nil)
        }
        guard drawing == nil, card != nil else { return }
        drawing = Task { [weak self] in
            var last:MeshActivityAttributes.ContentState?, at = Date.distantPast
            while !Task.isCancelled, let self, let card {
                let next = now
                if next != last || at.timeIntervalSinceNow < -300 { last = next; at = Date(); await card.update(content(next)) }
                try? await Task.sleep(for:.seconds(4))
            }
        }
    }
    /// When no news comes for this long, iOS has stopped the app, and the card says so.
    private func content(_ state:MeshActivityAttributes.ContentState) -> ActivityContent<MeshActivityAttributes.ContentState> {
        .init(state:state,staleDate:hub.resting == nil ? Date(timeIntervalSinceNow:900) : nil)
    }
}
