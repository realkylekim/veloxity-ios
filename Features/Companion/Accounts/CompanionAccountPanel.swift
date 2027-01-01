import SwiftUI

/// Who answers Companion: the person's own ChatGPT plan, or Xythera itself.
struct CompanionAccountPanel: View {
    let limit: CGFloat
    let back: () -> Void
    @ObservedObject var accounts: CompanionAccounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass

    private func text(_ key: String) -> String { companionText("companion.account." + key) }
    private var usesPlan: Bool { accounts.active != nil }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.42, bounce: 0.16) }

    var body: some View {
        VStack(spacing: 0) {
            CompanionPageHeader(title: text("title"), back: back)
            CompanionPageScroll(limit: limit - 50) {
                Text(text("choose")).font(.subheadline).foregroundStyle(CompanionInk.quiet)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 14)
                GlassEffectContainer(spacing: 0) {
                    VStack(spacing: 12) { plan; own }
                }
                if let issue = accounts.issue {
                    Label(issue, icon: "exclamationmark.circle").font(.footnote)
                        .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.5))
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                        .accessibilityIdentifier("companion.account.issue")
                }
                Text(text(usesPlan ? "limits" : "privacy")).font(.footnote).foregroundStyle(CompanionInk.quiet)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            }
        }
        .tint(CompanionInk.accent)
        .animation(motion, value: usesPlan)
        .animation(motion, value: accounts.link?.service)
        .animation(motion, value: accounts.connecting)
        .sensoryFeedback(.selection, trigger: usesPlan)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.account.panel")
        .task(id: accounts.link?.service) { await accounts.refresh() }
        .onDisappear { accounts.cancelConnecting() }
    }

    // MARK: ChatGPT

    private var plan: some View {
        let link = accounts.link
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if link == nil { connect() } else { accounts.prefer(plan: true) }
            } label: {
                card("ChatGPT", link == nil ? text("chatgpt") : link?.grant.label ?? text("linked"), chosen: usesPlan) {
                    Image(icon: "bubble.left.and.text.bubble.right").font(.face(size: 19, weight: .medium))
                } trailing: {
                    if accounts.connecting != nil {
                        ProgressView().controlSize(.small).frame(width: 26)
                    } else if link == nil {
                        Text(text("connect")).font(.face(.subheadline,.semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 14).frame(minHeight: 32).background(.white, in: .capsule)
                    } else { mark(usesPlan) }
                }
            }
            .disabled(accounts.connecting != nil)
            .accessibilityIdentifier("companion.account.connect.chatGPT")
            if let link {
                VStack(alignment: .leading, spacing: 0) {
                    CompanionRule()
                    CompanionChoice(title: text("model"), selection: Binding(get: { accounts.link?.model.id ?? link.model.id }, set: { id in
                        if let next = accounts.link?.models.first(where: { $0.id == id }) { accounts.choose(next) }
                    }), choices: link.models.map(\.id), id: "companion.account.model") { id in
                        link.models.first { $0.id == id }?.name ?? id
                    }
                    HStack {
                        if let page = link.service.usagePage {
                            Link(text("usage"), destination: page).foregroundStyle(CompanionInk.accent)
                        }
                        Spacer(minLength: 12)
                        Button(text("disconnect"), role: .destructive) { Task { await accounts.disconnect() } }
                            .buttonStyle(.plain).foregroundStyle(Color(red: 1, green: 0.52, blue: 0.48))
                            .accessibilityIdentifier("companion.account.disconnect")
                    }
                    .font(.subheadline).frame(minHeight: 44)
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
                .transition(.opacity)
            }
        }
        .buttonStyle(CompanionCardPress())
        .modifier(CompanionPlanGlass(chosen: usesPlan))
    }

    // MARK: Xythera

    private var own: some View {
        Button { accounts.prefer(plan: false) } label: {
            card("Xythera", text("xythera"), chosen: !usesPlan) {
                Text(verbatim: "X").font(.face(size: 20, weight: .black, design: .rounded))
            } trailing: { mark(!usesPlan) }
        }
        .buttonStyle(CompanionCardPress())
        .modifier(CompanionPlanGlass(chosen: !usesPlan))
        .accessibilityIdentifier("companion.account.xythera")
    }

    // MARK: Parts

    private func card(_ name: String, _ detail: String, chosen: Bool, @ViewBuilder icon: () -> some View,
                      @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 14) {
            icon().foregroundStyle(chosen ? .black : .white)
                .frame(width: 44, height: 44)
                .background(chosen ? AnyShapeStyle(CompanionInk.accent) : AnyShapeStyle(.white.opacity(0.12)), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.face(.body,.semibold))
                Text(detail).font(.footnote).foregroundStyle(CompanionInk.quiet)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            trailing()
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 84, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func mark(_ chosen: Bool) -> some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(chosen ? 0 : 0.35), lineWidth: 1.5)
            Circle().fill(CompanionInk.accent).scaleEffect(chosen ? 1 : 0.3).opacity(chosen ? 1 : 0)
            Image(icon: "checkmark").font(.face(size: 12, weight: .bold)).foregroundStyle(.black)
                .scaleEffect(chosen ? 1 : 0.2).opacity(chosen ? 1 : 0)
        }
        .frame(width: 26, height: 26).accessibilityHidden(true)
    }

    private func connect() {
        let window = UIApplication.shared.homeWindow
        accounts.connect(.chatGPT, browser: CompanionLoopbackBrowser(window: window))
    }
}

private struct CompanionCardPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(duration: 0.28, bounce: 0.2), value: configuration.isPressed)
    }
}

/// The chosen card is lit from inside. The other is the same glass, at rest.
private struct CompanionPlanGlass: ViewModifier {
    let chosen: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .glassEffect((reduceTransparency ? Glass.regular : .clear)
                .tint(chosen ? CompanionInk.accent.opacity(0.16) : .white.opacity(0.035)), in: shape)
            .overlay { shape.strokeBorder(CompanionInk.accent.opacity(chosen ? 0.55 : 0), lineWidth: 1) }
    }
}
