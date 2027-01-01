import Foundation
import HomeKit
import MediaPlayer
import MusicKit
import UserNotifications

struct MusicSource:PersonalProvider {
    let source = PersonalSource.music
    func grant() async -> PersonalGrant {
        switch MusicAuthorization.currentStatus {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .refused
        }
    }
    func ask() async -> PersonalGrant { _ = await MusicAuthorization.request(); return await grant() }

    static func library() async throws -> String {
        var ask = MusicLibraryRequest<Song>()
        ask.sort(by:\.playCount,ascending:false)
        ask.limit = 25
        let often = try await ask.response().items
        var recent = MusicLibraryRequest<Song>()
        recent.sort(by:\.lastPlayedDate,ascending:false)
        recent.limit = 15
        let last = try await recent.response().items
        func line(_ song:Song) -> String { song.title + " by " + song.artistName + (song.genreNames.first.map { " (" + $0 + ")" } ?? "") }
        guard !often.isEmpty || !last.isEmpty else { return "The music library is empty." }
        return "Played most:\n" + often.map(line).joined(separator:"\n") + "\nPlayed lately:\n" + last.map(line).joined(separator:"\n")
    }
    /// Plays from the library first, then from the catalogue when there is a subscription.
    static func play(_ text:String) async throws -> String {
        var own = MusicLibrarySearchRequest(term:text,types:[Playlist.self,Album.self,Artist.self,Song.self])
        own.limit = 1
        let player = SystemMusicPlayer.shared
        let found = try? await own.response()
        if let list = found?.playlists.first { player.queue = [list]; try await player.play(); return "Playing the playlist " + list.name }
        if let album = found?.albums.first { player.queue = [album]; try await player.play(); return "Playing " + album.title + " by " + album.artistName }
        if let song = found?.songs.first { player.queue = [song]; try await player.play(); return "Playing " + song.title + " by " + song.artistName }
        guard (try? await MusicSubscription.current.canPlayCatalogContent) == true else { throw AgentProblem("Nothing in the library matches, and there is no Apple Music subscription.") }
        var ask = MusicCatalogSearchRequest(term:text,types:[Playlist.self,Song.self])
        ask.limit = 1
        let more = try await ask.response()
        if let song = more.songs.first { player.queue = [song]; try await player.play(); return "Playing " + song.title + " by " + song.artistName }
        if let list = more.playlists.first { player.queue = [list]; try await player.play(); return "Playing the playlist " + list.name }
        throw AgentProblem("No music was found for that.")
    }
    static func pause() { SystemMusicPlayer.shared.pause() }
}

struct HomeSource:PersonalProvider {
    let source = PersonalSource.home
    func grant() async -> PersonalGrant { await House.shared.grant() }
    func ask() async -> PersonalGrant { await House.shared.open(); return await House.shared.grant() }

    @MainActor final class House:NSObject,HMHomeManagerDelegate {
        static let shared = House()
        private var manager:HMHomeManager?
        private var waiting:[CheckedContinuation<Void,Never>] = []
        private var ready = false
        private static let key = "personal.home.asked"

        func grant() async -> PersonalGrant {
            // Creating the manager is what makes iOS ask, so it waits until the person turns this on.
            guard manager != nil || UserDefaults.standard.bool(forKey:Self.key) else { return .notAsked }
            await open()
            guard let status = manager?.authorizationStatus else { return .notAsked }
            return status.contains(.authorized) ? .granted : status.contains(.determined) ? .refused : .notAsked
        }
        func open() async {
            UserDefaults.standard.set(true,forKey:Self.key)
            guard !ready else { return }
            await withCheckedContinuation { next in
                waiting.append(next)
                if manager == nil { manager = HMHomeManager(); manager?.delegate = self }
                Task { try? await Task.sleep(for:.seconds(20)); self.settle() }
            }
        }
        private func settle() { waiting.forEach { $0.resume() }; waiting = [] }
        nonisolated func homeManagerDidUpdateHomes(_ manager:HMHomeManager) { MainActor.assumeIsolated { ready = true; settle() } }
        nonisolated func homeManager(_ manager:HMHomeManager,didUpdate status:HMHomeManagerAuthorizationStatus) {
            MainActor.assumeIsolated { if status.contains(.determined) { settle() } }
        }

