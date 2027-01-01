import Combine
import CoreHaptics
import PhotosUI
import SwiftUI
import UIKit

/// The text field keeps its identity throughout all transitions, including dictation.
struct CompanionComposer: View {
    @ObservedObject var m: CompanionExperience
    let graphics: CompanionGraphics
    @FocusState.Binding var editing: Bool
    @Binding var showingAttachments: Bool
    @Binding var photoItem: PhotosPickerItem?
    let cameraActive: Bool
    let captureTransition: Namespace.ID
    let menuFrame: CompanionMenuFrame
    let openCamera: () -> Void
    let openPhotos: () -> Void
    let interact: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var bright = false
    @State private var interrupted = false
    @State private var finishing = false
    #if COMPANION_STANDALONE
    @State private var showingLibrary = false
    #endif
    @AccessibilityFocusState private var cameraFocused: Bool
    @Namespace private var glass

    private var listening: Bool { m.phase == .listening }
    private var menuOpen: Bool { showingAttachments && !m.active }
    private var mode: ComposerMark.Mode {
        switch m.phase {
        case .listening: return finishing ? .thinking : .listening
        case .connecting, .reconnecting, .thinking: return .thinking
        case .speaking: return .speaking
        case .idle, .muted:
            if m.hasDraft { return .send }
            if interrupted && !reduceMotion { return .interrupted }
            return m.phase == .muted ? .muted : .idle
        }
    }
    private var strong: Bool { contrast == .increased || reduceTransparency }
    private var ink: Color { bright ? .black : .white }
    private var inverse: Color { bright ? .white : .black }
    private var surface: Glass {
        if strong { return .regular.tint(inverse.opacity(0.74)).interactive(!reduceMotion) }
        return CompanionGlass.surface(bright: bright, interactive: !reduceMotion)
    }
    private var actionSurface: Glass {
        if strong { return surface }
        let tint = bright ? Color(red: 0.75, green: 0.93, blue: 0.95) : Color(red: 0.02, green: 0.13, blue: 0.18)
        let accent = mode == .send || mode == .listening
        return .clear.tint(tint.opacity(accent ? 0.35 : 0.22)).interactive(!reduceMotion)
    }
    private var motion: Animation? { reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.13) }
    private var appear: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.5, anchor: .trailing).combined(with: .opacity)
    }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 10) {
                if menuOpen {
                    // Attach the material directly to the buttons. A separate
                    // glass sibling samples and blurs the labels in its backdrop.
                    attachments
                        .glassEffect(surface, in: .rect(cornerRadius: 26))
                        .glassEffectID("tools", in: glass)
                        .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                        .transition(.opacity)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { menuFrame.value = $0 }
                }
                HStack(spacing: 10) {
                    HStack(spacing: menuOpen ? 10 : 0) {
                        if !m.active {
                            attachmentButton
                                .glassEffect(surface, in: .capsule)
                                .glassEffectUnion(id: menuOpen ? "add" : "entry", namespace: glass)
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .leading).combined(with: .opacity))
                        }
                        field
                            .glassEffect(surface, in: .capsule)
                            .glassEffectUnion(id: "entry", namespace: glass)
                    }
                    .frame(maxWidth: .infinity)
                    action
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { graphics.glassRegions[4] = $0 }
            }
        }
        .buttonStyle(CompanionPressStyle())
        .foregroundStyle(ink)
        .tint(ink)
        .animation(motion, value: showingAttachments)
        .animation(motion, value: editing)
        .animation(motion, value: mode)
        .animation(motion, value: cameraActive)
        .animation(motion, value: m.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: bright)
        .onReceive(graphics.$composerIsBright.removeDuplicates()) { bright = $0 }
        .onChange(of: m.phase) { previous, phase in
            finishing = false
            if m.active { showingAttachments = false; interrupted = false }
            if phase == .listening && previous != .listening { ComposerCue.play(.record) }
            if phase == .speaking && previous != .speaking { ComposerCue.play(.answer) }
        }
        .task(id: interrupted) {
            guard interrupted else { return }
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { interrupted = false }
        }
        .onChange(of: editing) { _, focused in
            if focused { showingAttachments = false }
            if !m.active && !showingAttachments { ComposerCue.play(focused ? .join : .separate) }
        }
        .onChange(of: showingAttachments) { _, showing in
            interact()
            cameraFocused = showing
            if !m.active && !cameraActive { ComposerCue.play(showing ? .expand : .collapse) }
        }
        #if COMPANION_STANDALONE
        .photosPicker(isPresented: $showingLibrary, selection: $photoItem, matching: .images)
        #endif
    }

    private var attachmentButton: some View {
        Button {
            withAnimation(motion) {
                if !showingAttachments { editing = false }
                showingAttachments.toggle()
            }
        } label: {
            CompanionGlyph(.attachment, active: showingAttachments)
                .frame(width: 24, height: 24)
                .scaleEffect(showingAttachments && !reduceMotion ? 0.91 : 1)
                .frame(width: 52, height: 52)
                .contentShape(.circle)
        }
        .keyboardShortcut(showingAttachments ? .cancelAction : nil)
        .accessibilityIdentifier("companion.attach")
        .accessibilityLabel(companionText(showingAttachments ? "companion.dismissAttachments" : "companion.attach"))
        .disabled(photoItem != nil || cameraActive)
    }

    // One 52 pt lens aligned with the add button. The layout follows the
    // measured localised labels, including changes to split-view width.
    private var attachments: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                cameraMenuItem
                Capsule().fill(ink.opacity(strong ? 0.55 : 0.22))
                    .frame(width: 1, height: 18).accessibilityHidden(true)
                photosMenuItem
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: 0) {
                cameraMenuItem
                photosMenuItem
            }
            .frame(maxWidth: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(cameraActive || photoItem != nil)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { showingAttachments = false }
    }

    private func tool(_ kind: CompanionGlyph.Kind, _ title: String, active: Bool = false) -> some View {
        HStack(spacing: 9) {
            CompanionGlyph(kind, active: active).frame(width: 23, height: 23)
            Text(title).font(.face(.body,.medium))
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .shadow(color: inverse.opacity(0.5), radius: 1.5)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(.rect(cornerRadius: 26))
    }

    private var cameraMenuItem: some View {
        #if COMPANION_STANDALONE
        let title = companionText("companion.camera")
        #else
        let title = companionText("companion.live.title")
        #endif
        return Button {
            interact()
            ComposerCue.play(.separate)
            openCamera()
        } label: {
            tool(.camera, title, active: cameraActive)
        }
        .accessibilityIdentifier("companion.camera")
        .accessibilityFocused($cameraFocused)
        .matchedTransitionSource(id: "camera", in: captureTransition)
    }

    private var photosMenuItem: some View {
        #if COMPANION_STANDALONE
        let title = companionText("companion.attach")
        #else
        let title = L10n.string("Photos", table: .common)
        #endif
        return Button {
            #if COMPANION_STANDALONE
            showingAttachments = false
            showingLibrary = true
            #else
            openPhotos()
            #endif
        } label: {
            tool(.photo, title)
        }
        .accessibilityIdentifier("companion.photos")
    }

    private var field: some View {
        HStack(spacing: 0) {
            if let bytes = m.photo {
                ComposerPhoto(bytes: bytes) {
                    m.photo = nil
                    ComposerCue.play(.separate)
                }
                .transition(appear)
            } else if photoItem != nil {
                ProgressView().frame(width: 44).tint(ink)
            }
            let prompt = companionText(listening ? "companion.listening" : "companion.message")
            let placeholder = Text(prompt).foregroundStyle(ink.opacity(strong ? 1 : 0.9))
            TextField(prompt, text: $m.prompt, prompt: placeholder)
                .font(.body).textFieldStyle(.plain).foregroundStyle(ink)
                .shadow(color: inverse.opacity(0.5), radius: 1.5)
                .tint(ink)
                .focused($editing).submitLabel(.send)
                .onSubmit(send)
                .simultaneousGesture(TapGesture().onEnded { showingAttachments = false })
                .accessibilityIdentifier("companion.text")
                .padding(.leading, m.active || showingAttachments ? 18 : m.photo != nil ? 8 : 2)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .padding(.leading, m.photo != nil && (m.active || menuOpen) ? 7 : 0)
    }

    private var action: some View {
        ComposerAction(mode: mode, glass: glass, surface: actionSurface, bright: bright,
                       sample: { m.level }, perform: perform)
            .disabled(cameraActive || photoItem != nil)
            .peekMenu(radius: 26) { secondaryItems }
            .accessibilityActions { secondaryActions }
            .accessibilityAction(.escape) {
                if m.active { stop() } else { showingAttachments = false }
            }
    }

    private var secondaryItems: [PaletteItem] {
        if mode == .listening { return [PaletteItem(companionText("companion.mute"), icon: "mic.slash") { m.mute(); ComposerCue.play(.stop) }] }
        guard mode == .speaking || mode == .thinking, !listening else { return [] }
        if m.hasDraft { return [PaletteItem(companionText("companion.send"), icon: "arrow.up") { send() }] }
        return m.liveAvailable ? [PaletteItem(companionText("companion.startTalking"), icon: "waveform") { editing = false; m.listen() }] : []
    }

    // Keep the secondary speech controls available to touch, VoiceOver
    // and Switch Control without another focus target in the input field.
    @ViewBuilder private var secondaryActions: some View {
        if mode == .listening {
            Button(companionText("companion.mute")) { m.mute(); ComposerCue.play(.stop) }
        } else if mode == .speaking || mode == .thinking {
            if m.hasDraft && !listening {
                Button(companionText("companion.send"), action: send)
            } else if !m.hasDraft && !listening && m.liveAvailable {
                Button(companionText("companion.startTalking")) { editing = false; m.listen() }
            }
        }
    }

    private func perform() {
        interact()
        showingAttachments = false
        switch mode {
        case .send: send()
        case .thinking, .speaking: stop()
        case .listening:
            finishing = true
            m.sendSpeech()
            ComposerCue.play(.send)
        case .idle, .muted, .interrupted:
            editing = false
            m.listen()
        }
    }

    private func stop() {
        interrupted = true
        m.interrupt()
        if finishing { m.note = ""; finishing = false }
        ComposerCue.play(.stop)
    }

    private func send() {
        guard m.hasDraft, !listening, photoItem == nil else { return }
        showingAttachments = false
        m.submit()
        if !m.hasDraft {
            editing = false
            ComposerCue.play(.send)
        }
    }
}

private struct ComposerPhoto: View {
    let bytes: Data
    let remove: () -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: remove) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else { CompanionGlyph(.photo).frame(width: 22, height: 22) }
            }
            .frame(width: 38, height: 38).clipShape(.rect(cornerRadius: 13))
            .overlay(alignment: .topTrailing) {
                CompanionGlyph(.close).frame(width: 11, height: 11)
                    .foregroundStyle(.white).padding(2)
                    .background(.black, in: .circle)
                    .offset(x: 2, y: -2)
            }
            .frame(width: 44, height: 52).contentShape(.rect)
        }
        .accessibilityLabel(companionText("companion.removePhoto"))
        .task(id: bytes) {
            let resized = await UIImage(data: bytes)?.byPreparingThumbnail(ofSize: .init(width: 120, height: 120))
            if !Task.isCancelled { thumbnail = resized }
        }
    }
}

