import SwiftUI
import UIKit

extension CompanionCharacter {
    var pack: ModelPack {
        switch self {
        case .lumine: .lumine
        case .ribbon: .ribbon
        }
    }
}

/// First use only: the character's portrait inside a ring of real download progress.
struct CompanionLoading: View {
    let look: CompanionCharacter
    let packs: [ModelPack]
    /// Leaves room for the character picker underneath.
    var raised = false
    var layout: CompanionStageLayout?
    let onReady: () -> Void
    @State private var progress = 0.0
    @State var problem: ModelStore.Problem?
    @State private var metered = false
    @State private var attempt = 0
    @Environment(\.scenePhase) private var scene

    var body: some View {
        ZStack {
            CompanionAura(character: look, flowing: true)
            portrait
                .overlay(alignment: .top) {
                    // Hangs below the ring, which stays centered.
                    if let problem { notice(problem).fixedSize().padding(.top, 198 + 24) }
                }
                .offset(y: raised ? -84 : 0)
                .modifier(CompanionRingPosition(layout: layout))
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.2), value: problem)
        .task(id: attempt) { await load() }
        .onChange(of: scene) { _, next in
            // Leaving the app ends the transfer. Finished parts are kept.
            if next == .active, problem == .offline || problem == .failed { retry() }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var portrait: some View {
        CompanionRing(look: look, progress: progress,
                      label: String(format: companionText("companion.download.label"), look.name), id: "companion.download")
    }

    private func notice(_ problem: ModelStore.Problem) -> some View {
        VStack(spacing: 16) {
            Text(message(problem)).font(.subheadline).foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center).frame(width: 290)
            Button {
                if case .metered = problem { metered = true }
                retry()
            } label: {
                Text(companionText(isMetered(problem) ? "companion.download.useCellular" : "companion.download.retry"))
                    .font(.face(.subheadline,.semibold)).padding(.horizontal, 10).frame(minHeight: 32)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("companion.download.retry")
        }
    }

    private func isMetered(_ problem: ModelStore.Problem) -> Bool {
        if case .metered = problem { true } else { false }
    }

    private func message(_ problem: ModelStore.Problem) -> String {
        func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
        return switch problem {
        case .metered(let left): String(format: companionText("companion.download.cellular"), size(left))
        case .storage(let short): String(format: companionText("companion.download.storage"), size(short))
        case .offline: companionText("companion.download.offline")
        case .failed: companionText("companion.download.failed")
        }
    }

    private func retry() { problem = nil; attempt += 1 }

    private func load() async {
        guard problem == nil else { return }
        do {
            try await ModelStore.shared.install(packs, metered: metered) { progress = max(progress, $0) }
            guard !Task.isCancelled else { return }
            // Let the ring close before the stage replaces it.
            try? await Task.sleep(for: .milliseconds(220))
            onReady()
        } catch let found as ModelStore.Problem { problem = found }
        catch is CancellationError {}
        catch { problem = .failed }
    }
}

/// Creates the stage only once its weights are present, so nothing inside looks for them too early.
struct CompanionGate: View {
    static let essentials: [ModelPack] = [.companion, .listening, .voice]
    let look: CompanionCharacter
    let onClose: () -> Void
    let screen: CompanionScreen
    @State private var rail: CompanionRail?
    @Environment(\.layoutDirection) private var direction
    let makePage: () -> CompanionView
    @State private var page: CompanionView?

    init(look: CompanionCharacter, screen: CompanionScreen, onClose: @escaping () -> Void, makePage: @escaping () -> CompanionView) {
        self.look = look
        self.screen = screen
        self.onClose = onClose
        self.makePage = makePage
        let ready = ModelStore.shared.isInstalled(Self.essentials + [look.pack])
        _page = State(initialValue: ready ? makePage() : nil)
    }

    var body: some View {
        if let page {
            // Read-aloud voices are only a fallback here, so they follow quietly.
            page.transition(.opacity).task { ModelStore.shared.need(.speech) }
        } else {
            CompanionLoading(look: look, packs: [look.pack] + Self.essentials) {
                withAnimation(.easeOut(duration: 0.3)) { page = makePage() }
            }
            .overlay {
                GeometryReader { proxy in
                    let layout = CompanionStageLayout(proxy, rail: rail, direction: direction)
                    if let side = layout.controls {
                        CompanionRailButtons(rail: side) { close }
                    } else {
                        close.padding(.leading, 16).padding(.top, 6)
                    }
                }
            }
            .onAppear {
                rail = screen.rail
                screen.railChanged = { [binding = $rail] in binding.wrappedValue = $0 }
            }
            .preferredColorScheme(.dark).environment(\.colorScheme, .dark)
        }
    }

    private var close: some View {
        Button(action: onClose) {
            Image(icon: "xmark").font(.face(size: 16, weight: .medium)).frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(companionText("companion.close"))
        .accessibilityIdentifier("companion.download.close")
    }
}
