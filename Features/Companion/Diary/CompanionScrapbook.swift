import SwiftUI

/// A page she has not written yet. It still opens.
struct CompanionBlankPage: View {
    let look: CompanionCharacter
    let talk: () -> Void
    var open: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                CompanionDiaryHeading(leading: nil, character: look)
                CompanionPrivacyLock()
            }
            Button { open?() } label: {
                Text(companionText("companion.diary.blank")).font(.face(.title2, design: .serif, weight: .medium)).italic().lineSpacing(4)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(CompanionPaperPress()).disabled(open == nil)
            .accessibilityIdentifier("companion.diary.empty")
            Button(action: talk) {
                Label(String(format: companionText("companion.diary.talk"), look.name), icon: "bubble.left.fill")
                    .font(.face(.subheadline,.semibold)).padding(.horizontal, 15).frame(minHeight: 40).contentShape(.capsule)
            }
            .buttonStyle(.plain).foregroundStyle(.black).background(.white, in: .capsule)
            .accessibilityIdentifier("companion.diary.talk")
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .topLeading)
        .modifier(CompanionCard(radius: 24))
    }
}

/// One day in her diary, as it lies on the overview.
struct CompanionDiaryCard: View {
    let entry: CompanionDiaryEntry
    let look: CompanionCharacter
    let store: CompanionDiaryStore
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        if let mood = entry.feeling { CompanionMoodTag(mood: mood) }
                        Spacer(minLength: 0)
                        Text(verbatim: CompanionOverview.relative(entry)).font(.subheadline).foregroundStyle(.white.opacity(0.58))
                    }
                    .padding(.trailing, 34)
                    Text(verbatim: entry.title).font(CompanionPage.display(27, .bold, relativeTo: .title))
                        .multilineTextAlignment(.leading).lineLimit(3).minimumScaleFactor(0.7)
                    if let quote = entry.quote { CompanionQuote(text: quote, limit: 2) }
                    else { Text(verbatim: entry.body).font(.body).foregroundStyle(.white.opacity(0.72)).lineLimit(3).multilineTextAlignment(.leading) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(CompanionPaperPress())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("companion.diary.card." + entry.day)
            CompanionPageActions(entry: entry, look: look, store: store).padding(.top, 14)
        }
        .padding(22)
        .overlay(alignment: .topTrailing) { CompanionPrivacyLock().padding(.top, 12).padding(.trailing, 10) }
        .modifier(CompanionCard(radius: 24))
    }
}

struct CompanionMoodTag: View {
    let mood: CompanionMood
    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: mood.symbol).font(.footnote).accessibilityHidden(true)
            Text(mood.label).font(.face(.footnote,.semibold))
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.white.opacity(0.11), in: .capsule)
    }
}

/// Something you said, in the hand she would copy it in.
struct CompanionQuote: View {
    let text: String
    var limit: Int?
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(icon: "quote.opening").font(.face(.footnote,.bold)).foregroundStyle(.white.opacity(0.45)).padding(.top, 4)
                .accessibilityHidden(true)
            Text(verbatim: text).font(.face(.title3, design: .serif)).italic().lineSpacing(3).lineLimit(limit)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white.opacity(0.9))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: companionText("companion.diary.quoted"), text))
    }
}

