import CoreLocation
import Foundation
import MapKit
import WeatherKit

/// Where the phone is now. Nothing is recorded in the background.
struct PlaceSource:PersonalProvider {
    let source = PersonalSource.location
    func grant() async -> PersonalGrant { await MainActor.run { Locator.shared.grant } }
    func ask() async -> PersonalGrant { await Locator.shared.ask() }

    @MainActor final class Locator:NSObject,CLLocationManagerDelegate {
        static let shared = Locator()
        private let manager = CLLocationManager()
        private var asked:[CheckedContinuation<Void,Never>] = []
        private var waiting:[CheckedContinuation<CLLocation,any Error>] = []
        private var last:CLLocation?
        override init() { super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyHundredMeters }
        var grant:PersonalGrant {
            switch manager.authorizationStatus {
            case .authorizedAlways,.authorizedWhenInUse: manager.accuracyAuthorization == .fullAccuracy ? .granted : .limited
            case .notDetermined: .notAsked
            default: .refused
            }
        }
        func ask() async -> PersonalGrant {
            guard grant == .notAsked else { return grant }
            await withCheckedContinuation { asked.append($0); manager.requestWhenInUseAuthorization() }
            return grant
        }
        func here() async throws -> CLLocation {
            guard grant.usable else { throw AgentProblem.closed("the location") }
            if let last, -last.timestamp.timeIntervalSinceNow < 300 { return last }
            return try await withCheckedThrowingContinuation { next in
                waiting.append(next)
                if waiting.count == 1 { manager.requestLocation() }
            }
        }
        nonisolated func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) {
            MainActor.assumeIsolated {
                guard manager.authorizationStatus != .notDetermined else { return }
                asked.forEach { $0.resume() }; asked = []
            }
        }
        nonisolated func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]) {
            MainActor.assumeIsolated {
                guard let place = locations.last else { return }
                last = place
                waiting.forEach { $0.resume(returning:place) }; waiting = []
            }
        }
        nonisolated func locationManager(_ manager:CLLocationManager,didFailWithError error:any Error) {
            MainActor.assumeIsolated { waiting.forEach { $0.resume(throwing:AgentProblem("The location could not be found.")) }; waiting = [] }
        }
    }
}

/// Places by name, routes and travel times. Apple's map service receives the search words and points.
struct MapSource:PersonalProvider {
    let source = PersonalSource.maps
    func grant() async -> PersonalGrant { .granted }
    func ask() async -> PersonalGrant { .granted }

    enum Way:String,CaseIterable,Sendable {
        case drive, walk, transit
        var type:MKDirectionsTransportType { self == .walk ? .walking : self == .transit ? .transit : .automobile }
        var launch:String { self == .walk ? MKLaunchOptionsDirectionsModeWalking : self == .transit ? MKLaunchOptionsDirectionsModeTransit : MKLaunchOptionsDirectionsModeDriving }
    }
    @MainActor static func find(_ name:String,near:CLLocationCoordinate2D? = nil,limit:Int = 6) async throws -> [MKMapItem] {
        let ask = MKLocalSearch.Request()
        ask.naturalLanguageQuery = name
        if let near { ask.region = MKCoordinateRegion(center:near,latitudinalMeters:8000,longitudinalMeters:8000) }
        return Array(try await MKLocalSearch(request:ask).start().mapItems.prefix(limit))
    }
    struct Trip:Sendable { var minutes:Int; var kilometres:Double?; var leave:Date; var arrive:Date; var way:Way; var note:String }
    /// Real travel time, for leaving now or for arriving by a time.
    @MainActor static func trip(from:MKMapItem,to:MKMapItem,way:Way,leave:Date? = nil,arrive:Date? = nil) async throws -> Trip {
        let ask = MKDirections.Request()
        ask.source = from; ask.destination = to; ask.transportType = way.type
        if let arrive { ask.arrivalDate = arrive } else { ask.departureDate = leave ?? Date() }
        let found = try await MKDirections(request:ask).calculateETA()
        var trip = Trip(minutes:Int((found.expectedTravelTime / 60).rounded(.up)),kilometres:found.distance > 0 ? found.distance / 1000 : nil,leave:found.expectedDepartureDate,arrive:found.expectedArrivalDate,way:way,note:"")
        if let arrive { trip.leave = arrive.addingTimeInterval(-found.expectedTravelTime); trip.arrive = arrive }
        return trip
    }
    @MainActor static func item(_ spot:PersonalFact.Spot) -> MKMapItem {
        let item = MKMapItem(placemark:MKPlacemark(coordinate:.init(latitude:spot.latitude,longitude:spot.longitude)))
        item.name = spot.name
        return item
    }
    @MainActor static func here() async throws -> MKMapItem {
        let place = try await PlaceSource.Locator.shared.here()
        return MKMapItem(placemark:MKPlacemark(coordinate:place.coordinate))
    }
}

struct WeatherSource:PersonalProvider {
    let source = PersonalSource.weather
    func grant() async -> PersonalGrant { .granted }
    func ask() async -> PersonalGrant { .granted }

    struct Hour:Sendable { var at:Date; var celsius:Double; var rain:Double; var words:String; var wind:Double; var symbol:String }
    static func hours(_ place:CLLocation,from:Date,to:Date) async throws -> [Hour] {
        do {
            let list = try await WeatherService.shared.weather(for:place,including:.hourly(startDate:from,endDate:max(to,from.addingTimeInterval(3600))))
            return list.map { Hour(at:$0.date,celsius:$0.temperature.converted(to:.celsius).value,rain:$0.precipitationChance,words:$0.condition.description,wind:$0.wind.speed.converted(to:.kilometersPerHour).value,symbol:$0.symbolName) }
        } catch { throw AgentProblem("The weather service did not answer. This build needs the WeatherKit capability, and forecasts reach about ten days ahead.") }
    }
    static func report(_ list:[Hour]) -> String {
        guard !list.isEmpty else { return "No forecast for that time." }
        // Every third hour is enough to answer with.
        let step = list.count > 30 ? 6 : list.count > 10 ? 3 : 1
        return stride(from:0,to:list.count,by:step).map { index in
            let hour = list[index]
            return AgentClock.text(hour.at) + ": \(Int(hour.celsius.rounded()))°C, \(hour.words), rain \(Int(hour.rain * 100))%, wind \(Int(hour.wind)) km/h"
        }.joined(separator:"\n") + "\nSource: Apple Weather"
    }
}
