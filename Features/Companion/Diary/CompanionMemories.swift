import SwiftUI

/// Small things she has kept from what you told her, each with its source.
struct CompanionMemories: View {
    let look: CompanionCharacter
    @ObservedObject var store: CompanionDiaryStore
    @State private var opened: CompanionMemory?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let memories = store.memories(for: look)
        VStack(alignment: .leading, spacing: 12) {
            Text(companionText("companion.memories.title")).font(.headline).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CompanionPage.margin)
            if memories.isEmpty {
                Text(companionText("companion.memories.empty")).font(.subheadline).foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, CompanionPage.margin)
                    .accessibilityIdentifier("companion.memories.empty")
            } else {
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: 4) {
                        HStack(spacing: 9) { ForEach(memories) { capsule($0) } }
                    }
                    .padding(.horizontal, CompanionPage.margin).padding(.vertical, 4)
                }
                .scrollIndicators(.hidden).scrollClipDisabled()
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.4, bounce: 0.16), value: memories)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("companion.memories")
        .sheet(item: $opened) { CompanionMemorySheet(memory: $0) }
    }

    private func capsule(_ memory: CompanionMemory) -> some View {
        Button { TouchFeedback.shared.play(.detent); opened = memory } label: {
            HStack(spacing: 6) {
                if memory.pinned { Image(icon: "pin.fill").font(.caption2).foregroundStyle(.white.opacity(0.6)).accessibilityHidden(true) }
                Text(verbatim: memory.text).font(.face(.subheadline,.medium)).lineLimit(1)
            }
            .padding(.horizontal, 15).frame(minHeight: 44).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.white.opacity(0.05)).interactive(!reduceMotion), in: .capsule)
        .peekMenu(radius: 22) {
            [PaletteItem(companionText(memory.pinned ? "companion.memories.unpin" : "companion.memories.pin"), icon: memory.pinned ? "pin.slash" : "pin") {
                store.pin(!memory.pinned, memory: memory.id, for: look)
             },
             PaletteItem(companionText("companion.memories.forget"), icon: "trash", destructive: true) { store.forget(memory.id, for: look) }]
        }
        .accessibilityIdentifier("companion.memory." + CompanionMemory.key(memory.text).prefix(60))
    }
}

private struct CompanionMemorySheet: View {
    let memory: CompanionMemory
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: memory.text).font(.face(.title2,.bold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            CompanionQuote(text: memory.words)
            Text(String(format: companionText("companion.memories.when"),
                        memory.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute().locale(companionLocale))))
                .font(.subheadline).foregroundStyle(.white.opacity(0.62)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24).padding(.top, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .presentationDetents([.height(250), .medium]).presentationDragIndicator(.visible)
        .accessibilityIdentifier("companion.memory.detail")
    }
}
