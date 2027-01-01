import Foundation
import UIKit

/// Opens Uber Eats via custom URL scheme with HTTPS fallback.
enum UberEatsService {
    /// Builds a deep link for a restaurant search / store when possible.
    static func orderURL(restaurantName: String, latitude: Double?, longitude: Double?) -> URL {
        var components = URLComponents()
        components.scheme = OxygenConstants.uberEatsScheme
        components.host = "search"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: restaurantName)
        ]
        if let latitude, let longitude {
            items.append(URLQueryItem(name: "lat", value: String(latitude)))
            items.append(URLQueryItem(name: "lng", value: String(longitude)))
        }
        components.queryItems = items
        return components.url ?? OxygenConstants.uberEatsFallbackURL
    }

    static func webSearchURL(restaurantName: String) -> URL {
        var components = URLComponents(url: OxygenConstants.uberEatsFallbackURL, resolvingAgainstBaseURL: false)!
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "q", value: restaurantName)]
        return components.url ?? OxygenConstants.uberEatsFallbackURL
    }

    @MainActor
    static func openOrder(for restaurant: Restaurant) {
        let deep = orderURL(
            restaurantName: restaurant.name,
            latitude: restaurant.latitude,
            longitude: restaurant.longitude
        )
        let web = webSearchURL(restaurantName: restaurant.name)
        if UIApplication.shared.canOpenURL(deep) {
            UIApplication.shared.open(deep)
        } else {
            UIApplication.shared.open(web)
        }
    }
}
