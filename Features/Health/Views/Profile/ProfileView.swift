import SwiftUI
import SwiftData
import UIKit
import UserNotifications

struct ProfileView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [HealthProfile]
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var entries: [MealEntry]
    @Bindable var viewModel: ProfileViewModel

    @State private var showsEditor = false
    @State private var showsStory = false
    @State private var remindersDenied = false
    @Environment(\.openURL) private var openURL
    @State private var diet = DietLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var profile: HealthProfile {
        viewModel.ensureProfile(context: modelContext, profiles: profiles)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    goals
                    VStack(alignment: .leading, spacing: 0) {
                        reminders.frame(minHeight: 52)
                        Button {
                            Task { await viewModel.requestHealthAccess(for: profile) }
                        } label: {
                            HStack {
                                Label("Import from Apple Health", icon: "heart")
                                Spacer()
                                if viewModel.isSyncingHealth { ProgressView() }
                                else { Image(icon: "arrow.down").font(.face(.footnote,.semibold)) }
                            }
                            .frame(minHeight: 52).contentShape(Rectangle())
                        }
                        .disabled(viewModel.isSyncingHealth)
                        if let message = viewModel.errorMessage ?? viewModel.statusMessage {
                            Text(message).font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
                        } else if let synced = profile.lastHealthKitSync {
                            Text("Last imported \(synced.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
                        }
                    }
                    journal
                    VStack(alignment: .leading, spacing: 12) {
                        if let bmi = profile.bmi {
                            LabeledContent("BMI", value: "\(bmi.formatted(.number.precision(.fractionLength(1)))) · \(profile.bmiCategory ?? "")")
                        }
                        let total = entries.reduce(0) { $0 + $1.calories }
                        LabeledContent("Lifetime energy", value: "\(Int(total.rounded()).formatted()) kcal")
                        let since = entries.last?.timestamp ?? diet.memberSince
                        Text("Journal started \(since.formatted(date: .abbreviated, time: .omitted))")
                            .font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
                    }.font(.subheadline.monospacedDigit())
                }
                .font(.face(.body,.medium))
                .buttonStyle(OxygenPressStyle())
                .foregroundStyle(OxygenColor.fieldInk)
                .frame(maxWidth: 560, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(OxygenColor.canvas)
            .navigationTitle(L10n.string("health.profile.health_settings", table: .health))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("health.settings.close")
                }
            }
            .oxygenDietDestinations()
            .sheet(isPresented: $showsEditor) {
                ProfileEditor(profile: profile, viewModel: viewModel)
            }
            .fullScreenCover(isPresented: $showsStory) {
                let today = entries.filter { Calendar.current.isDateInToday($0.timestamp) }
                MealStoryView(
                    calories: today.reduce(0) { $0 + $1.calories },
                    protein: today.reduce(0) { $0 + $1.proteinGrams },
                    meals: today.count,
                    goal: profile.dailyCalorieGoal,
                    day: .now
                )
            }
        }
        .tint(OxygenColor.accent)
        .presentationDragIndicator(.visible)
    }

    private var journal: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Journal").font(.face(.title3,.semibold)).padding(.bottom, 8)
            ProfileCardRow(year: Date.now.formatted(.dateTime.year()))
            NavigationLink(value: DietRoute.plan) {
                ProfileActionRow(title: "Meal plan", symbol: "fork.knife")
            }
            Button { TouchFeedback.shared.play(.expand); showsStory = true } label: {
                ProfileActionRow(title: "Share today", symbol: "square.and.arrow.up")
            }
            NavigationLink(value: DietRoute.about) {
                ProfileActionRow(title: "About Health", symbol: "info.circle")
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private var goals: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(diet.displayName.isEmpty ? "Daily goals" : diet.displayName)
                    .font(.face(.title,.semibold)).tracking(-0.6)
                Spacer()
                Button { TouchFeedback.shared.play(.expand); showsEditor = true } label: {
                    Label("Edit", icon: "pencil")
                        .font(.face(.subheadline,.semibold))
                        .foregroundStyle(OxygenColor.accent)
                        .frame(minHeight: 44)
                }
                .disabled(viewModel.isSyncingHealth)
                .accessibilityLabel("Edit")
                .accessibilityHint("Edit health details and water goal")
            }
            if !diet.displayName.isEmpty { Text("Daily goals").font(.headline) }
            layout {
                goal("Water", value: Double(diet.waterGoalMilliliters), unit: "ml")
                goal("Energy", value: profile.dailyCalorieGoal, unit: "kcal")
                goal("Protein", value: profile.proteinGoalGrams, unit: "g")
            }
            if profile.dailyCalorieGoal == nil {
                Text("Add height, weight and birth year to estimate daily energy and protein.")
                    .font(.subheadline).lineSpacing(2).foregroundStyle(OxygenColor.fieldSecondary)
            }
        }
    }

    private func goal(_ title: String, value: Double?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map { Int($0).formatted() } ?? "—")
                    .font(.face(.title2,.semibold).monospacedDigit()).tracking(-0.5)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: value)
                Text(unit).font(.footnote).foregroundStyle(OxygenColor.fieldSecondary)
            }
            .lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value.map { "\(Int($0).formatted()) \(unit)" } ?? "Not set")
    }

    private var reminders: some View {
        Toggle(isOn: Bindable(diet).mealReminders) { Label(L10n.string("health.profile.meal_reminders", table: .health), icon: "bell") }
            .toggleStyle(ReminderSwitchStyle())
            .onChange(of: diet.mealReminders) { _, enabled in
                guard enabled else { return }
                Task {
                    await MealReminderScheduler.requestAuthorizationIfNeeded()
                    let settings = await UNUserNotificationCenter.current().notificationSettings()
                    if settings.authorizationStatus == .denied {
                        diet.mealReminders = false
                        remindersDenied = true
                    }
                }
            }
            .alert("Notifications are off", isPresented: $remindersDenied) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Allow notifications in Settings to receive meal reminders.") }
    }
}

