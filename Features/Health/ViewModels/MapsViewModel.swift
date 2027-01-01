import Foundation
import MapKit
import CoreLocation
import SwiftUI

@Observable
@MainActor
final class MapsViewModel: NSObject, CLLocationManagerDelegate {
    static let initialCenter = CLLocationCoordinate2D(latitude: 1.2869, longitude: 103.8514)
    var restaurants: [Restaurant] = []
    var selectedRestaurant: Restaurant?
    var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(center: MapsViewModel.initialCenter, latitudinalMeters: 6000, longitudinalMeters: 6000)
    )
    var userCoordinate: CLLocationCoordinate2D?
    private(set) var searchCenter = MapsViewModel.initialCenter
    var isLoading = false
    var errorMessage: String?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var locating = false
    var locationMessage: String?
    private(set) var searchRevision = 0

    private let locationManager = CLLocationManager()
    private var requestID = UUID()
    private var lastResults: CLLocation?
    private var lastRefresh: Date?
    private var lastProfile: HealthProfileSnapshot?

    func needsRefresh(profile: HealthProfile) -> Bool {
        guard let lastRefresh, let lastProfile else { return true }
        return Date.now.timeIntervalSince(lastRefresh) > 180
            || lastProfile != HealthProfileSnapshot(profile: profile)
    }

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        authorizationStatus = locationManager.authorizationStatus
    }

    func focus(on restaurant: Restaurant) {
        cameraPosition = .region(MKCoordinateRegion(
            center: restaurant.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500
        ))
    }

    func requestLocation() {
        locating = true
        locationMessage = nil
        switch locationManager.authorizationStatus {
        case .notDetermined: locationManager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: locationManager.requestLocation()
        default: locationUnavailable()
        }
    }

    func requestSearch(near coordinate: CLLocationCoordinate2D) {
        // Ignore stale completions even before SwiftUI starts the replacement task.
        requestID = UUID()
        locating = false
        locationMessage = nil
        searchCenter = coordinate
        lastRefresh = nil
        searchRevision += 1
    }

    func refresh(profile: HealthProfile) async {
        let center = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
        let snapshot = HealthProfileSnapshot(profile: profile)
        let id = UUID()
        requestID = id
        if let lastResults, center.distance(from: lastResults) > 150 {
            restaurants = []
            lastRefresh = nil
        }
        isLoading = true
        errorMessage = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let results = try await YelpService.shared.searchRestaurants(
                near: searchCenter, profile: snapshot
            )
            guard requestID == id, !Task.isCancelled else { return }
            lastResults = center
            lastRefresh = .now
            lastProfile = snapshot
            restaurants = results
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            if let networkError = error as? URLError, networkError.code == .notConnectedToInternet {
                errorMessage = "You’re offline. Reconnect to search."
            } else {
                errorMessage = "Maps couldn’t load restaurants here."
            }
        }
    }

    private func locationUnavailable() {
        locating = false
        userCoordinate = nil
        locationMessage = "Location unavailable. Move the map to search another area."
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            authorizationStatus = status
            switch status {
            case .authorizedAlways, .authorizedWhenInUse:
                if locating { locationManager.requestLocation() }
            case .denied, .restricted:
                if locating || userCoordinate != nil { locationUnavailable() }
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        Task { @MainActor in
            guard locating else { return }
            userCoordinate = coordinate
            requestSearch(near: coordinate)
            cameraPosition = .region(MKCoordinateRegion(
                center: coordinate, latitudinalMeters: 4000, longitudinalMeters: 4000
            ))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            guard locating else { return }
            locationUnavailable()
        }
    }
}
