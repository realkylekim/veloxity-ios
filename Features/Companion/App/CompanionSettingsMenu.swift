import SwiftUI

/// Coordinates are local to the safe content rect, except for the camera offset, which
/// is a fraction of the full Metal drawable. A Duo may already exclude its status strip
/// from the proposed width. Never add that space back to the text field or its action.
struct CompanionStageLayout {
    let size: CGSize
    let rtl: Bool
    let controls: CompanionRail?
    let inset: CGFloat
    let readingWidth: CGFloat
    let lensOffset: CGFloat

    var split: Bool { controls != nil }
    var contentWidth: CGFloat { size.width - inset }
    var portraitWidth: CGFloat { contentWidth - readingWidth }
    var rightEdge: Edge.Set { rtl ? .leading : .trailing }
    var gutter: CGFloat { size.width < 375 ? 12 : size.width < 620 ? 16 : 28 }

    init(size: CGSize, left: CGFloat = 0, right: CGFloat = 0, top: CGFloat = 0,
         rail: CompanionRail? = nil, rtl: Bool = false) {
        self.size = size
        self.rtl = rtl
        guard size.width >= 700 || (rail != nil && size.width >= 630) else {
            controls = nil
            inset = 0
            readingWidth = size.width
            lensOffset = 0
            return
        }

        let side = rail.map { CompanionRail(centerX: $0.centerX - left, top: max(0, $0.top - top)) }
            ?? CompanionRail(centerX: size.width - 40, top: 12)
        controls = side
        inset = min(96, max(0, size.width - side.centerX + 23 + 14))
        let available = size.width - inset
        readingWidth = min(610, max(360, (available * 0.51).rounded()))
        let halfPortrait = (available - readingWidth) / 2
        let eye = left + (rtl ? available - halfPortrait : halfPortrait)
        lensOffset = eye / (left + size.width + right) - 0.5
    }

    init(_ proxy: GeometryProxy, rail: CompanionRail?, direction: LayoutDirection) {
        let rtl = direction == .rightToLeft
        let safe = proxy.safeAreaInsets
        self.init(size: proxy.size, left: rtl ? safe.trailing : safe.leading,
                  right: rtl ? safe.leading : safe.trailing, top: safe.top, rail: rail, rtl: rtl)
    }
}

/// The device's status column is physical, independent of reading direction.
struct CompanionRailButtons<Content: View>: View {
    let rail: CompanionRail
    @ViewBuilder var content: Content
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        // The status strip can be outside the safe frame. Padding this far would widen
        // the whole stage and shift the menus back over the very buttons they came from.
        Color.clear.allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                VStack(spacing: 8) { content }
                    .environment(\.layoutDirection, direction)
                    .frame(width: 46)
                    .offset(x: rail.centerX - 23, y: rail.top)
            }
            .environment(\.layoutDirection, .leftToRight)
    }
}

/// Positions the one glass surface and carries it between the menu and a page.
struct CompanionSettingsSurface<Content: View>: View {
    let destination: CompanionDestination
    let size: CGSize
    let gutter: CGFloat
    let stage: CompanionStageLayout
    /// The character chooser keeps its own alignment, above the roster.
    let choosing: Bool
    let rosterHeight: CGFloat
    let dismiss: () -> Void
    @ViewBuilder let content: (CGFloat) -> Content
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func side(_ size: CGSize) -> Bool { size.width >= 620 && size.width > size.height }

    private var limit: CGFloat {
        if stage.split || Self.side(size) { return max(1, size.height - 24) }
        if destination == .graphics { return typeSize.isAccessibilitySize ? size.height * 0.68 : min(414, size.height * 0.54) }
        // With a keyboard up the page may use everything above it.
        return max(min(size.height - 12, 400), size.height * (typeSize.isAccessibilitySize ? 0.72 : 0.6))
    }
    private var width: CGFloat {
        if stage.split {
            let preferred = destination.isPage ? CGFloat(462) : typeSize.isAccessibilitySize ? 410 : 320
            return min(preferred, stage.readingWidth - 24)
        }
        if destination.isPage {
            return Self.side(size) ? min(410, max(284, size.width * 0.4)) : min(520, max(1, size.width - 24))
        }
        return max(1, min(size.width - 2 * gutter, typeSize.isAccessibilitySize ? 410 : destination == .appearance ? 314 : 296))
    }

