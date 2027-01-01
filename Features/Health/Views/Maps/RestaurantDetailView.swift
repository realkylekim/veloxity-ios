import SwiftUI

struct RestaurantDetailView: View {
    let restaurant: Restaurant
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var reviews: [RestaurantReview] = []
    @State private var loadingReviews = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                directions
                if let imageURL = restaurant.imageURL {
                    AsyncImage(url: imageURL) { image in
                        image.resizable().scaledToFill()
                            .frame(maxWidth: .infinity).frame(height: 156)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    } placeholder: {
                        Color.clear.frame(height: 0)
                    }
                    .asyncImageURLSession(.guarded)
                }
                actions
                suggestions
                reviewSection
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(OxygenColor.canvas.ignoresSafeArea())
        .task(id: restaurant.id) {
            reviews = restaurant.reviews
            guard reviews.isEmpty, restaurant.yelpURL != nil else { return }
            loadingReviews = true
            defer { loadingReviews = false }
            if let detail = try? await YelpService.shared.businessDetail(id: restaurant.id), !Task.isCancelled {
                reviews = detail.reviews
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(restaurant.name).font(.face(.title,.semibold)).tracking(-0.6)
                Text((restaurant.categories + [restaurant.price, restaurant.distanceText].compactMap { $0 })
                    .joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                if restaurant.rating > 0 {
                    Label("\(restaurant.rating, specifier: "%.1f") · \(restaurant.reviewCount) reviews", icon: "star.fill")
                        .font(.face(.subheadline,.medium)).foregroundStyle(OxygenColor.fieldInk)
                }
            }
            Spacer(minLength: 4)
            Button { dismiss() } label: {
                Image(icon: "xmark").font(.face(.subheadline,.semibold))
                    .frame(width: 34, height: 34).background(OxygenColor.fieldRaised, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(OxygenPressStyle()).accessibilityLabel("Close")
        }
    }

    private var directions: some View {
        Button { MapsDirectionsService.openInMapsApp(for: restaurant) } label: {
            HStack(spacing: 12) {
                Image(icon: "location.fill")
                    .foregroundStyle(OxygenColor.canvas)
                    .frame(width: 44, height: 44)
                    .background(OxygenColor.accent, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Directions in Apple Maps").font(.headline)
                    if !restaurant.address.isEmpty {
                        Text(restaurant.address).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(icon: "arrow.up.right").font(.face(.footnote,.semibold))
            }.multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(OxygenPressStyle())
    }

    private var actions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 24) {
                action("Uber Eats", icon: "bicycle") { UberEatsService.openOrder(for: restaurant) }
                if let yelp = restaurant.yelpURL {
                    action("Yelp", icon: "safari") { openURL(yelp) }
                }
                if MapsDirectionsService.canOpenGoogleMaps {
                    action("Google Maps", icon: "map") { MapsDirectionsService.openGoogleMaps(for: restaurant) }
                }
            }
        }.scrollIndicators(.hidden)
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, icon: icon)
                .font(.face(.subheadline,.semibold))
                .foregroundStyle(OxygenColor.accent)
                .frame(minHeight: 44)
        }.buttonStyle(OxygenPressStyle())
    }

    @ViewBuilder private var suggestions: some View {
        if !restaurant.recommendedDishes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Meal ideas").font(.face(.title3,.semibold))
                Text("These are estimates. Check the menu and ask the restaurant about allergens.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(restaurant.recommendedDishes) { dish in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(dish.name).font(.face(.subheadline,.semibold))
                            Spacer()
                            if let calories = dish.calories {
                                Text("≈ \(Int(calories)) kcal")
                                    .font(.footnote.monospacedDigit()).foregroundStyle(OxygenColor.fieldInk)
                            }
                        }
                        Text(dish.reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var reviewSection: some View {
        if loadingReviews {
            ProgressView("Loading reviews")
        } else if !reviews.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Yelp reviews").font(.face(.title3,.semibold))
                ForEach(reviews) { review in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(review.author).font(.face(.subheadline,.semibold))
                            Spacer()
                            Label(String(format: "%.0f", review.rating), icon: "star.fill")
                                .font(.footnote).foregroundStyle(OxygenColor.fieldInk)
                        }
                        Text(review.text).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
