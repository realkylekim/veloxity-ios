import SwiftUI
import SwiftData
import Charts

struct TodayView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var entries: [MealEntry]
    @Query private var profiles: [HealthProfile]

    @Bindable var viewModel: CalendarViewModel
    var log: MealLogHandlers

    var openTab: (OxygenTab) -> Void = { _ in }
    @State private var diet = DietLibrary.shared
    @State private var showTrends = false
    @State private var span: NutritionSeries.Span = .day
    @State private var showsValues = false
    @State private var showsStory = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var profile: HealthProfile? { profiles.first }
    private var goal: Double? {
        guard let value = profile?.dailyCalorieGoal, value.isFinite, value > 0 else { return nil }
        return value
    }
    @Environment(\.journalDay) private var today
    private var meals: [MealEntry] { viewModel.meals(from: entries, on: today) }
    @State private var point:String?
    @State private var latestSip: UUID?
    private var buckets: [NutritionSeries.Bucket] {
        NutritionSeries.buckets(entries: entries, span: span)
    }
    private var todayTotals: (calories: Double, protein: Double, carbs: Double, fat: Double) {
        viewModel.dayTotals(from: entries, on: today)
    }

    var body: some View {
        NavigationStack {
            JournalScroll {
                VStack(alignment: .leading, spacing: tallPage ? 22 : wide ? 18 : 16) {
                    dayHeading
                    if wide {
                        HStack(alignment: .top, spacing: tablet ? 54 : 28) {
                            VStack(spacing: 18) {
                                nutrition
                                if tablet { hydration }
                            }.frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 18) {
                                journalLink
                                recording
                                if !tablet { hydration }
                                mealJournal
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        nutrition
                        recording
                        hydration
                        journalLink
                        mealJournal
                    }
                    weekReview
                }
                .foregroundStyle(OxygenColor.fieldInk)
                .padding(.horizontal, tablet || tallPage ? 40 : 20)
                .padding(.top, wide ? 18 : 12).padding(.bottom, 42)
                .frame(maxWidth: wide ? 1120 : tallPage ? 736 : 590, alignment: .leading)
                .frame(maxWidth:.infinity)
                .animation(motion,value:meals.map(\.id))
                .animation(motion,value:diet.water(on:.now))
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { viewport = $0 }
            .oxygenCanvas()
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showTrends) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            rangeControl
                            calorieChart
                            if buckets.contains(where:{ $0.value > 0 }) {
                                DisclosureGroup("Chart values",isExpanded:$showsValues) { valuesList }
                            }
                        }
                        .padding(20)
                    }
                    .background(OxygenColor.canvas)
                    .navigationTitle(healthText("trends"))
                    .toolbar { Button("Done") { showTrends = false } }
                }
                .modifier(EnergyTransition(space:energyTransition))
                .oxygenFloatingSheet()
            }
            .fullScreenCover(isPresented: $showsStory) {
                MealStoryView(
                    calories: todayTotals.calories,
                    protein: todayTotals.protein,
                    meals: meals.count,
                    goal: goal,
                    day: today
                )
            }
        }
    }

    @State private var viewport: CGSize = .zero
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var energyTransition
    @Environment(\.journalWidth) private var journalWidth
    private var width:CGFloat { journalWidth ?? viewport.width }
    // With the sidebar open, a portrait iPad can offer two narrow columns
    // but has room for the complete day's schedule below a full-size dial.
    private var tallPage: Bool {
        width >= 540 && viewport.height >= max(880, width * 1.28)
    }
    private var wide:Bool { !tallPage && width >= 540 && typeSize <= .xLarge }
    private var tablet:Bool { wide && width >= 830 && UIDevice.current.userInterfaceIdiom == .pad }
    private var motion:Animation? { reduceMotion ? nil : .spring(response:0.42,dampingFraction:0.88) }

    private var dayHeading:some View {
        JournalHeading(icon: "square.grid.2x2", openLabel: healthText("spaces"),
                       shareLabel: healthText("share"), share: {
            TouchFeedback.shared.play(.expand)
            showsStory = true
        }) {
            VStack(alignment:.leading,spacing:3) {
                Text(today, format:.dateTime.weekday(.wide).month(.wide).day())
                    .font(.face(.subheadline,.medium)).foregroundStyle(OxygenColor.fieldSecondary)
                Text(healthText("today")).font(JournalInk.title)
                    .accessibilityAddTraits(.isHeader)
            }
        } destination: {
            MealSpacesView(entries:meals,open:log.openMeal) { type in
                logToday(log.manual)
                if let type { viewModel.draftMealType = type }
            }
        }
    }

    private var nutrition: some View {
        let column = tallPage || wide || typeSize > .large || width < 354
        let layout = column ? AnyLayout(VStackLayout(spacing: tallPage ? 18 : 10)) : AnyLayout(HStackLayout(spacing: 17))
        let diameter: CGFloat
        if tallPage { diameter = min(436, width * 0.66, viewport.height * 0.35) }
        else if column { diameter = min(tablet ? 340 : 258, wide ? (width - 74) * 0.47 : 210) }
        else { diameter = min(174, width * 0.38) }
        return VStack(alignment: .leading, spacing: 14) {
            Button {
                TouchFeedback.shared.play(.expand)
                showTrends = true
            } label: {
                layout {
                    TimelineView(.everyMinute) { clock in
                        JournalPlate(meals: meals, drinks: diet.sips, now: clock.date, diameter: diameter)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Label(healthText("energy"), icon: "flame.fill")
                            Spacer(minLength: 0)
                            Image(icon: "chart.xyaxis.line")
                        }
                        .font(.face(.subheadline, .semibold)).foregroundStyle(JournalInk.energy)
                        if meals.isEmpty {
                            Text(healthText("start")).font(.face(tallPage ? .title : .title2, design: .serif, weight: .semibold))
                            if tablet || !wide {
                                Text(healthText("hint")).font(.subheadline)
                                    .foregroundStyle(OxygenColor.fieldSecondary)
                            }
                            if let goal {
                                Text(healthText("onboarding.goals") + "  " + energy(goal))
                                    .font(.subheadline.monospacedDigit())
                            }
                        } else {
                            let kcal = todayTotals.calories
                            Text(energy(kcal)).font(.face(.title, .medium)).monospacedDigit()
                                .contentTransition(.numericText(value: kcal)).lineLimit(1).minimumScaleFactor(0.65)
                            if let goal {
                                HStack {
                                    Text(energy(goal)).foregroundStyle(OxygenColor.fieldSecondary)
                                    Spacer(minLength: 4)
                                    Text((kcal / goal).formatted(.percent.precision(.fractionLength(0))))
                                }.font(.subheadline.monospacedDigit())
                                JournalFill(ratio: kcal / goal, ink: JournalInk.energy)
                            }
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity).multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(OxygenPressStyle())
            .accessibilityLabel(healthText("trends"))
            .accessibilityValue(meals.isEmpty ? healthText("empty") : energy(todayTotals.calories))
            .accessibilityIdentifier("health.energy")
            .matchedTransitionSource(id:"energy",in:energyTransition)
            if !meals.isEmpty {
                macro(healthText("protein"),todayTotals.protein,OxygenColor.accent,target:profile?.proteinGoalGrams)
                macro(healthText("carbs"),todayTotals.carbs,OxygenColor.grain)
                macro(healthText("fat"),todayTotals.fat,OxygenColor.fruit)
            }
        }
    }

    private func energy(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + " kcal"
    }

    private func macro(_ title:String,_ value:Double,_ ink:Color,target:Double? = nil) -> some View {
        VStack(spacing:7) {
            LabeledContent {
                Text(value.formatted(.number.precision(.fractionLength(0...1))) +
                     (target.map { $0 > 0 ? " / "+$0.formatted(.number.precision(.fractionLength(0...1))) : "" } ?? "")+" g")
                    .font(.body.monospacedDigit().weight(.medium))
                    .foregroundStyle(OxygenColor.fieldInk).contentTransition(.numericText(value:value))
            } label: {
                Text(title).font(.face(.subheadline,.medium)).foregroundStyle(ink)
            }
            if let target, target > 0 { JournalFill(ratio:value / target,ink:ink) }
        }.accessibilityElement(children:.combine)
    }

    private var hydration: some View {
        let amount = diet.water(on: today)
        let target = diet.waterGoalMilliliters
        let last = diet.sips.last { Calendar.current.isDateInToday($0.timestamp) }
        let stacked = typeSize.isAccessibilitySize
        let row = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 10) {
            row {
                Button { openTab(.water) } label: {
                    HStack(spacing: 6) {
                        Label(healthText("water"), icon: "drop.fill").foregroundStyle(JournalInk.water)
                        Image(icon: "chevron.forward").font(.face(.caption, .semibold)).foregroundStyle(.secondary)
                    }.font(.headline).frame(minHeight: 44)
                }.buttonStyle(OxygenPressStyle())
                if !stacked { Spacer(minLength: 0) }
                Button {
                    diet.addWater(milliliters: 250)
                    latestSip = diet.sips.last?.id
                    TouchFeedback.shared.play(amount < target && diet.water(on: .now) >= target ? .waterGoal : .pour)
                } label: {
                    Text(verbatim: "+ 250 ml").font(.face(.subheadline, .semibold))
                        .foregroundStyle(JournalInk.water).frame(minHeight: 32)
                }.buttonStyle(.glass).accessibilityIdentifier("health.water.add")
            }
            HStack {
                Text(amount.formatted() + " / " + target.formatted() + " ml")
                    .font(.body.monospacedDigit().weight(.medium)).contentTransition(.numericText(value: Double(amount)))
                Spacer(minLength: 0)
                if let last, latestSip == last.id {
                    Button {
                        diet.undoLastSip()
                        latestSip = nil
                        TouchFeedback.shared.play(.retract)
                    } label: { Image(icon: "arrow.uturn.backward").frame(width: 44, height: 44) }
                    .accessibilityLabel(L10n.string("Undo")).accessibilityIdentifier("health.water.undo")
                    .buttonStyle(OxygenPressStyle())
                }
            }
            JournalFill(ratio: Double(amount) / Double(max(1, target)), ink: JournalInk.water)
        }
    }

    private var weekReview: some View {
        TimelineView(.everyMinute) { clock in
            let week = JournalDay.week(entries: entries, sips: diet.sips, now: clock.date)
            if week.contains(where: { $0.meals > 0 || $0.water > 0 }) {
                JournalReview(days: week) { day in
                    viewModel.selectedDate = day
                    openTab(.meals)
                }.padding(.top, 8)
            }
        }
    }

    private func logToday(_ action: () -> Void) {
        viewModel.selectedDate = .now
        action()
    }

    private var journalLink: some View {
        Button {
            viewModel.selectedDate = .now
            openTab(.meals)
        } label: {
            HStack(spacing: 8) {
                Text(healthText("journal")).font(.face(.title3, design: .serif, weight: .semibold))
                Image(icon: "chevron.forward").font(.face(.subheadline, .semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(OxygenPressStyle()).accessibilityIdentifier("health.journal")
    }

    // The schedule remains usable after logging the first sip or meal.
    private var mealJournal: some View {
        let groups = Dictionary(grouping: meals, by: \.mealType)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(MealType.allCases) { type in
                let logged = groups[type] ?? []
                if logged.isEmpty, let window = MealWindow.all.first(where: { $0.type == type }) {
                    Button {
                        logToday(log.manual)
                        viewModel.draftMealType = type
                    } label: {
                        HStack(spacing: 10) {
                            Image(icon: type.systemImage).foregroundStyle(OxygenColor.accent)
                                .frame(width: 24).accessibilityHidden(true)
                            Text(healthText(type.rawValue)).font(.face(.body, .medium))
                            Spacer(minLength: 0)
                            Text(window.localTime).font(.footnote.monospacedDigit()).foregroundStyle(OxygenColor.fieldSecondary)
                            Image(icon: "plus").foregroundStyle(OxygenColor.accent)
                        }.frame(minHeight: tallPage ? 56 : 50).contentShape(Rectangle())
                    }.buttonStyle(OxygenPressStyle())
                    .accessibilityLabel(healthText(type.rawValue))
                    .accessibilityValue(window.localTime)
                    .accessibilityHint(healthText("logMeal"))
                    .accessibilityIdentifier("health.plan." + type.rawValue)
                }
                ForEach(logged) { meal in
                    Button { log.openMeal(meal) } label: {
                        MealRowView(meal: meal)
                    }.buttonStyle(OxygenPressStyle()).transition(.opacity)
                }
            }
        }
    }

    private var recording:some View {
        let vertical = typeSize.isAccessibilitySize
        let arrangement = vertical ? AnyLayout(VStackLayout(spacing:0)) : AnyLayout(HStackLayout(spacing:0))
        return arrangement {
            launcher("camera","camera",log.takePhoto)
            launcher("photos","photo.on.rectangle",log.choosePhoto)
            launcher("write","square.and.pencil",log.manual)
        }
        .padding(5)
        .glassEffect(.regular,in:RoundedRectangle(cornerRadius:26,style:.continuous))
    }

    private func launcher(_ key:String,_ symbol:String,_ action:@escaping () -> Void) -> some View {
        Button { logToday(action) } label: {
            VStack(spacing:5) {
                Image(icon:symbol).font(.face(.title3,.medium)).foregroundStyle(OxygenColor.accent)
                Text(healthText(key)).font(.face(.subheadline,.medium)).fixedSize(horizontal:false,vertical:true)
            }.padding(.vertical,7).frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(OxygenPressStyle()).accessibilityIdentifier("health.log."+key)
    }

    private var rangeControl: some View {
        Picker("Chart range", selection: $span) {
            ForEach(NutritionSeries.Span.allCases) { item in
                Text(item.shortTitle).tag(item).accessibilityLabel(item.accessibilityName)
            }
        }.pickerStyle(.segmented)
            .onChange(of:span) { point = nil; TouchFeedback.shared.play(.detent) }
    }

    @ViewBuilder private var calorieChart: some View {
        let series = buckets
        let selection = series.first { $0.id == point }
        if series.contains(where: { $0.value > 0 }) {
            VStack(alignment:.leading,spacing:16) {
                Text(selection.map { $0.accessibilityLabel+" · "+$0.value.formatted(.number.precision(.fractionLength(0)))+" kcal" }
                     ?? NutritionSeries.summary(for:series))
                    .font(.headline.monospacedDigit())
                    .contentTransition(.numericText())
                    .fixedSize(horizontal:false,vertical:true)
                Chart(series) { bucket in
                    BarMark(x:.value("Date",bucket.id),y:.value("kcal",bucket.value),width:.ratio(0.58))
                        .foregroundStyle(JournalInk.energy.opacity((point ?? series.last?.id) == bucket.id ? 1 : 0.46))
                        .cornerRadius(4)
                        .accessibilityLabel(bucket.accessibilityLabel)
                        .accessibilityValue(bucket.value.formatted()+" kcal")
                }
                .chartXAxis {
                    AxisMarks(values:series.map(\.id)) { mark in
                        if let label = series.first(where:{ $0.id == mark.as(String.self) })?.label {
                            AxisValueLabel { Text(label).font(.caption2) }
                        }
                    }
                }
                .chartXSelection(value:$point)
                .frame(height:212)
                .onChange(of:point) { _,value in if value != nil { TouchFeedback.shared.play(.detent) } }
                .animation(motion,value:span)
            }
        } else {
            InkState(kind:.meal,title:healthText("empty"))
        }
    }

    private var valuesList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(buckets) { bucket in
                HStack {
                    Text(bucket.accessibilityLabel)
                    Spacer()
                    Text("\(Int(bucket.value.rounded())) kcal")
                        .monospacedDigit()
                }
                .font(.subheadline.weight(bucket.isCurrent ? .bold : .regular))
                .foregroundStyle(OxygenColor.fieldInk)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .oxygenGlass(cornerRadius: 22, interactive: false)
        .accessibilityLabel("Chart values")
    }

}

private struct EnergyTransition: ViewModifier {
    let space: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content:Content) -> some View {
        if reduced { content }
        else { content.navigationTransition(.zoom(sourceID:"energy",in:space)) }
    }
}

// MARK: - Share story

struct MealStoryView: View {
    @State private var sharingProgress = false
    var calories: Double
    var protein: Double
    var meals: Int
    var goal: Double?
    var day: Date

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    var body: some View {
        ZStack {
            LinearGradient(colors: page == 0 ? [Color(red: 0.33, green: 0.11, blue: 0.07), .black] : [OxygenColor.canvasLift, OxygenColor.canvas],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: page)
            VStack(spacing: 24) {
                header.padding(.horizontal, 24)
                TabView(selection: $page) {
                    numberPage.padding(.horizontal, 24).blur(radius: page == 0 || reduceMotion ? 0 : 10).tag(0)
                    posterPage.padding(.horizontal, 24).blur(radius: page == 1 || reduceMotion ? 0 : 10).tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : OxygenMotion.selectionSpring, value: page)
                pageSwitch.padding(.horizontal, 24)
                Button { sharingProgress = true } label: {
                    Label("Share", icon: "square.and.arrow.up")
                        .frame(maxWidth: 220, minHeight: 44)
                }
                .sheet(isPresented: $sharingProgress) { LocalTextShareSheet(text: shareText) }
                .oxygenGlassButton(prominent: true)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
        }
    }

    private var header: some View {
        HStack {
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(icon: "xmark")
                    .font(.face(.body,.bold))
                    .frame(width: 44, height: 44)
            }
            .oxygenGlassButton(shape: .circle)
            .foregroundStyle(page == 0 ? Color.white : OxygenColor.fieldInk)
            .accessibilityLabel("Close")
        }
    }

    private var numberPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text(Int(calories.rounded()).formatted())
                .font(.face(size: 120, weight: .black, design: .serif))
                .foregroundStyle(Color(red: 1, green: 0.66, blue: 0.49))
                .minimumScaleFactor(0.3)
                .lineLimit(1)
                .accessibilityHidden(true)
            Text("kcal")
                .font(.face(size: 40, weight: .medium, design: .serif))
                .italic()
                .foregroundStyle(.white)
            Text(shareText)
                .font(.face(.title3,.semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var posterPage: some View {
        VStack(spacing: 18) {
            Spacer()
            VStack(alignment: .leading, spacing: 18) {
                Image(icon: "fork.knife")
                    .font(.face(size: 36, weight: .bold))
                    .foregroundStyle(OxygenColor.fieldInk)
                    .frame(width: 84, height: 84)
                    .background(Circle().fill(OxygenColor.fieldSecondary.opacity(0.25)))
                    .accessibilityHidden(true)
                Text("Daily nutrition")
                    .font(.face(size: 40, weight: .black, design: .serif))
                    .foregroundStyle(OxygenColor.fieldInk)
                    .minimumScaleFactor(0.6)
                    .lineLimit(2)
                HStack {
                    posterStat(Int(calories.rounded()).formatted(), "kcal")
                    posterStat("\(meals)", "Meals")
                    posterStat(day.formatted(.dateTime.month(.abbreviated).day().year(.twoDigits)), "Day")
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .oxygenGlass(cornerRadius: 32, interactive: false)
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private func posterStat(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.face(.title2, weight: .bold))
                .foregroundStyle(OxygenColor.fieldInk)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .font(.caption)
                .foregroundStyle(OxygenColor.fieldSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pageSwitch: some View {
        HStack(spacing: 12) {
            pageButton("Numbers", index: 0)
            pageButton("Card", index: 1)
        }
    }

    private func pageButton(_ title: String, index: Int) -> some View {
        Button(title) { if page != index { TouchFeedback.shared.play(.detent); page = index } }
            .foregroundStyle(page == 0 ? Color.white : OxygenColor.fieldInk)
            .font(.body.weight(page == index ? .bold : .semibold))
            .frame(minWidth: 88, minHeight: 44)
            .oxygenGlassButton(prominent: page == index)
            .accessibilityAddTraits(page == index ? .isSelected : [])
    }

    private var shareText: String {
        let kcal = Int(calories.rounded())
        let when = day.formatted(date: .abbreviated, time: .omitted)
        let count = meals == 1 ? "1 meal" : "\(meals) meals"
        var line = "\(kcal) kcal logged in Veloxity Health on \(when). \(count), \(Int(protein.rounded())) g protein."
        if let goal {
            line += " Daily goal \(Int(goal.rounded())) kcal."
        }
        return line
    }
}

private struct JournalReview: View {
    let days: [JournalDay]
    let openDay: (Date) -> Void
    @State private var metric: Metric?
    @State private var selected: Date?
    @State private var summary: String?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced
    private enum Metric: String, CaseIterable {
        case water, energy, protein, carbs, fat
        var ink: Color {
            switch self {
            case .water: JournalInk.water
            case .energy: JournalInk.energy
            case .protein: OxygenColor.accent
            case .carbs: OxygenColor.grain
            case .fat: OxygenColor.fruit
            }
        }
        var unit: String { self == .water ? "ml" : self == .energy ? "kcal" : "g" }
        func value(_ day: JournalDay) -> Double? {
            if self == .water { return day.water > 0 ? Double(day.water) : nil }
            guard day.meals > 0 else { return nil }
            switch self {
            case .energy: return day.energy
            case .protein: return day.protein
            case .carbs: return day.carbs
            case .fat: return day.fat
            case .water: return nil
            }
        }
    }

    var body: some View {
        let options = Metric.allCases.filter { m in days.contains { m.value($0) != nil } }
        let active = metric.flatMap { options.contains($0) ? $0 : nil } ?? options.first ?? .water
        let values = days.compactMap(active.value)
        let peak = max(1, values.max() ?? 0)
        let mean = values.reduce(0,+) / Double(max(1, values.count))
        let focus = days.first { $0.id == selected }
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(); selector(active, options) }
                VStack(alignment: .leading) { heading; selector(active, options) }
            }
            if let summary {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Apple Intelligence", icon: "apple.intelligence")
                        .font(.face(.caption,.semibold)).foregroundStyle(OxygenColor.accent)
                    Text(summary).font(.body).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(focus?.id.formatted(.dateTime.month().day()) ?? healthText("recordedAverage"))
                    .font(.subheadline).foregroundStyle(OxygenColor.fieldSecondary)
                Text(reading(focus.map { active.value($0) } ?? mean, active))
                    .font(.face(.title2,.semibold).monospacedDigit())
                    .contentTransition(.numericText())
            }
            if let focus {
                Button { openDay(focus.id) } label: {
                    Label(healthText("journal"), icon: "calendar")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(OxygenPressStyle())
                .accessibilityIdentifier("health.week.open")
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(days) { day in
                    let value = active.value(day)
                    let picked = focus?.id == day.id
                    Button {
                        TouchFeedback.shared.play(.detent)
                        selected = picked ? nil : day.id
                    } label: {
                        VStack(spacing: 8) {
                            Group {
                                if let value {
                                    Capsule().fill(active.ink.opacity(focus == nil || picked ? 1 : 0.35))
                                        .frame(width: 16, height: max(3, 66 * value / peak))
                                } else {
                                    Text("–").foregroundStyle(OxygenColor.fieldSecondary)
                                }
                            }.frame(height: 68, alignment: .bottom)
                            Text(day.id, format: .dateTime.weekday(.narrow))
                                .font(.face(.caption,.semibold)).foregroundStyle(picked ? active.ink : OxygenColor.fieldSecondary)
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel(day.id.formatted(date: .complete, time: .omitted))
                    .accessibilityValue(reading(value, active))
                    .accessibilityAddTraits(picked ? .isSelected : [])
                }
            }
        }
        .animation(reduced ? nil : .smooth(duration: 0.28), value: active)
        .animation(reduced ? nil : .snappy(duration: 0.24), value: selected)
        .task(id: days) {
            summary = nil
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            let result = await FoundationModelsService.shared.journalInsight(days: days, language: locale.identifier)
            if !Task.isCancelled { summary = result }
        }
    }

    private var heading: some View {
        Text(healthText("lastWeek")).font(.face(.title3,.semibold)).accessibilityAddTraits(.isHeader)
    }

    private func selector(_ active: Metric, _ options: [Metric]) -> some View {
        HStack(spacing: 8) {
            Text(healthText(active.rawValue)).foregroundStyle(active.ink)
            if options.count > 1 { ChoiceMark(count: options.count, at: options.firstIndex(of: active)) }
        }.font(.face(.subheadline,.semibold)).frame(minHeight: 36).unfolds("", selection: Binding(get: { active }, set: { metric = $0 })) {
            ForEach(options, id: \.self) { Text(healthText($0.rawValue)).tag($0) }
        }.allowsHitTesting(options.count > 1)
    }

    private func reading(_ value: Double?, _ metric: Metric) -> String {
        guard let value else { return healthText("notLogged") }
        return value.formatted(.number.precision(.fractionLength(0...1))) + " " + metric.unit
    }
}
