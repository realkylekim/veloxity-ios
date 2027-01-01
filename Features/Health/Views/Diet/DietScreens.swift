import SwiftUI
import SwiftData

enum DietRoute: Hashable {
    case plan
    case card
    case about
    case water
}

extension View {
    func oxygenDietDestinations() -> some View {
        navigationDestination(for: DietRoute.self) { route in
            DietDestination(route: route)
        }
    }

    func oxygenDietScreen() -> some View {
        self
            .oxygenCanvas()
            .oxygenClearChrome()
    }
}

struct DietDestination: View {
    var route: DietRoute

    var body: some View {
        switch route {
        case .plan: EatingPlanView()
        case .card: NutritionCardView()
        case .about: AboutView()
        case .water: WaterScreen()
        }
    }
}

// MARK: - Eating plan

struct EatingPlanView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var entries: [MealEntry]
    @Query private var profiles: [HealthProfile]
    @State private var diet = DietLibrary.shared

    private var profile: HealthProfile? { profiles.first }
    private var todayMeals: [MealEntry] {
        entries.filter { Calendar.current.isDateInToday($0.timestamp) }
    }

    var body: some View {
        JournalScroll {
            VStack(alignment: .leading, spacing: 18) {
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    .font(.face(.subheadline,.medium)).foregroundStyle(OxygenColor.fieldSecondary)
                if let next = MealWindow.all.first(where: { window in !todayMeals.contains { $0.mealType == window.type } }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(next.title, icon: next.type.systemImage).font(.headline)
                        Text(next.clock).font(.face(.largeTitle, design: .rounded, weight: .semibold)).monospacedDigit()
                    }.padding(.vertical, 8)
                }
                ForEach(MealWindow.all) { window in windowCard(window) }
                targets
                if !todayMeals.isEmpty {
                    Text("Today")
                        .font(.face(.title3,.bold))
                        .foregroundStyle(OxygenColor.onCanvas)
                    ForEach(todayMeals) { meal in
                        MealRowView(meal: meal)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Eating plan")
        .navigationBarTitleDisplayMode(.inline)
        .oxygenDietScreen()
    }

    private func windowCard(_ window: MealWindow) -> some View {
        let logged = todayMeals.contains { $0.mealType == window.type }
        return HStack(spacing: 14) {
            CategoryOrb(symbol: window.type.systemImage, color: window.type.orbColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(window.title)
                    .font(.headline)
                Text(window.clock)
                    .font(.face(.subheadline,.semibold))
                    .foregroundStyle(OxygenColor.fieldSecondary)
            }
            Spacer(minLength: 8)
            Text(logged ? "Logged" : "Open")
                .font(.face(.caption,.bold))
                .foregroundStyle(OxygenColor.fieldInk)
        }
        .foregroundStyle(OxygenColor.fieldInk)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var targets: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Targets")
                .font(.face(.title3,.bold))
                .foregroundStyle(OxygenColor.onCanvas)
            targetRow("Calories", value: profile?.dailyCalorieGoal.map { "\(Int($0.rounded())) kcal" } ?? "Not set")
            targetRow("Protein", value: profile?.proteinGoalGrams.map { "\(Int($0.rounded())) g" } ?? "Not set")
            targetRow("Water", value: "\(diet.waterGoalMilliliters.formatted()) ml")
        }
    }

    private func targetRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.face(.body,.semibold))
        .foregroundStyle(OxygenColor.fieldInk)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - On-device card

struct NutritionCardView: View {
    @Query private var profiles: [HealthProfile]
    @State private var diet = DietLibrary.shared
    @Environment(\.colorScheme) private var colorScheme

    private var profile: HealthProfile? { profiles.first }
    private var name: String {
        let trimmed = diet.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "You" : trimmed
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                cardFace
                Text("Your nutrition goals on this device.")
                    .font(.face(.body,.semibold))
                    .foregroundStyle(OxygenColor.onCanvasSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                NavigationLink(value: DietRoute.about) {
                    glassLink("About Health", symbol: "info.circle")
                }
                .oxygenGlassButton(shape: .rounded(18))
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Card")
        .navigationBarTitleDisplayMode(.inline)
        .oxygenDietScreen()
    }

    private var cardFace: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Veloxity Health")
                    .font(.face(.title2, design: .rounded, weight: .black))
                Spacer()
                Text("On device")
                    .font(.face(.caption,.bold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)

            }
            .foregroundStyle(OxygenColor.onCanvas)
            Image(icon: "heart.text.square.fill")
                .font(.face(size: 42, weight: .black, design: .rounded))
                .foregroundStyle(OxygenColor.accent)
                .frame(width: 84, height: 84)
                .background(Circle().fill(OxygenColor.accent.opacity(0.1)))
                .accessibilityHidden(true)
            Text(name)
                .font(JournalInk.title)
                .foregroundStyle(OxygenColor.fieldInk)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            Text("Since \(diet.memberSince.formatted(.dateTime.month(.abbreviated).day().year()))")
                .font(.face(.subheadline,.semibold))
                .foregroundStyle(OxygenColor.fieldSecondary)
            HStack {
                cardStat(profile?.dailyCalorieGoal.map { Int($0.rounded()).formatted() } ?? "—", "Daily kcal")
                cardStat("\(diet.waterGoalMilliliters.formatted())", "Water ml")
            }
            Text("Daily targets")
                .font(.face(.footnote,.semibold))
                .foregroundStyle(OxygenColor.fieldSecondary)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .oxygenGlass(cornerRadius: 28, interactive: false, tint: OxygenColor.glassTint)
        .accessibilityElement(children: .combine)
    }

    private func cardStat(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.face(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(OxygenColor.fieldInk)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .font(.face(.caption,.semibold))
                .foregroundStyle(OxygenColor.fieldSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func glassLink(_ title: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(icon: symbol)
                .accessibilityHidden(true)
            Text(title)
            Spacer()
            Image(icon: "chevron.right")
                .accessibilityHidden(true)
        }
        .font(.face(.body,.semibold))
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }
}

// MARK: - About

struct AboutView: View {
    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(version) (\(build))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(icon: "heart.text.square.fill").font(.largeTitle).foregroundStyle(JournalInk.energy).accessibilityHidden(true)
                Text("Veloxity Health")
                    .font(JournalInk.title)
                    .foregroundStyle(OxygenColor.onCanvas)
                Text(versionText)
                    .font(.face(.body,.semibold))
                    .foregroundStyle(OxygenColor.onCanvasSecondary)
                principle(
                    "On this device",
                    "Health stores your meals, photos and profile on this device."
                )
                principle(
                    "Private analysis",
                    "Photo labels and nutrition notes run on device when the model is available."
                )
                principle(
                    "Nearby, only when you ask",
                    "When you allow location access, Health can search for restaurants near you."
                )
                principle(
                    "Health is optional",
                    "Apple Health can fill height, weight, and records. You can edit or skip it."
                )
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .oxygenDietScreen()
    }

    private func principle(_ title: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .foregroundStyle(OxygenColor.fieldInk)
            Text(message)
                .font(.body)
                .foregroundStyle(OxygenColor.fieldSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
