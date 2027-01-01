import Foundation
import CoreLocation
import MapKit

/// Restaurant / food place shown on the Maps tab.
nonisolated struct Restaurant: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var rating: Double
    var reviewCount: Int
    var price: String?
    var categories: [String]
    var address: String
    var latitude: Double
    var longitude: Double
    var distanceMeters: Double?
    var imageURL: URL?
    var yelpURL: URL?
    var phone: String?
    var reviews: [RestaurantReview]
    var photos: [URL]
    var recommendedDishes: [RecommendedDish]

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var distanceText: String? {
        guard let distanceMeters else { return nil }
        if distanceMeters < 1000 {
            return String(format: "%.0f m", distanceMeters)
        }
        return String(format: "%.1f km", distanceMeters / 1000)
    }
}

nonisolated struct RestaurantReview: Identifiable, Hashable, Sendable {
    let id: String
    var author: String
    var rating: Double
    var text: String
    var timeCreated: String?
}

nonisolated struct RecommendedDish: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var reason: String
    var calories: Double?
}
