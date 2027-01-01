import Foundation
import CoreLocation
import MapKit

/// The profile is only used for ranking on-device, never for network requests.
/// Setup: https://docs.developer.yelp.com/docs/fusion-intro
actor YelpService {
    static let shared = YelpService()

    private let session: URLSession
    private let decoder: JSONDecoder

    init(session: URLSession = .guarded) {
        self.session = session
        self.decoder = JSONDecoder()
        self.decoder.keyDecodingStrategy = .convertFromSnakeCase
    }

    func searchRestaurants(
        near coordinate: CLLocationCoordinate2D,
        profile: HealthProfileSnapshot
    ) async throws -> [Restaurant] {
        var places: [Restaurant] = []
        if OxygenConstants.isYelpConfigured {
            places = (try? await searchYelp(near: coordinate)) ?? []
        }
        try Task.checkCancellation()
        if places.isEmpty { places = try await searchMaps(near: coordinate) }
        for index in places.indices {
            places[index].recommendedDishes = DishRecommender.dishes(for: places[index], profile: profile)
        }
        return places.sorted {
            personalizationScore($0, profile: profile) > personalizationScore($1, profile: profile)
        }
    }

    @MainActor private func searchMaps(near coordinate: CLLocationCoordinate2D) async throws -> [Restaurant] {
        let request = MKLocalPointsOfInterestRequest(center: coordinate, radius: 3500)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.restaurant, .cafe, .bakery])
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let nearby: MKLocalSearch.Response?
        var nearbyError: Error?
        do {
            nearby = try await MKLocalSearch(request: request).start()
        } catch {
            nearby = nil
            if (error as? MKError)?.code != .placemarkNotFound { nearbyError = error }
        }
        try Task.checkCancellation()
        var items = nearby?.mapItems ?? []
        if items.isEmpty {
            // The POI endpoint sometimes returns no items even when keyword search is available.
            let keywords = MKLocalSearch.Request()
            keywords.naturalLanguageQuery = "restaurant"
            keywords.regionPriority = .required
            keywords.resultTypes = .pointOfInterest
            keywords.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 7000, longitudinalMeters: 7000)
            do {
                items = try await MKLocalSearch(request: keywords).start().mapItems
            } catch let error as MKError where error.code == .placemarkNotFound {
                if let nearbyError { throw nearbyError }
                return []
            }
        }
        try Task.checkCancellation()
        var seen = Set<String>()
        return items.compactMap { item -> Restaurant? in
            guard let name = item.name, let location = item.placemark.location else { return nil }
            let point = location.coordinate
            guard CLLocationCoordinate2DIsValid(point), location.distance(from: origin) <= 5000 else { return nil }
            let id = "maps-\(name)-\(point.latitude)-\(point.longitude)"
            guard seen.insert(id).inserted else { return nil }
            let category: String
            switch item.pointOfInterestCategory {
            case .cafe: category = "Café"
            case .bakery: category = "Bakery"
            default: category = "Restaurant"
            }
            return Restaurant(id: id, name: name, rating: 0, reviewCount: 0,
                              categories: [category], address: item.placemark.title ?? "",
                              latitude: point.latitude, longitude: point.longitude,
                              distanceMeters: location.distance(from: origin), phone: item.phoneNumber,
                              reviews: [], photos: [], recommendedDishes: [])
        }
    }

    private func searchYelp(near coordinate: CLLocationCoordinate2D) async throws -> [Restaurant] {
        var components = URLComponents(string: "https://api.yelp.com/v3/businesses/search")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(coordinate.longitude)),
            URLQueryItem(name: "term", value: "restaurants"),
            URLQueryItem(name: "categories", value: "restaurants,food"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "sort_by", value: "best_match"),
            URLQueryItem(name: "radius", value: "5000")
        ]

        guard let url = components.url else { throw YelpError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer \(OxygenConstants.yelpAPIKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw YelpError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw YelpError.httpStatus(http.statusCode)
        }

        let payload = try decoder.decode(YelpSearchResponse.self, from: data)
        return payload.businesses.filter { $0.coordinates != nil }.map { $0.toRestaurant() }
    }

    func businessDetail(id: String) async throws -> (reviews: [RestaurantReview], photos: [URL]) {
        guard let url = reviewsURL(businessID: id) else {
            throw YelpError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer \(OxygenConstants.yelpAPIKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return ([], [])
        }
        let payload = try decoder.decode(YelpReviewsResponse.self, from: data)
        let reviews = payload.reviews.map {
            RestaurantReview(
                id: $0.id,
                author: $0.user?.name ?? "Guest",
                rating: $0.rating,
                text: $0.text,
                timeCreated: $0.timeCreated
            )
        }
        return (reviews, [])
    }

    /// Percent-encodes the business id so a slash or space cannot change the request path.
    private func reviewsURL(businessID: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard !businessID.isEmpty,
              let encoded = businessID.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "https://api.yelp.com/v3/businesses/\(encoded)/reviews?limit=3")
    }

    private func personalizationScore(_ restaurant: Restaurant, profile: HealthProfileSnapshot) -> Double {
        var score = restaurant.rating * 10
        let joined = (restaurant.categories + [restaurant.name])
            .joined(separator: " ")
            .lowercased()
        if let bmi = profile.bmi, bmi >= 25,
           joined.contains("salad") || joined.contains("grill") || joined.contains("healthy") {
            score += 8
        }
        for allergy in profile.allergies {
            if joined.contains(allergy.lowercased()) {
                score -= 20
            }
        }
        if let distance = restaurant.distanceMeters {
            score += max(0, 10 - distance / 500)
        }
        return score
    }
}

