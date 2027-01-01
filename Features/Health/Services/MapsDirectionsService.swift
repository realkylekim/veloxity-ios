import Foundation
import UIKit
import MapKit
import CoreLocation

/// Opens Apple Maps directions, with optional Google Maps when installed.
@MainActor
enum MapsDirectionsService {
    static func appleMapsURL(for restaurant: Restaurant) -> URL {
        var components = URLComponents(string: "https://maps.apple.com/")!
        components.queryItems = [
            URLQueryItem(name: "daddr", value: "\(restaurant.latitude),\(restaurant.longitude)"),
            URLQueryItem(name: "q", value: restaurant.name)
        ]
        return components.url ?? URL(string: "https://maps.apple.com/")!
    }

    static func googleMapsURL(for restaurant: Restaurant) -> URL? {
        var components = URLComponents()
        components.scheme = "comgooglemaps"
        components.host = ""
        components.queryItems = [
            URLQueryItem(name: "daddr", value: "\(restaurant.latitude),\(restaurant.longitude)"),
            URLQueryItem(name: "directionsmode", value: "driving"),
            URLQueryItem(name: "q", value: restaurant.name)
        ]
        return components.url
    }

    static var canOpenGoogleMaps: Bool {
        guard let url = URL(string: "comgooglemaps://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    @MainActor
    static func openAppleMaps(for restaurant: Restaurant) {
        UIApplication.shared.open(appleMapsURL(for: restaurant))
    }

    @MainActor
    static func openGoogleMaps(for restaurant: Restaurant) {
        if let url = googleMapsURL(for: restaurant), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else if let web = URL(
            string: "https://www.google.com/maps/dir/?api=1&destination=\(restaurant.latitude),\(restaurant.longitude)"
        ) {
            UIApplication.shared.open(web)
        }
    }

    @MainActor
    static func openInMapsApp(for restaurant: Restaurant) {
        let placemark = MKPlacemark(
            coordinate: restaurant.coordinate,
            addressDictionary: ["Name": restaurant.name]
        )
        let item = MKMapItem(placemark: placemark)
        item.name = restaurant.name
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }
}
