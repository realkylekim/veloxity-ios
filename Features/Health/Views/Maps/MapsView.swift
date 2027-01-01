import SwiftUI
import SwiftData
import MapKit

/// Search around the settled viewport after a user pan.
struct MapsView: View {
    @Query private var profiles: [HealthProfile]
    @Bindable var viewModel: MapsViewModel
    var controlInset: CGFloat = 20
    var locateRevision: Int = 0
    var locating: ((Bool) -> Void)?

    @State private var placesExpanded = false
    @Namespace private var mapScope
    @State private var pins: [Restaurant] = []
    @State private var panTarget: CLLocation?
    @State private var detailDetent: PresentationDetent = .medium
    @State private var viewport = CGSize(width: 390, height: 844)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var profile: HealthProfile? { profiles.first }

    @ScaledMetric(relativeTo: .body) private var previewHeight: CGFloat = 166

    private var sheetCollapsed: CGFloat { min(sheetExpanded, max(166, previewHeight)) }
    private var sheetExpanded: CGFloat { min(580, max(270, viewport.height * 0.72)) }

    var body: some View {
        mapLayer
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { viewport = $0 })
            .onChange(of: locateRevision) {
                panTarget = nil
                viewModel.requestLocation()
            }
            .onChange(of: viewModel.locating, initial: true) { _, active in locating?(active) }
            .ignoresSafeArea(.container)
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        MapCompass(scope: mapScope)
                    }
                    if let message = viewModel.locationMessage {
                        Text(message).font(.footnote).padding(10)
                            .oxygenGlass(cornerRadius: 18, interactive: false)
                    }
                }
                .padding(.horizontal, controlInset)
                .padding(.top, 12)
            }
            .overlay(alignment: .bottom) {
                nearbySheet
                    .frame(maxWidth: viewport.width > 720 ? 460 : .infinity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 14)
            }
            .mapScope(mapScope)
            .sheet(item: $viewModel.selectedRestaurant, onDismiss: { detailDetent = .medium }) { restaurant in
                RestaurantDetailView(restaurant: restaurant)
                    .presentationDetents([.medium, .large], selection: $detailDetent)
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .task(id: panTarget) {
                guard let panTarget else { return }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard !Task.isCancelled, viewModel.cameraPosition.positionedByUser,
                      viewModel.selectedRestaurant == nil else { return }
                self.panTarget = nil
                viewModel.requestSearch(near: panTarget.coordinate)
            }
            .task(id: viewModel.searchRevision) {
                guard let profile else { return }
                guard viewModel.needsRefresh(profile: profile) else { return }
                if viewModel.searchRevision == 0, viewModel.authorizationStatus == .authorizedWhenInUse ||
                    viewModel.authorizationStatus == .authorizedAlways {
                    viewModel.requestLocation()
                }
                await viewModel.refresh(profile: profile)
            }
    }

    private var mapLayer: some View {
        MapReader { projection in
            Map(position: $viewModel.cameraPosition, scope: mapScope) {
                if viewModel.userCoordinate != nil { UserAnnotation() }
                ForEach(pins) { restaurant in
                    Annotation(restaurant.name, coordinate: restaurant.coordinate, anchor: .center) {
                        MapPinButton(name: restaurant.name, selected: viewModel.selectedRestaurant?.id == restaurant.id) {
                            select(restaurant)
                        }
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .including([.cafe, .restaurant, .bakery])))
            .onMapCameraChange(frequency: .onEnd) { camera in
                placePins(using: projection)
                // Recentring and focusing a result also move the camera.
                guard viewModel.cameraPosition.positionedByUser, viewModel.selectedRestaurant == nil else { return }
                let center = camera.region.center
                let target = CLLocation(latitude: center.latitude, longitude: center.longitude)
                let last = viewModel.searchCenter
                let distance = target.distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude))
                panTarget = distance > 75 ? target : nil
            }
            .onChange(of: viewModel.restaurants, initial: true) {
                placePins(using: projection)
                if viewModel.restaurants.isEmpty { placesExpanded = false }
            }
            .onChange(of: viewModel.selectedRestaurant?.id) { placePins(using: projection) }
            .onChange(of: viewport) { placePins(using: projection) }
        }
    }

    /// Keep the selected venue and the highest ranked visible result per touch area.
    /// The complete list remains accessible at every zoom level.
    private func placePins(using projection: MapProxy) {
        var occupied: [CGRect] = []
        var visible: [Restaurant] = []
        let bounds = CGRect(origin:.zero,size:viewport).insetBy(dx:22,dy:22)
        let candidates = [viewModel.selectedRestaurant].compactMap { $0 } + viewModel.restaurants
        for restaurant in candidates {
            guard let point = projection.convert(restaurant.coordinate,to:.local), bounds.contains(point) else { continue }
            let frame = CGRect(x:point.x-26,y:point.y-26,width:52,height:52)
            guard !occupied.contains(where:{ $0.intersects(frame) }) else { continue }
            visible.append(restaurant)
            occupied.append(frame)
        }
        if pins != visible { pins = visible }
    }

    @ViewBuilder
    private var nearbySheet: some View {
        NearbyPanel(
            restaurants: viewModel.restaurants,
            isLoading: viewModel.isLoading,
            errorMessage: viewModel.errorMessage,
            selectedID: nil,
            collapsedHeight: sheetCollapsed,
            expandedHeight: sheetExpanded,
            expanded: $placesExpanded,
            onSelect: select,
            onRefresh: {
                viewModel.requestSearch(near: panTarget?.coordinate ?? viewModel.searchCenter)
                panTarget = nil
            }
        )
        .opacity(viewModel.selectedRestaurant == nil ? 1 : 0)
        .allowsHitTesting(viewModel.selectedRestaurant == nil)
        .accessibilityHidden(viewModel.selectedRestaurant != nil)
    }

    private func select(_ restaurant: Restaurant) {
        guard viewModel.selectedRestaurant?.id != restaurant.id else { return }
        panTarget = nil
        TouchFeedback.shared.play(.placeSelected)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.46)) {
            viewModel.focus(on: restaurant)
            placesExpanded = false
            viewModel.selectedRestaurant = restaurant
        }
    }

}