        private var accessories:[HMAccessory] { manager?.homes.flatMap(\.accessories) ?? [] }
        /// Locks, doors, garages, alarms and cameras are left to the Home app.
        private static let allowed:Set<String> = [HMServiceTypeLightbulb,HMServiceTypeSwitch,HMServiceTypeOutlet,HMServiceTypeFan,HMServiceTypeVentilationFan,HMServiceTypeThermostat,HMServiceTypeHeaterCooler,HMServiceTypeWindowCovering]
        private func power(_ service:HMService) -> HMCharacteristic? { service.characteristics.first { $0.characteristicType == HMCharacteristicTypePowerState } }
        private func level(_ service:HMService) -> HMCharacteristic? {
            service.characteristics.first { [HMCharacteristicTypeBrightness,HMCharacteristicTypeTargetTemperature,HMCharacteristicTypeTargetPosition,HMCharacteristicTypeRotationSpeed].contains($0.characteristicType) }
        }
        func list() async throws -> String {
            guard await grant().usable else { throw AgentProblem.closed("the home") }
            var lines:[String] = []
            for accessory in accessories.prefix(60) {
                for service in accessory.services where Self.allowed.contains(service.serviceType) {
                    var state = accessory.isReachable ? "" : "not reachable"
                    if accessory.isReachable, let power = power(service) { try? await power.readValue(); state = (power.value as? Bool) == true ? "on" : "off" }
                    if accessory.isReachable, let level = level(service) { try? await level.readValue(); if let value = level.value as? NSNumber { state += (state.isEmpty ? "" : ", ") + "\(value)" } }
                    lines.append([accessory.room?.name,service.name,state].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:" | "))
                }
            }
            return lines.isEmpty ? "No lights, switches, fans, blinds or thermostats were found." : lines.joined(separator:"\n")
        }
        private func match(_ name:String,_ room:String?) -> [HMService] {
            accessories.flatMap { accessory in accessory.services.filter { Self.allowed.contains($0.serviceType) }.map { (accessory,$0) } }.filter { accessory,service in
                (room.map { accessory.room?.name.localizedStandardContains($0) == true } ?? true) && (service.name.localizedStandardContains(name) || accessory.name.localizedStandardContains(name) || (accessory.room?.name.localizedStandardContains(name) ?? false))
            }.map(\.1)
        }
        func names(_ name:String,_ room:String?) async -> [String] {
            guard await grant().usable else { return [] }
            return match(name,room).map { [$0.accessory?.room?.name,$0.name].compactMap { $0 }.joined(separator:", ") }
        }
        func set(_ name:String,_ room:String?,on:Bool?,level value:Double?) async throws -> String {
            guard await grant().usable else { throw AgentProblem.closed("the home") }
            let found = match(name,room)
            guard !found.isEmpty else { throw AgentProblem("Nothing in the home matches \(name).") }
            var done:[String] = [], failed:[String] = []
            for service in found.prefix(12) {
                do {
                    if let on, let power = power(service) { try await power.writeValue(on) }
                    if let value, let item = level(service) {
                        let low = item.metadata?.minimumValue?.doubleValue ?? 0, high = item.metadata?.maximumValue?.doubleValue ?? 100
                        try await item.writeValue(NSNumber(value:min(high,max(low,value))))
                    }
                    done.append(service.name)
                } catch { failed.append(service.name) }
            }
            return (done.isEmpty ? "" : "Changed: " + done.joined(separator:", ")) + (failed.isEmpty ? "" : ". Did not answer: " + failed.joined(separator:", "))
        }
    }
}

struct NoticeSource:PersonalProvider {
    let source = PersonalSource.notifications
    func grant() async -> PersonalGrant {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized,.ephemeral: .granted
        case .provisional: .limited
        case .notDetermined: .notAsked
        default: .refused
        }
    }
    func ask() async -> PersonalGrant { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge]); return await grant() }
}
