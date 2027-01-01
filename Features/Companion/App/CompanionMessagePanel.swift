import SwiftUI

/// When she may write first, then what she wrote. Nothing changes until Save.
struct CompanionMessagePanel: View {
    let character: CompanionCharacter
    let limit: CGFloat
    let back: () -> Void
    @Binding var unsaved: Bool
    @ObservedObject private var store = CompanionMessages.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Draft: Equatable {
        var settings = ProactiveMessageScheduler.Settings()
        var online = false
        var hidden = true
    }
    @State private var draft = Draft()
    @State private var saved = Draft()
    @State private var saving = false
    @State private var editingHours = false
    @State private var editingEnd = false

    private func label(_ key: String) -> String { companionText("companion." + key) }
    private func clock(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: { Self.date(minutes.wrappedValue) }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }
    private static func date(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
    }
    private func duration(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
    private var gaps: [Int] {
        Array(Set([15, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1440, draft.settings.minimumIntervalMinutes])).sorted()
    }
    private var hours: String {
        [draft.settings.quietStartMinute, draft.settings.quietEndMinute]
            .map { Self.date($0).formatted(date: .omitted, time: .shortened) }.joined(separator: " – ")
    }

    var body: some View {
        VStack(spacing: 0) {
            CompanionPageHeader(title: label("messages"), cancel: draft == saved ? nil : label("keep"), back: back) {
                CompanionPrimaryAction(title: label("save"), busy: saving, enabled: draft != saved && store.available, action: save)
                    .accessibilityIdentifier("companion.messages.save")
            }
            CompanionPageScroll(limit: limit - 50) {
                Toggle(isOn: $draft.settings.enabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(format: label("messagesFrom"), character.name))
                        Text(label(draft.online ? "cloudNotice" : "localNotice"))
                            .font(.footnote).foregroundStyle(CompanionInk.quiet)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!store.available).padding(.vertical, 8)
                .accessibilityIdentifier("companion.messages.enabled")
                if !store.available {
                    Text(label("messagesTemporary")).font(.footnote).foregroundStyle(CompanionInk.quiet)
                        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                }
                if draft.settings.enabled {
                    CompanionRule()
                    schedule
                    CompanionRule()
                    privacy
                }
                if let issue = store.issue {
                    Text(issue).font(.footnote).foregroundStyle(Color(uiColor: .systemRed)).padding(.vertical, 8)
                }
                history
            }
        }
        .tint(CompanionInk.accent)
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: draft.settings.enabled)
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: editingHours)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.messages.panel")
        .onAppear {
            let thread = store.thread(character)
            draft = Draft(settings: thread.state.settings, online: thread.online, hidden: thread.hide)
            saved = draft
        }
        .onChange(of: draft == saved) { _, same in unsaved = !same }
        .onDisappear { unsaved = false }
        .task { await store.pull(); store.read(character) }
    }

    @ViewBuilder private var schedule: some View {
        CompanionChoice(title: label("frequency"), selection: $draft.settings.frequency,
                        choices: [.quiet, .occasional, .balanced, .active, .custom], id: "companion.messages.frequency") {
            label($0.rawValue)
        }
        if draft.settings.frequency == .custom {
            CompanionChoice(title: label("limit"), selection: $draft.settings.customDailyCap, choices: Array(1...6),
                            id: "companion.messages.limit") { $0.formatted() }
        }
        CompanionChoice(title: label("gap"), selection: $draft.settings.minimumIntervalMinutes, choices: gaps,
                        id: "companion.messages.gap", label: duration)
        Button { editingHours.toggle() } label: {
            CompanionRow(title: label("quietHours")) {
                Text(hours).monospacedDigit().foregroundStyle(CompanionInk.accent)
            }.contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(editingHours ? .isSelected : [])
        .accessibilityIdentifier("companion.messages.hours")
        if editingHours {
            VStack(alignment: .leading, spacing: 0) {
                CompanionTabs(choices: [(false, label("quietStart"), "companion.messages.start"),
                                        (true, label("quietEnd"), "companion.messages.end")], selected: editingEnd) { editingEnd = $0 }
                DatePicker(label(editingEnd ? "quietEnd" : "quietStart"),
                           selection: clock(editingEnd ? $draft.settings.quietEndMinute : $draft.settings.quietStartMinute),
                           displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity).frame(height: 130).clipped()
                    .id(editingEnd)
            }.transition(.opacity)
        }
        Toggle(label("pause"), isOn: Binding(
            get: { (draft.settings.pausedUntil ?? .distantPast) > Date() },
            set: { draft.settings.pausedUntil = $0 ? Date().addingTimeInterval(86_400) : nil }))
            .frame(minHeight: 46)
    }

    @ViewBuilder private var privacy: some View {
        Toggle(label("hide"), isOn: $draft.hidden).frame(minHeight: 46)
        Toggle(label("remote"), isOn: $draft.online).frame(minHeight: 46)
            .disabled(HybridRuntime.requiresDevice && !draft.online)
    }

    @ViewBuilder private var history: some View {
        let lines = store.thread(character).lines
        if !lines.isEmpty {
            CompanionRule()
            Text(label("history")).font(.face(.subheadline,.semibold)).accessibilityAddTraits(.isHeader)
                .padding(.top, 8).padding(.bottom, 2)
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(lines.reversed()) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(line.user ? label("you") : character.name)
                            Spacer(minLength: 8)
                            Text(line.date, style: .relative)
                        }.font(.caption).foregroundStyle(CompanionInk.quiet)
                        Text(verbatim: line.text).fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                }
            }.padding(.vertical, 6)
        }
    }

    private func save() {
        saving = true
        store.issue = nil
        Task {
            await store.configure(character, settings: draft.settings, online: draft.online, hide: draft.hidden)
            saving = false
            if store.issue == nil { saved = draft; unsaved = false; back() }
        }
    }
}