/// This is the only view subscribing to the recording level. Five recent
/// RMS measurements travel across one glyph, without a timer-driven pulse.
private struct ComposerAction: View {
    let mode: ComposerMark.Mode
    let glass: Namespace.ID
    let surface: Glass
    let bright: Bool
    let sample: @MainActor () -> Double
    let perform: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.legibilityWeight) private var legibility
    @State private var history = SIMD8<Double>.zero

    private var power: Double {
        guard mode == .listening, !reduceMotion else { return 0 }
        return 0.5 * (history[3] + history[4])
    }
    private var identifier: String {
        switch mode {
        case .thinking, .speaking: "companion.stop"
        case .send: "companion.send"
        default: "companion.talk"
        }
    }
    private var title: String {
        switch mode {
        case .thinking, .speaking: "companion.stop"
        case .listening: "companion.sendSpeech"
        case .send: "companion.send"
        default: "companion.startTalking"
        }
    }
    private var value: String {
        switch mode {
        case .thinking: companionText("companion.thinking")
        case .speaking: companionText("companion.speaking")
        case .listening: companionText("companion.listening")
        case .muted: companionText("companion.muted")
        default: ""
        }
    }

    var body: some View {
        Button(action: perform) {
            ComposerMark(mode: mode, samples: history, increasedContrast: contrast == .increased || legibility == .bold)
                .fill(.foreground)
                .frame(width: 25, height: 25)
                .shadow(color: (bright ? Color.white : .black).opacity(0.27), radius: 1.5)
                .frame(width: 52, height: 52)
                .contentShape(.circle)
                .glassEffect(surface, in: .circle)
                .glassEffectID("voice", in: glass)
                .scaleEffect(x: 1 + 0.04 * power, y: 1 + 0.052 * power)
                .transaction { if reduceMotion { $0.animation = nil } }
        }
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(companionText(title))
        .accessibilityValue(value)
        .animation(reduceMotion ? nil : .smooth(duration: 0.09), value: history)
        .task(id: mode == .listening && !reduceMotion) {
            history = .zero
            guard mode == .listening && !reduceMotion else { return }
            while !Task.isCancelled {
                let level = sample()
                let target = level.isFinite ? min(1, max(0, (level - 0.04) / 0.82)) : 0
                var next = history
                for i in 0..<4 { next[i] = history[i+1] }
                let response = target > history[4] ? 0.86 : 0.46
                next[4] = history[4] + (target - history[4]) * response
                if next[4] < 0.006 { next[4] = 0 }
                if history != next { history = next }
                try? await Task.sleep(for: .milliseconds(48))
            }
        }
    }
}

