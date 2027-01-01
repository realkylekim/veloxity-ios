import SwiftUI
import SwiftData
import UIKit

struct CalendarView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var entries: [MealEntry]
    @Query private var profiles: [HealthProfile]

    @Bindable var viewModel: CalendarViewModel
    var log: MealLogHandlers

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var diet = DietLibrary.shared
    @State private var viewport = CGSize(width: 390, height: 844)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var choosingDate = false
    @Namespace private var daySelection
    private var short: Bool { viewport.height < 650 && viewport.width >= 500 && typeSize <= .large }
    private var wide: Bool { viewport.width >= 540 && typeSize <= .xLarge }
    private var spread: Bool { viewport.width > 810 && wide }

    private var profile: HealthProfile? { profiles.first }
    private var mealsToday: [MealEntry] { viewModel.meals(from: entries, on: viewModel.selectedDate) }
    private var totals: (calories: Double, protein: Double, carbs: Double, fat: Double) {
        viewModel.dayTotals(from: entries, on: viewModel.selectedDate)
    }

    var body: some View {
        NavigationStack {
            JournalScroll {
                pageBody
                    .padding(.horizontal, spread ? 36 : 20)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .oxygenCanvas()
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { viewport = $0 })
            .oxygenClearChrome()
            .oxygenDietDestinations()
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    @State private var collapsed: Set<MealType> = []

    private var pageBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(healthText("meals")).font(JournalInk.title).accessibilityAddTraits(.isHeader)
                Spacer()
                AddMealMenu(log: log, title: healthText("log"))
            }
            if !spread { dayStrip }
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: spread ? 44 : 28)) : AnyLayout(VStackLayout(spacing: short ? 18 : 26))
            layout {
                VStack(alignment: .leading, spacing: short ? 14 : 26) {
                    if spread { dayStrip }
                    progressBlock
                    if wide { planSection }
                }
                .frame(maxWidth: .infinity)
                timeline
                    .frame(maxWidth: .infinity)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: mealsToday.count)
            }
            if !wide { planSection.padding(.top, 16) }
        }
        .frame(maxWidth: wide ? 1040 : 620)
        .frame(maxWidth: .infinity)
        .onChange(of: viewModel.selectedDate) { collapsed.removeAll() }
    }

    private var timeline: some View {
        let logged = Dictionary(grouping: mealsToday, by: \.mealType)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(viewModel.selectedDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    .font(.face(.title3,.semibold)).tracking(-0.35)
                Spacer()
                Text(mealsToday.count == 1 ? "1 meal" : "\(mealsToday.count) meals")
                    .font(.footnote.monospacedDigit()).foregroundStyle(OxygenColor.fieldSecondary)
            }
            .padding(.bottom, 10)
            ForEach(MealType.allCases) { type in
                period(type, meals: logged[type] ?? [])
            }
        }
    }

    private func period(_ type: MealType, meals: [MealEntry]) -> some View {
        let current = Calendar.current.isDateInToday(viewModel.selectedDate) && type == MealType.auto(for: .now)
        let expanded = !collapsed.contains(type)
        let labelLayout = short ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        let clock = MealWindow.all.first { $0.type == type }?.localTime
        let total = meals.reduce(0) { $0 + $1.calories }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if meals.isEmpty {
                    log.manual()
                    viewModel.draftMealType = type
                } else {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
                        TouchFeedback.shared.play(expanded ? .retract : .expand)
                        if expanded { collapsed.insert(type) } else { collapsed.remove(type) }
                    }
                }
            } label: {
                HStack(spacing: 14) {
                    Circle()
                        .fill(meals.isEmpty ? OxygenColor.canvas : OxygenColor.fieldInk)
                        .stroke(current ? OxygenColor.accent : OxygenColor.fieldSecondary.opacity(0.55), lineWidth: current ? 3 : 1)
                        .frame(width: 9, height: 9)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    labelLayout {
                        Text(healthText(type.rawValue)).font(.face(.body,.semibold))
                        if let clock {
                            Text(clock).font(.footnote.monospacedDigit()).foregroundStyle(OxygenColor.fieldSecondary)
                        }
                    }
                    Spacer(minLength: 2)
                    if !meals.isEmpty {
                        Text("\(Int(total.rounded()).formatted()) kcal").font(.subheadline.monospacedDigit())
                    }
                    Image(icon: meals.isEmpty ? "plus" : "chevron.down")
                        .font(.face(.subheadline,.semibold))
                        .foregroundStyle(current ? OxygenColor.accent : OxygenColor.fieldSecondary)
                        .rotationEffect(.degrees(!meals.isEmpty && expanded ? 180 : 0))
                        .frame(width: 28, height: 36)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, short ? 6 : 9)
                .frame(minHeight: short ? 48 : 62)
                .contentShape(Rectangle())
            }
            .buttonStyle(OxygenPressStyle())
            .accessibilityIdentifier("health.meals." + type.rawValue)
            .accessibilityLabel(healthText(type.rawValue))
            .accessibilityHint(meals.isEmpty ? healthText("logMeal") : "")
            .accessibilityValue(meals.isEmpty ? clock ?? "" : "\(Int(total.rounded())) kcal, \(expanded ? "Expanded" : "Collapsed")")
            if expanded && !meals.isEmpty {
                ForEach(meals) { meal in
                    Button { log.openMeal(meal) } label: { MealRowView(meal: meal, card: false) }
                        .buttonStyle(OxygenPressStyle())
                        .padding(.leading, 34)
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }
            }
        }
        .background(alignment: .leading) {
            Rectangle().fill(OxygenColor.fieldInk.opacity(0.14))
                .frame(width: 1)
                .padding(.top, type == .breakfast ? (short ? 24 : 31) : 0)
                .padding(.bottom, type == .snack ? (short ? 24 : 31) : 0)
                .frame(width: 20)
        }
    }

    private var stackedMeasurements: Bool {
        typeSize > .large || (wide && !spread) || viewport.width < 340
    }

    private var progressBlock: some View {
        let day = totals
        let layout = stackedMeasurements ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return VStack(alignment: .leading, spacing: 10) {
            layout {
                measurement("energy", day.calories, unit: "kcal", ink: JournalInk.energy)
                measurement("protein", day.protein, unit: "g", ink: OxygenColor.accent)
                measurement("water", Double(diet.water(on: viewModel.selectedDate)), unit: "ml", ink: JournalInk.water)
            }
            if let goal = profile?.dailyCalorieGoal, goal > 0 {
                ProgressView(value: min(1, max(0, day.calories / goal)))
                    .tint(OxygenColor.accent)
                    .accessibilityLabel("Energy goal")
                Text("\(Int(abs(goal - day.calories).rounded()).formatted()) kcal \(goal >= day.calories ? "left" : "over goal")")
                    .font(.face(.footnote,.medium)).foregroundStyle(.secondary)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: viewModel.selectedDate)
    }

    private func measurement(_ key: String, _ value: Double, unit: String, ink: Color) -> some View {
        let arrangement = stackedMeasurements && !typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        return arrangement {
            Text(healthText(key)).font(.face(.subheadline, .medium)).foregroundStyle(ink)
            if stackedMeasurements && !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value, format: .number.precision(.fractionLength(0...1)))
                    .font(.face(.title2, .medium)).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: value))
                Text(unit).font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
            }
            .lineLimit(1).minimumScaleFactor(0.68)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var planSection: some View {
        NavigationLink(value: DietRoute.plan) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Eating plan").font(.headline)
                    Text(planSentence).font(.subheadline).foregroundStyle(OxygenColor.fieldSecondary)
                }
                Spacer(minLength: 0)
                Image(icon: "arrow.up.right").font(.face(.subheadline,.semibold))
            }
            .frame(minHeight: 54)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(OxygenPressStyle())
        .accessibilityLabel("View eating plan")
        .accessibilityValue(planSentence)
    }

    private var planSentence: String {
        let next = nextMeal
        let logged = mealsToday.contains { $0.mealType == next.type }
        if logged {
            return "\(next.type.displayName) is logged. View the plan for daily targets."
        }
        return "\(next.type.displayName) is planned for \(next.clock)."
    }

    private var dayStrip: some View {
        let days = CalendarViewModel.week(containing: viewModel.selectedDate)
        let calendar = Calendar.current
        let recorded = JournalDay.totals(entries: entries, sips: diet.sips, days: days, calendar: calendar)
        let energyPeak = max(1, recorded.map(\.energy).max() ?? 0)
        let waterPeak = max(1, recorded.map(\.water).max() ?? 0)
        return VStack(spacing: 6) {
            HStack(spacing: 0) {
                Button { choosingDate = true } label: {
                    HStack(spacing: 6) {
                        Text(viewModel.selectedDate.formatted(.dateTime.month(.wide).year()))
                            .font(.headline)
                        Image(icon: "chevron.down").font(.face(.caption,.semibold)).foregroundStyle(.secondary)
                    }.frame(minHeight: 44)
                }
                .accessibilityValue(calendar.isDate(viewModel.selectedDate, equalTo: .now, toGranularity: .weekOfYear)
                                    ? healthText("week") : viewModel.selectedDate.formatted(date: .abbreviated, time: .omitted))
                .accessibilityHint("Choose a date")
                Spacer(minLength: 0)
                if !calendar.isDateInToday(viewModel.selectedDate) {
                    Button { select(.now) } label: {
                        Image(icon: "calendar.badge.clock").frame(width: 44,height: 44)
                    }.accessibilityLabel("Go to today")
                }
                weekArrow(-1)
                weekArrow(1)
            }
            .buttonStyle(.plain)
            let cells = HStack(spacing: 0) {
                ForEach(recorded) { entry in
                    let day = entry.id
                    let selected = calendar.isDate(day, inSameDayAs: viewModel.selectedDate)
                    Button { select(day) } label: {
                        VStack(spacing: 5) {
                            Text(day.formatted(.dateTime.weekday(.abbreviated)))
                                .font(.face(.caption,.medium)).foregroundStyle(OxygenColor.fieldSecondary)
                            Text(calendar.component(.day, from: day), format: .number)
                                .font(.face(.body,.semibold).monospacedDigit())
                                .foregroundStyle(selected ? OxygenColor.canvas : OxygenColor.fieldInk)
                                .frame(minWidth: 38, minHeight: 38)
                                .background {
                                    if selected {
                                        Circle().fill(OxygenColor.accent)
                                            .matchedGeometryEffect(id: "day", in: daySelection)
                                    }
                                }
                            HStack(alignment: .bottom, spacing: 3) {
                                Capsule().fill(JournalInk.energy.opacity(entry.meals == 0 ? 0.25 : 1))
                                    .frame(width: 6, height: max(2, 24 * entry.energy / energyPeak))
                                Capsule().fill(JournalInk.water.opacity(entry.water == 0 ? 0.25 : 1))
                                    .frame(width: 6, height: max(2, 24 * Double(entry.water) / Double(waterPeak)))
                            }.frame(height: 24, alignment: .bottom)
                        }
                        .frame(minWidth: 44, maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(OxygenPressStyle())
                    .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                    .accessibilityValue((entry.meals > 0 ? entry.energy.formatted() + " kcal" : healthText("empty"))
                        + ", " + entry.water.formatted() + " ml")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            ViewThatFits(in: .horizontal) {
                cells
                ScrollView(.horizontal) { cells }.scrollIndicators(.hidden)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
        }
        .sheet(isPresented: $choosingDate) {
            NavigationStack {
                DatePicker("Date", selection: $viewModel.selectedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical).padding(.horizontal)
                    .navigationTitle("Meal date").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { choosingDate = false } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func select(_ date: Date) {
        if !Calendar.current.isDate(date, inSameDayAs: viewModel.selectedDate) { TouchFeedback.shared.play(.detent) }
        withAnimation(reduceMotion ? nil : OxygenMotion.selectionSpring) {
            viewModel.selectedDate = date
        }
    }

    private func weekArrow(_ offset: Int) -> some View {
        Button {
            if let date = Calendar.current.date(byAdding: .weekOfYear, value: offset, to: viewModel.selectedDate) {
                select(date)
            }
        } label: {
            Image(icon: offset < 0 ? "chevron.backward" : "chevron.forward")
                .font(.face(.body,.medium)).frame(width: 26, height: 32)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle)
        .accessibilityLabel(offset < 0 ? "Previous week" : "Next week")
    }

    private var nextMeal: MealWindow {
        let viewingToday = Calendar.current.isDateInToday(viewModel.selectedDate)
        let start = viewingToday ? MealType.auto(for: .now) : .breakfast
        let startIndex = MealWindow.all.firstIndex { $0.type == start } ?? 0
        let upcoming = MealWindow.all[startIndex...]
        if let open = upcoming.first(where: { window in
            !mealsToday.contains { $0.mealType == window.type }
        }) {
            return open
        }
        return MealWindow.all[MealWindow.all.count - 1]
    }

}

struct MealRowView: View {
    let meal: MealEntry
    var card: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            if let data = meal.photoData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable().scaledToFill()
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    if card { Text(meal.mealType.displayName) }
                    Text(meal.timestamp.formatted(date: .omitted, time: .shortened))
                }
                .font(.footnote.monospacedDigit()).foregroundStyle(OxygenColor.fieldSecondary)
                Text(meal.foodDescription.isEmpty ? "Meal" : meal.foodDescription)
                    .font(.headline)
                    .foregroundStyle(OxygenColor.fieldInk)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(meal.calories.mealValue) kcal · P \(meal.proteinGrams.mealValue) · C \(meal.carbsGrams.mealValue) · F \(meal.fatGrams.mealValue)")
                    .font(.face(.footnote,.semibold))
                    .foregroundStyle(OxygenColor.fieldSecondary)
                    .monospacedDigit()
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, card ? 10 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

}