private struct ReminderSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            HStack {
                configuration.label
                Spacer()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture { configuration.isOn.toggle() }
            Control(enabled: configuration.$isOn).fixedSize()
        }
        .accessibilityRepresentation {
            Toggle(L10n.string("health.profile.meal_reminders", table: .health), isOn: configuration.$isOn).toggleStyle(.switch)
        }
    }

    private struct Control: UIViewRepresentable {
        @Binding var enabled: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeUIView(context: Context) -> AccentSwitch {
            let toggle = AccentSwitch()
            toggle.addAction(UIAction { action in
                guard let control = action.sender as? UISwitch else { return }
                enabled = control.isOn
            }, for: .valueChanged)
            return toggle
        }
        func updateUIView(_ toggle: AccentSwitch, context: Context) {
            if toggle.isOn != enabled {
                toggle.setOn(enabled, animated: !reduceMotion && toggle.window != nil)
            }
        }
    }
}

struct ProfileEditor: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    var profile: HealthProfile
    @Bindable var viewModel: ProfileViewModel

    @State private var diet = DietLibrary.shared
    @State private var nameText = ""
    @State private var waterText = ""
    @State private var heightText = ""
    @State private var weightText = ""
    @State private var birthYearText = ""
    @State private var allergiesText = ""
    @State private var conditionsText = ""
    @State private var sex: BiologicalSex = .unspecified
    @State private var activity = 1.375
    @State private var validationError: String?
    @State private var bloodTypeText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Journal").font(.face(.title3,.semibold)).padding(.bottom, 8)
                    labeledField("Name", text: $nameText, keyboard: .default)
                    labeledField("Water goal (ml)", text: $waterText, keyboard: .numberPad)
                    Text("Measurements").font(.face(.title3,.semibold)).padding(.top, 28).padding(.bottom, 8)
                    labeledField("Height (cm)", text: $heightText, keyboard: .decimalPad)
                    labeledField("Weight (kg)", text: $weightText, keyboard: .decimalPad)
                    labeledField("Birth year", text: $birthYearText, keyboard: .numberPad)
                    HStack {
                        Text("Sex")
                        Spacer()
                        Choice("Sex", selection: $sex) {
                            ForEach(BiologicalSex.allCases) { sex in
                                Text(sex.displayName).tag(sex)
                            }
                        }
                    }.frame(minHeight: 48)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Activity", value: activityLabel(activity))
                        Slider(value: $activity, in: 1.2...1.9, step: 0.025)
                            .accessibilityLabel("Activity")
                            .accessibilityValue(activityLabel(activity))
                    }
                    .padding(.top, 16)
                    Text("Diet and health").font(.face(.title3,.semibold)).padding(.top, 28).padding(.bottom, 8)
                    labeledField("Blood type", text: $bloodTypeText, keyboard: .default)
                    labeledField("Allergies", text: $allergiesText, keyboard: .default)
                    labeledField("Conditions", text: $conditionsText, keyboard: .default)
                    Text("Separate multiple allergies or conditions with commas.")
                        .font(.footnote).foregroundStyle(OxygenColor.fieldSecondary).padding(.top, 12)
                }
                .frame(maxWidth: 560, alignment: .leading).padding(20).frame(maxWidth: .infinity)
            }
            .background(OxygenColor.canvas)
            .tint(OxygenColor.accent)
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("health.details.close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear(perform: syncFields)
            .alert("Check your details", isPresented: Binding(
                get: { validationError != nil }, set: { if !$0 { validationError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(validationError ?? "") }
        }
    }

    private func labeledField(
        _ title: String,
        text: Binding<String>,
        keyboard: UIKeyboardType
    ) -> some View {
        LabeledContent(title) {
            TextField(title == "Water goal (ml)" ? "Required" : "Optional", text: text, axis: .vertical)
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
                .frame(minHeight: 48)
                .accessibilityLabel(title)
        }
        .overlay(alignment: .bottom) { Divider() }
    }

    private func activityLabel(_ value: Double) -> String {
        switch value {
        case ..<1.3: return "Sedentary"
        case ..<1.5: return "Lightly active"
        case ..<1.7: return "Moderately active"
        case ..<1.85: return "Very active"
        default: return "Extra active"
        }
    }

    private func syncFields() {
        sex = profile.biologicalSex
        activity = profile.activityMultiplier
        nameText = diet.displayName
        waterText = String(diet.waterGoalMilliliters)
        heightText = profile.heightCm.map { String($0) } ?? ""
        weightText = profile.weightKg.map { String($0) } ?? ""
        birthYearText = profile.birthYear.map(String.init) ?? ""
        allergiesText = profile.allergiesText
        conditionsText = profile.conditionsText
        bloodTypeText = profile.bloodTypeRaw ?? ""
    }

    private func save() {
        let height = Double(heightText.replacingOccurrences(of: ",", with: "."))
        let weight = Double(weightText.replacingOccurrences(of: ",", with: "."))
        let birthYear = Int(birthYearText)
        guard let water = Int(waterText), (1...100000).contains(water) else {
            validationError = "Enter a positive water goal in milliliters."
            return
        }
        guard (heightText.isEmpty || (1...300).contains(height ?? 0)),
              (weightText.isEmpty || (0.1...1000).contains(weight ?? 0)) else {
            validationError = "Check the height in centimeters and weight in kilograms."
            return
        }
        guard birthYearText.isEmpty || (1900...Calendar.current.component(.year, from: .now)).contains(birthYear ?? 0) else {
            validationError = "Enter a four-digit birth year."
            return
        }
        profile.biologicalSex = sex
        profile.activityMultiplier = activity
        profile.heightCm = height
        profile.weightKg = weight
        profile.birthYear = birthYear
        profile.allergiesText = allergiesText
        profile.conditionsText = conditionsText
        profile.bloodTypeRaw = bloodTypeText.isEmpty ? nil : bloodTypeText
        viewModel.saveManualEdits(profile, context: modelContext)
        guard viewModel.errorMessage == nil else {
            validationError = viewModel.errorMessage
            return
        }
        diet.displayName = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        diet.waterGoalMilliliters = water
        TouchFeedback.shared.play(.confirm)
        dismiss()
    }
}