// MARK: - Nearby

struct NearbyPanel: View {
    let restaurants: [Restaurant]
    var isLoading: Bool
    var errorMessage: String?
    var selectedID: String?
    var collapsedHeight: CGFloat = 220
    var expandedHeight: CGFloat = 540
    @Binding var expanded: Bool
    var onSelect: (Restaurant) -> Void
    var onRefresh: () -> Void

    @State private var query = ""
    @State private var category: String?
    @Namespace private var categorySelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var categories: [String] {
        var seen: [String] = []
        for restaurant in restaurants {
            for name in restaurant.categories where !seen.contains(name) {
                seen.append(name)
            }
        }
        return seen
    }

    private var filtered: [Restaurant] {
        restaurants.filter { restaurant in
            let matchesCategory = category == nil || restaurant.categories.contains(category ?? "")
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesQuery = trimmed.isEmpty
                || restaurant.name.localizedStandardContains(trimmed)
                || restaurant.categories.contains { $0.localizedStandardContains(trimmed) }
            return matchesCategory && matchesQuery
        }
    }

    var body: some View {
        if restaurants.isEmpty {
            searchState
        } else {
            results
        }
    }

    private var searchState: some View {
        HStack(spacing: 14) {
            Image(icon: "fork.knife").font(.face(size: 21, weight: .medium))
                .frame(width: 36, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(healthText("nearby")).font(.headline)
                Text(isLoading ? "Finding restaurants…" : errorMessage ?? "No restaurants nearby. Move the map to try another area.")
                    .font(.subheadline).foregroundStyle(.primary.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if isLoading {
                ProgressView()
            } else if errorMessage != nil {
                Button(action: onRefresh) {
                    Image(icon: "arrow.clockwise").frame(width: 44, height: 44)
                }.buttonStyle(OxygenPressStyle()).accessibilityLabel(L10n.string("Retry"))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .oxygenGlass(cornerRadius: 30, interactive: false)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: isLoading)
    }

    private var results: some View {
        PlacesDeck(
            expanded: $expanded,
            collapsedHeight: collapsedHeight,
            expandedHeight: expandedHeight
        ) {
            VStack(alignment: .leading, spacing: 2) {
                if expanded {
                    HStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(icon: "magnifyingglass")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            TextField("Restaurants", text: $query)
                                .textFieldStyle(.plain)
                                .submitLabel(.search)
                                .accessibilityLabel("Restaurants")
                            if !query.isEmpty {
                                Button {
                                    query = ""
                                } label: {
                                    Image(icon: "xmark.circle.fill")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Clear search")
                            }
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, query.isEmpty ? 14 : 0)
                        .frame(minHeight: 44)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

                        Button(action: onRefresh) {
                            Image(icon: "arrow.clockwise")
                                .font(.face(.body,.semibold))
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(OxygenPressStyle())
                        .accessibilityLabel("Refresh")
                    }
                    categoryStrip
                } else {
                    HStack {
                        Text(healthText("nearby")).font(.face(.title2,.semibold)).tracking(-0.45)
                        Text(restaurants.count.formatted()).monospacedDigit()
                            .foregroundStyle(OxygenColor.accent)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                        Spacer()
                        Button {
                            withAnimation(reduceMotion ? nil : OxygenMotion.sheetSpring) { expanded = true }
                        } label: {
                            Label("Show list", icon: "list.bullet")
                                .font(.face(.subheadline,.semibold)).frame(minHeight: 44).contentShape(Rectangle())
                        }
                    }
                }

            }
        } content: {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Finding places…").font(.subheadline)
                }.frame(minHeight: 56)
            } else if filtered.isEmpty {
                HStack {
                    Text("No matching places.").font(.subheadline).foregroundStyle(.primary)
                    Spacer()
                    Button { query = ""; category = nil } label: {
                        Text("Clear").frame(minWidth: 60, minHeight: 44).contentShape(Rectangle())
                    }
                }.padding(.horizontal, 16)
            } else if !expanded {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(filtered) { restaurant in
                            Button { onSelect(restaurant) } label: {
                                RestaurantRow(restaurant: restaurant)
                                    .frame(width: 246)
                                    .contentShape(Rectangle())
                            }.buttonStyle(OxygenPressStyle())
                        }
                    }.padding(.horizontal, 16).scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 8)
                        }
                        ForEach(filtered) { restaurant in
                            Button {
                                onSelect(restaurant)
                            } label: {
                                RestaurantRow(restaurant: restaurant)
                            }
                            .buttonStyle(OxygenPressStyle())
                            .accessibilityAddTraits(restaurant.id == selectedID ? .isSelected : [])
                            Divider()
                                .padding(.leading, 64)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .onChange(of: categories) { _, names in
            if let category, !names.contains(category) { self.category = nil }
        }
    }

    private var categoryStrip: some View {
        OxygenSoftEdgeScroll(leading: 16) {
            HStack(spacing: 12) {
                categoryChip("All", selected: category == nil) {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { category = nil }
                }
                ForEach(categories, id: \.self) { name in
                    categoryChip(name, selected: category == name) {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { category = name }
                    }
                }
            }
        }
        .padding(.horizontal, -16)
    }

    private func categoryChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            guard !selected else { return }
            TouchFeedback.shared.play(.detent)
            action()
        } label: {
            Text(title)
                .font(.face(.subheadline,.semibold))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(selected ? OxygenColor.accent : OxygenColor.fieldSecondary)
                .overlay(alignment: .bottom) {
                    if selected {
                        Capsule().fill(OxygenColor.accent).frame(height: 3)
                            .matchedGeometryEffect(id: "filter", in: categorySelection)
                    }
                }.contentShape(Rectangle())
        }
        .buttonStyle(OxygenPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RestaurantRow: View {
    let restaurant: Restaurant

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AsyncImage(url: restaurant.imageURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(icon: restaurant.categories.contains("Café") ? "cup.and.saucer.fill" : "fork.knife")
                        .foregroundStyle(OxygenColor.fieldInk)
                }
            }
            .asyncImageURLSession(.guarded)
            .frame(width: 42, height: 42)
            .background(OxygenColor.fieldRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(restaurant.name).font(.face(.subheadline,.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    if restaurant.rating > 0 {
                        Label(String(format: "%.1f", restaurant.rating), icon: "star.fill")
                    }
                    Text(restaurant.categories.first ?? "Restaurant").lineLimit(1)
                    if let distance = restaurant.distanceText {
                        Text(distance).monospacedDigit().fixedSize()
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