/// Lightweight sendable snapshot of HealthProfile for actor boundaries.
nonisolated struct HealthProfileSnapshot: Sendable, Equatable {
    var heightCm: Double?
    var weightKg: Double?
    var allergies: [String]
    var conditions: [String]
    var dailyCalorieGoal: Double?

    var bmi: Double? {
        guard let heightCm, let weightKg, heightCm > 0, weightKg > 0 else { return nil }
        let m = heightCm / 100
        return weightKg / (m * m)
    }

    init(profile: HealthProfile) {
        heightCm = profile.heightCm
        weightKg = profile.weightKg
        allergies = profile.allergies
        conditions = profile.conditions
        dailyCalorieGoal = profile.dailyCalorieGoal
    }
}

nonisolated enum YelpError: LocalizedError, Sendable {
    case invalidURL
    case badResponse
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Could not build Yelp request."
        case .badResponse: return "Unexpected Yelp response."
        case .httpStatus(let code): return "Yelp returned status \(code)."
        }
    }
}

// MARK: - DTOs

private nonisolated struct YelpSearchResponse: Decodable, Sendable {
    let businesses: [YelpBusiness]
}

private nonisolated struct YelpBusiness: Decodable, Sendable {
    let id: String
    let name: String
    let rating: Double?
    let reviewCount: Int?
    let price: String?
    let categories: [YelpCategory]?
    let location: YelpLocation?
    let coordinates: YelpCoordinates?
    let distance: Double?
    let imageUrl: String?
    let url: String?
    let phone: String?

    func toRestaurant() -> Restaurant {
        Restaurant(
            id: id,
            name: name,
            rating: rating ?? 0,
            reviewCount: reviewCount ?? 0,
            price: price,
            categories: categories?.map(\.title) ?? [],
            address: location?.displayAddress?.joined(separator: ", ") ?? "",
            latitude: coordinates?.latitude ?? 0,
            longitude: coordinates?.longitude ?? 0,
            distanceMeters: distance,
            imageURL: imageUrl.flatMap(URL.init(string:)),
            yelpURL: url.flatMap(URL.init(string:)),
            phone: phone,
            reviews: [],
            photos: imageUrl.flatMap(URL.init(string:)).map { [$0] } ?? [],
            recommendedDishes: []
        )
    }
}

private nonisolated struct YelpCategory: Decodable, Sendable { let title: String }
private nonisolated struct YelpLocation: Decodable, Sendable { let displayAddress: [String]? }
private nonisolated struct YelpCoordinates: Decodable, Sendable {
    let latitude: Double
    let longitude: Double
}

private nonisolated struct YelpReviewsResponse: Decodable, Sendable {
    let reviews: [YelpReview]
}

private nonisolated struct YelpReview: Decodable, Sendable {
    let id: String
    let text: String
    let rating: Double
    let timeCreated: String?
    let user: YelpUser?
}

private nonisolated struct YelpUser: Decodable, Sendable { let name: String? }

nonisolated enum DishRecommender {
    static func dishes(for restaurant: Restaurant, profile: HealthProfileSnapshot) -> [RecommendedDish] {
        let cats = (restaurant.categories + [restaurant.name]).joined(separator: " ").lowercased()
        var dishes: [RecommendedDish] = []

        if cats.contains("café") || cats.contains("bakery") {
            dishes.append(
                RecommendedDish(
                    id: "\(restaurant.id)-toast",
                    name: "Whole grain toast with egg",
                    reason: reason(for: profile, focus: "protein and fiber"),
                    calories: 260
                )
            )
        }
        if cats.contains("salad") || cats.contains("healthy") {
            dishes.append(
                RecommendedDish(
                    id: "\(restaurant.id)-salad",
                    name: "Garden Protein Bowl",
                    reason: reason(for: profile, focus: "fiber and lean protein"),
                    calories: 420
                )
            )
        }
        if cats.contains("japanese") || cats.contains("sushi") {
            dishes.append(
                RecommendedDish(
                    id: "\(restaurant.id)-sushi",
                    name: "Salmon Sashimi Set",
                    reason: reason(for: profile, focus: "omega-3 with controlled carbs"),
                    calories: 380
                )
            )
        }
        if cats.contains("mediterranean") || cats.contains("greek") {
            dishes.append(
                RecommendedDish(
                    id: "\(restaurant.id)-med",
                    name: "Grilled Chicken Souvlaki",
                    reason: reason(for: profile, focus: "high protein, moderate fat"),
                    calories: 510
                )
            )
        }
        if dishes.isEmpty {
            dishes.append(
                RecommendedDish(
                    id: "\(restaurant.id)-grill",
                    name: "Herb Grilled Fish",
                    reason: reason(for: profile, focus: "balanced macros"),
                    calories: 460
                )
            )
            dishes.append(
                RecommendedDish(
                    id: "\(restaurant.id)-veg",
                    name: "Roasted Vegetable Plate",
                    reason: reason(for: profile, focus: "micronutrient density"),
                    calories: 340
                )
            )
        }

        // Filter obvious allergy conflicts from dish names.
        return dishes.filter { dish in
            let name = dish.name.lowercased()
            return !profile.allergies.contains { allergy in
                name.contains(allergy.lowercased())
            }
        }
    }

    private static func reason(for profile: HealthProfileSnapshot, focus: String) -> String {
        if profile.conditions.contains(where: { $0.localizedCaseInsensitiveContains("diabetes") }) {
            return "Look for \(focus). Ask about added sugar."
        }
        if let bmi = profile.bmi, bmi >= 25 {
            return "Look for \(focus)."
        }
        if let goal = profile.dailyCalorieGoal {
            return "Look for \(focus). Daily goal \(Int(goal)) kcal."
        }
        return "Look for \(focus)."
    }
}
