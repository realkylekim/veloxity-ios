import SwiftUI

/// One page, open. She looks over the top edge while you read.
struct CompanionDiaryPage: View {
    let look: CompanionCharacter
    @ObservedObject var store: CompanionDiaryStore
    let height: CGFloat
    let split: Bool
    let talk: () -> Void
    @State private var selected: UUID?
    @State private var sharing: CompanionDiaryEntry?

    init(look: CompanionCharacter, store: CompanionDiaryStore, selected: UUID?, height: CGFloat = 900, split: Bool = false, talk: @escaping () -> Void = {}) {
        self.look = look
        self.store = store
        self.height = height
        self.split = split
        self.talk = talk
        _selected = State(initialValue: selected)
    }

    private var entries: [CompanionDiaryEntry] { store.entries(for: look) }
    private var index: Int { entries.firstIndex { $0.id == selected } ?? 0 }

    var body: some View {
        VStack(spacing: 18) {
            if entries.isEmpty {
                CompanionBlankPage(look: look, talk: talk).padding(.horizontal, CompanionPage.margin).frame(maxWidth: 680)
                Spacer(minLength: 0)
            } else {
                TabView(selection: $selected) {
                    ForEach(entries) { entry in
                        CompanionReadingCard(entry: entry, look: look, store: store)
                            .padding(.horizontal, CompanionPage.margin).frame(maxWidth: 680)
                            .tag(Optional(entry.id))
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                HStack {
                    CompanionPageDots(count: entries.count, index: index)
                    Spacer()
                    Button { if entries.indices.contains(index) { sharing = entries[index] } } label: {
                        Label(companionText("companion.diary.shareNow"), icon: "square.and.arrow.up")
                            .font(.face(.subheadline,.semibold)).padding(.horizontal, 16).frame(minHeight: 44).contentShape(.capsule)
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityLabel(companionText("companion.diary.share"))
                    .accessibilityIdentifier("companion.diary.share")
                }
                .padding(.horizontal, 28).padding(.bottom, 10).frame(maxWidth: 680)
            }
        }
        .padding(.top, split ? 20 : height * 0.225)
        .sheet(item: $sharing) { CompanionDiaryShare(entry: $0, look: look) }
        .accessibilityIdentifier("companion.diary.reading")
    }
}

struct CompanionReadingCard: View {
    let entry: CompanionDiaryEntry
    let look: CompanionCharacter
    /// Absent in the share sheet, which shows her words and nothing of yours.
    var store: CompanionDiaryStore?

    private var date: String {
        (CompanionDay.date(entry.day) ?? entry.date).formatted(.dateTime.year().month(.abbreviated).day().locale(companionLocale))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                CompanionDiaryHeading(leading: date, character: look)
                    .overlay(alignment: .trailing) { if store != nil { CompanionPrivacyLock().offset(x: 14) } }
                if let mood = entry.feeling { CompanionMoodTag(mood: mood) }
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: entry.title).font(CompanionPage.display(30, .bold, relativeTo: .title))
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    CompanionPenStroke().stroke(look.aura.1, style: .init(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .frame(width: 92, height: 9).accessibilityHidden(true)
                }
                Text(verbatim: entry.body).font(.title3).lineSpacing(6).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let store {
                    if let quote = entry.quote { CompanionQuote(text: quote).padding(.vertical, 4) }
                    CompanionPageActions(entry: entry, look: look, store: store).padding(.top, 6)
                }
            }
            .padding(26).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(.rect(cornerRadius: 26))
        .modifier(CompanionCard(radius: 26))
        .accessibilityIdentifier("companion.diary.entry." + entry.day)
    }
}

/// A quick double underline, as if drawn while writing.
private struct CompanionPenStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: .init(x: rect.minX, y: rect.minY + rect.height * 0.35))
            path.addQuadCurve(to: .init(x: rect.maxX, y: rect.minY), control: .init(x: rect.midX, y: rect.minY + rect.height * 0.1))
            path.addQuadCurve(to: .init(x: rect.minX + rect.width * 0.22, y: rect.maxY),
                              control: .init(x: rect.midX, y: rect.minY + rect.height * 0.55))
            path.addLine(to: .init(x: rect.minX + rect.width * 0.72, y: rect.maxY - rect.height * 0.12))
        }
    }
}

/// Shows exactly what leaves the app: this entry and nothing else.
struct CompanionDiaryShare: View {
    let entry: CompanionDiaryEntry
    let look: CompanionCharacter
    @Environment(\.dismiss) private var dismiss

    @MainActor static func text(_ entry: CompanionDiaryEntry, look: CompanionCharacter) -> String {
        let date = (CompanionDay.date(entry.day) ?? entry.date).formatted(.dateTime.year().month(.abbreviated).day().locale(companionLocale))
        return "\(entry.title)\n\(CompanionPage.diaryLabel(look)) · \(date)\n\n\(entry.body)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                CompanionReadingCard(entry: entry, look: look)
                Text(companionText("companion.diary.shareNote")).font(.footnote).foregroundStyle(.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                ShareLink(item: Self.text(entry, look: look), preview: SharePreview(entry.title)) {
                    Text(companionText("companion.diary.shareNow")).font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.glassProminent).tint(.white)
                .accessibilityIdentifier("companion.diary.shareNow")
            }
            .padding(16)
            .navigationTitle(companionText("companion.diary.shareTitle")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common))
                }
            }
        }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .presentationDetents([.large])
    }
}