    var body: some View {
        let page = destination.isPage, side = stage.split || Self.side(size)
        let aboveRoster = destination == .appearance && choosing
        let alignment: Alignment = page ? (side ? .topTrailing : .bottom)
            : aboveRoster ? (stage.split ? .bottomTrailing : .bottom) : .topTrailing
        let anchor: UnitPoint = page ? (side ? .trailing : .bottom) : aboveRoster ? (stage.split ? .bottomTrailing : .bottom) : .topTrailing
        ZStack(alignment: .top) {
            content(limit)
                .id(destination)
                // The outgoing page leaves at once, so the surface resizes to the new one directly.
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(reduceMotion ? 0 : 0.07)), removal: .identity))
        }
        .frame(width: width, height: destination == .graphics ? max(1, limit) : nil, alignment: .top)
        .modifier(CompanionSurfaceGlass(page: destination))
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismiss)
        .padding(.horizontal, page || stage.split ? 12 : gutter)
        .padding(.top, page ? 12 : aboveRoster ? 0 : stage.split ? min(stage.controls?.top ?? 12, max(12, size.height - 430)) : 68)
        .padding(.bottom, page ? 6 : aboveRoster ? rosterHeight + (stage.split ? 38 : 26) : 0)
        .frame(width: size.width, height: size.height, alignment: alignment)
        .transition(reduceMotion ? .opacity : .scale(scale: 0.92, anchor: anchor).combined(with: .opacity))
    }
}

struct CompanionSettingsMenu: View {
    @ObservedObject var m: CompanionExperience
    let routeLocked: Bool
    let open: (CompanionDestination) -> Void
    let dismiss: () -> Void
    let goOnline: () -> Void
    let close: () -> Void
    @State private var clearing: CompanionCharacter?

    private func copy(_ key: String) -> String { companionText(key) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows.fixedSize(horizontal: false, vertical: true)
            ScrollView { rows }.scrollIndicators(.hidden)
        }
        .buttonStyle(CompanionMenuPress()).padding(8)
    }

    private func row(_ key: String, _ symbol: CompanionGlyph.Kind, id: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CompanionGlyph(symbol).frame(width: 21, height: 21).frame(width: 26)
                Text(copy(key)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).frame(minHeight: 46).padding(.horizontal, 12).contentShape(.rect)
        }.accessibilityIdentifier(id ?? key)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            row("companion.graphics.title", .palette, id: "companion.graphics.open") { open(.graphics) }
            if m.character.appearances.count > 1 {
                row("companion.appearance", .wardrobe) { open(.appearance) }
            }
            #if !COMPANION_STANDALONE
            row("companion.messages", .captions) { open(.messages) }
            row("speech.lexicon.title", .lexicon) { open(.dictionary) }.disabled(m.active)
            row("companion.account.title", .account) { open(.account) }
            #endif
            if m.choosingCharacter {
                Divider().padding(.vertical, 5)
                erase
            } else {
                Divider().padding(.vertical, 4)
                row(m.captions ? "companion.hideCaptions" : "companion.showCaptions", .captions) {
                    dismiss(); m.captions.toggle()
                }
                if m.offersOnline && m.offersLocal {
                    row(m.online ? "companion.local" : "companion.online", m.online ? .phone : .cloud) {
                        dismiss()
                        if m.online { m.switchRoute() } else { goOnline() }
                    }.disabled(m.active || routeLocked)
                }
                row("companion.close", .close) { dismiss(); close() }
            }
        }
    }

    private var erase: some View {
        Button(role: .destructive) { clearing = m.character.identity } label: {
            HStack(spacing: 12) {
                Image(icon: "trash").font(.face(.body,.medium)).frame(width: 26)
                Text(copy("companion.erase")).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(verbatim: m.character.name).font(.footnote).foregroundStyle(.secondary)
            }
            .foregroundStyle(Color(uiColor: .systemRed))
            .frame(minHeight: 46).padding(.horizontal, 12).contentShape(.rect)
        }
        .accessibilityIdentifier("companion.erase")
        .confirmationDialog(String(format: copy("companion.eraseQuestion"), clearing?.name ?? ""),
            isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
            titleVisibility: .visible, presenting: clearing) { target in
                Button(copy("companion.erase"), role: .destructive) { m.clearMemory(for: target); dismiss() }
                Button(copy("companion.keep"), role: .cancel) {}
            }
    }
}

private struct CompanionMenuPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.iconPressed, configuration.isPressed)
            .background(.white.opacity(configuration.isPressed ? 0.16 : 0), in: .rect(cornerRadius: 20))
    }
}