/// The whole privacy notice, folded into one small lock.
struct CompanionPrivacyLock: View {
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: {
            PressedIcon("lock.fill").font(.face(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                .frame(width: 32, height: 32).contentShape(.rect.inset(by: -6))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $shown) {
            Text(companionText("companion.diary.private")).font(.footnote).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true).frame(width: 232, alignment: .leading)
                .padding(16).presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel(companionText("companion.diary.privacy"))
        .accessibilityIdentifier("companion.diary.lock")
    }
}

/// A heart, and a note stuck to the corner of the page.
struct CompanionPageActions: View {
    let entry: CompanionDiaryEntry
    let look: CompanionCharacter
    let store: CompanionDiaryStore
    @State private var writing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hearted: Bool { entry.hearted == true }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let note = entry.note {
                Button { writing = true } label: { CompanionStickyNote(text: note) }
                    .buttonStyle(CompanionPaperPress())
                    .accessibilityLabel(companionText("companion.diary.yourNote") + ", " + note)
                    .accessibilityIdentifier("companion.diary.sticky")
                    .transition(reduceMotion ? .opacity : .scale(scale: 1.25, anchor: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            Button {
                TouchFeedback.shared.play(.detent)
                store.setHeart(!hearted, on: entry.id, for: look)
            } label: {
                PressedIcon(hearted ? "heart.fill" : "heart").font(.face(size: 17, weight: .medium))
                    .foregroundStyle(hearted ? CompanionPage.pink : .white.opacity(0.8))
                    .contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, options: .speed(1.3), value: hearted)
                    .frame(width: 44, height: 40).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(companionText("companion.diary.heart")).accessibilityAddTraits(hearted ? .isSelected : [])
            .accessibilityIdentifier("companion.diary.heart")
            if entry.note == nil {
                Button { writing = true } label: {
                    PressedIcon("note.text.badge.plus").font(.face(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                        .frame(width: 44, height: 40).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(companionText("companion.diary.note"))
                .accessibilityIdentifier("companion.diary.note")
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.36, bounce: 0.3), value: entry.note)
        .sheet(isPresented: $writing) {
            CompanionNoteEditor(text: entry.note ?? "") { store.setNote($0, on: entry.id, for: look) }
        }
    }
}

/// Pale paper, a strip of tape, not quite straight.
struct CompanionStickyNote: View {
    let text: String
    var body: some View {
        Text(verbatim: text).font(.face(.subheadline, design: .rounded, weight: .medium)).foregroundStyle(Color(red: 0.20, green: 0.16, blue: 0.10))
            .multilineTextAlignment(.leading).lineLimit(4)
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 11)
            .frame(maxWidth: 196, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 12, topTrailingRadius: 2)
                    .fill(LinearGradient(colors: [Color(red: 1, green: 0.93, blue: 0.66), Color(red: 0.98, green: 0.86, blue: 0.52)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.35), radius: 7, y: 4)
            }
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.42)).frame(width: 44, height: 11).rotationEffect(.degrees(2)).offset(y: -5) }
            .rotationEffect(.degrees(-2.4), anchor: .top)
    }
}

private struct CompanionNoteEditor: View {
    @State var text: String
    let save: (String?) -> Void
    private let existing: Bool
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(text: String, save: @escaping (String?) -> Void) {
        _text = State(initialValue: text)
        existing = !text.isEmpty
        self.save = save
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                TextField(companionText("companion.diary.noteHint"), text: $text, axis: .vertical)
                    .font(.face(.title3, design: .rounded, weight: .medium)).foregroundStyle(Color(red: 0.20, green: 0.16, blue: 0.10))
                    .tint(Color(red: 0.55, green: 0.36, blue: 0.08)).environment(\.colorScheme, .light)
                    .lineLimit(3...5).focused($focused).padding(18)
                    .background(Color(red: 1, green: 0.91, blue: 0.61), in: .rect(cornerRadius: 6))
                    .rotationEffect(.degrees(-1))
                    .onChange(of: text) { if text.count > 140 { text = String(text.prefix(140)) } }
                    .accessibilityIdentifier("companion.diary.noteField")
                if existing {
                    Button(companionText("companion.diary.noteRemove"), role: .destructive) { save(nil); dismiss() }
                        .font(.subheadline).frame(minHeight: 44)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(companionText("companion.diary.note")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common)) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(companionText("companion.diary.noteSave")) { TouchFeedback.shared.play(.send); save(text); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("companion.diary.noteSave")
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.height(existing ? 320 : 270)]).presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }
}