struct CompanionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.iconPressed, configuration.isPressed)
            .modifier(Fingertip(pressed: configuration.isPressed))
    }

    /// A simultaneous drag leaves activation, outside cancellation and accessibility
    /// with Button. Velocity only changes compliance, never the action threshold.
    private struct Fingertip: ViewModifier {
        let pressed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @GestureState private var contact: DragGesture.Value?

        func body(content: Content) -> some View {
            let moving = pressed && !reduceMotion
            let velocity = contact?.velocity ?? .zero
            let travel = contact?.translation ?? .zero
            let speed = min(1, hypot(velocity.width, velocity.height) / 850)
            let x = tanh(travel.width / 26) * (3 + 2 * speed)
            let y = tanh(travel.height / 26) * (3 + 2 * speed)
            content
                .background {
                    if pressed {
                        GeometryReader { proxy in
                            let point = contact?.location ?? CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
                            RadialGradient(colors: [.white.opacity(0.26 + speed * 0.08), .clear],
                                           center: .init(x: point.x / max(1, proxy.size.width),
                                                         y: point.y / max(1, proxy.size.height)),
                                           startRadius: 1, endRadius: 27)
                        }
                        .clipShape(.capsule).allowsHitTesting(false)
                    }
                }
                .scaleEffect(x: moving ? 0.93 + abs(x) * 0.012 : 1, y: moving ? 0.92 + abs(y) * 0.012 : 1)
                .offset(x: moving ? x : 0, y: moving ? y : 0)
                .animation(reduceMotion ? nil : .spring(duration: pressed ? 0.12 : 0.36, bounce: pressed ? 0 : 0.22),
                           value: pressed)
                .simultaneousGesture(DragGesture(minimumDistance: 5).updating($contact) { value, state, _ in
                    state = value
                })
        }
    }
}

