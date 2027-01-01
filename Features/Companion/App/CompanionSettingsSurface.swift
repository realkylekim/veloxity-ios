import SwiftUI

/// Every settings destination is a state of one glass surface on the stage.
/// The menu grows into the page it opens, and the page folds back into it.
enum CompanionDestination: Hashable {
    case menu, appearance, graphics, messages, dictionary, account

    /// Pages that rise from the bottom and leave her face in view.
    var isPage: Bool { self != .menu && self != .appearance }
}

enum CompanionInk {
    static let accent = Color(red: 0.75, green: 0.91, blue: 0.90)
    static let quiet = Color.white.opacity(0.78)
    static let rule = Color.white.opacity(0.13)
}

/// One native material for the whole surface. Content sits above it, sharp.
struct CompanionSurfaceGlass: ViewModifier {
    let page: CompanionDestination
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: page.isPage ? 32 : 27, style: .continuous)
        // Pages hold reading text, so they sit on a quieter ground than the menu.
        let shade = reduceTransparency || contrast == .increased ? 0.92 : page.isPage ? 0.68 : 0.52
        content
            // System controls inside must match the dark glass, whatever the app uses.
            .environment(\.colorScheme, .dark)
            .clipShape(shape)
            .glassEffect((reduceTransparency ? Glass.regular : .clear).tint(.black.opacity(shade)), in: shape)
    }
}

struct CompanionPageHeader<Trailing: View>: View {
    let title: String
    /// Unsaved edits replace the arrow with a plain way to discard them.
    var cancel: String?
    let back: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 2) {
            Button(action: back) {
                if let cancel {
                    Text(cancel).font(.body).foregroundStyle(CompanionInk.quiet).lineLimit(1).fixedSize()
                        .padding(.leading, 10).padding(.trailing, 8).frame(minHeight: 44)
                } else {
                    CompanionGlyph(.back).frame(width: 21, height: 21).frame(width: 44, height: 44)
                }
            }
            .contentShape(.rect)
            .accessibilityLabel(cancel ?? companionText("companion.back"))
            .accessibilityIdentifier("companion.page.back")
            Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.vertical, 8)
            Spacer(minLength: 4)
            trailing
        }
        .buttonStyle(.plain)
        .padding(.leading, 6).padding(.trailing, 8).padding(.top, 6)
    }
}

extension CompanionPageHeader where Trailing == EmptyView {
    init(title: String, back: @escaping () -> Void) { self.init(title: title, back: back) { EmptyView() } }
}

/// The page's single primary action. Bright only when it would do something.
struct CompanionPrimaryAction: View {
    let title: String
    var busy = false
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).fontWeight(.semibold).opacity(busy ? 0 : 1)
                if busy { ProgressView().controlSize(.small) }
            }
            .foregroundStyle(enabled ? CompanionInk.accent : .white.opacity(0.38))
            .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!enabled || busy)
    }
}

/// Grows with its content up to the room above the keyboard, then scrolls.
struct CompanionPageScroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { next in
                    withAnimation(height == 0 || reduceMotion ? nil : .smooth(duration: 0.26)) { height = next }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .frame(height: min(max(96, limit), max(1, height)))
        .mask {
            // Text dissolves into the glass when more of it follows.
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, height > limit ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 26)
            }
        }
    }
}

/// Label and value share a baseline. A long translation stacks them instead.
struct CompanionRow<Value: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var value: Value

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(CompanionInk.quiet)
            }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label.fixedSize(horizontal: detail == nil, vertical: true)
                Spacer(minLength: 0)
                value.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) { label; value }.padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    }
}

/// One of a few short alternatives, marked by a rule under the text.
struct CompanionTabs<Choice: Hashable>: View {
    let choices: [(value: Choice, title: String, id: String)]
    let selected: Choice
    let choose: (Choice) -> Void

    var body: some View {
        HStack(spacing: 22) {
            ForEach(choices, id: \.value) { choice in
                let current = choice.value == selected
                Button { if !current { choose(choice.value) } } label: {
                    Text(choice.title)
                        .font(.subheadline.weight(current ? .semibold : .regular))
                        .foregroundStyle(current ? Color.white : CompanionInk.quiet)
                        .multilineTextAlignment(.leading).frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(CompanionInk.accent).frame(height: 2).opacity(current ? 1 : 0).padding(.bottom, 6)
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : []).accessibilityIdentifier(choice.id)
            }
        }
    }
}

struct CompanionRule: View {
    var body: some View { Rectangle().fill(CompanionInk.rule).frame(height: 1 / 3).padding(.vertical, 4) }
}

/// A value that unfolds into its choices.
struct CompanionChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let id: String
    let label: (Value) -> String

    var body: some View {
        CompanionRow(title: title) {
            Choice(title, selection: $selection) { ForEach(choices, id: \.self) { Text(label($0)).tag($0) } }
        }
        .accessibilityIdentifier(id)
    }
}

/// Her outfits, side by side at a size where the difference is visible.
struct CompanionAppearancePage: View {
    let current: CompanionCharacter
    let feed: CompanionPortraitFeed
    let back: (() -> Void)?
    let choose: (CompanionCharacter) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            if let back { CompanionPageHeader(title: companionText("companion.appearance"), back: back) }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
            layout {
                ForEach(current.appearances) { look in
                    let selected = look == current
                    Button { choose(look) } label: {
                        VStack(spacing: 9) {
                            CompanionAvatar(look: look, active: selected, feed: feed)
                                .frame(width: 92, height: 92).clipShape(.circle)
                                .overlay { Circle().strokeBorder(.white.opacity(selected ? 0.95 : 0.2), lineWidth: selected ? 2 : 1) }
                                .overlay(alignment: .bottomTrailing) {
                                    if selected {
                                        CompanionGlyph(.check).frame(width: 14, height: 14).foregroundStyle(.black)
                                            .padding(5).background(.white, in: .circle)
                                    }
                                }
                            Text(verbatim: look.label).font(.subheadline.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.white : CompanionInk.quiet)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(.rect)
                    }
                    .buttonStyle(CompanionPressStyle())
                    .accessibilityIdentifier("companion.look." + look.id)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10).padding(.top, back == nil ? 10 : 4).padding(.bottom, 10)
        }
    }
}