/// Timing and strength envelopes are independent of frame rate. Use the shared
/// engine to honour the app's haptic preference, capture exclusions and throttling.
private enum ComposerCue: Sendable {
    case join, separate, expand, collapse, record, stop, send, answer

    @MainActor static func play(_ cue: Self) {
        #if !COMPANION_STANDALONE
        TouchFeedback.shared.playDynamicPattern(priority: cue == .send || cue == .record ? 3 : 1,
                                                minimumInterval: 0.055) {
            let score: (duration: Double, peak: Double, strength: Float, sharpness: Float, tap: Float)
            switch cue {
            case .join:     score = (0.064, 0.68, 0.23, 0.25, 0.11)
            case .separate: score = (0.052, 0.20, 0.19, 0.52, 0.17)
            case .expand:   score = (0.092, 0.61, 0.31, 0.38, 0.18)
            case .collapse: score = (0.074, 0.34, 0.25, 0.27, 0.15)
            case .record:   score = (0.052, 0.16, 0.35, 0.72, 0.37)
            case .stop:     score = (0.070, 0.24, 0.36, 0.35, 0.24)
            case .answer:   score = (0.084, 0.44, 0.18, 0.26, 0.13)
            case .send:     score = (0.104, 0.51, 0.38, 0.68, 0.36)
            }
            let apex = score.peak * score.duration
            let body = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: score.strength),
                .init(parameterID: .hapticSharpness, value: score.sharpness * 0.65)
            ], relativeTime: 0, duration: score.duration)
            let tap = CHHapticEvent(eventType: .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: score.tap),
                .init(parameterID: .hapticSharpness, value: score.sharpness)
            ], relativeTime: apex)
            let envelope = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
                .init(relativeTime: 0, value: 0.14),
                .init(relativeTime: apex, value: 1),
                .init(relativeTime: score.duration, value: 0)
            ], relativeTime: 0)
            return try CHHapticPattern(events: [body, tap], parameterCurves: [envelope])
        }
        #endif
    }
}

/// Where the attachment glass stands, for the picker that grows out of it.
/// A plain reference: writing it must not redraw the composer.
@MainActor final class CompanionMenuFrame {
    var value: CGRect?
}
