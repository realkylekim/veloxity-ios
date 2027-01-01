import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Where she waits while the camera has the screen.
enum CompanionLiveCard {
    static let size = CGSize(width: 108, height: 150)
    static let radius: CGFloat = 26
    /// Below the status bar and the first row of controls.
    static func origin(in screen: CGSize, top: CGFloat, gutter: CGFloat, rtl: Bool) -> CGPoint {
        CGPoint(x: rtl ? gutter : screen.width - gutter - size.width, y: top + 70)
    }
}

/// Cuts the full-size stage down to a card and moves it aside. The Metal view
/// keeps its size and identity, so she never reloads or stops talking.
struct CompanionLiveCrop: ViewModifier {
    let active: Bool
    let top: CGFloat
    let gutter: CGFloat
    @Environment(\.layoutDirection) private var direction

    private struct Window: Shape {
        var amount: CGFloat
        var animatableData: CGFloat { get { amount } set { amount = newValue } }
        func path(in rect: CGRect) -> Path {
            let card = CompanionLiveCard.size, scale = card.width / max(1, rect.width)
            let height = rect.height + (card.height / scale - rect.height) * amount
            let y = (rect.height - card.height / scale) * 0.06 * amount
            return Path(roundedRect: CGRect(x: 0, y: y, width: rect.width, height: height),
                        cornerRadius: CompanionLiveCard.radius / scale * amount, style: .continuous)
        }
    }

    func body(content: Content) -> some View {
        content
            .clipShape(Window(amount: active ? 1 : 0))
            .visualEffect { [active, top, gutter, direction] view, proxy in
                let size = proxy.size, scale = active ? CompanionLiveCard.size.width / max(1, size.width) : 1
                let origin = CompanionLiveCard.origin(in: size, top: top, gutter: gutter, rtl: direction == .rightToLeft)
                let crop = (size.height - CompanionLiveCard.size.height / scale) * 0.06 * scale
                return view.scaleEffect(scale, anchor: .topLeading)
                    .offset(x: active ? origin.x : 0, y: active ? origin.y - crop : 0)
            }
    }
}

/// The camera itself, under her card and the controls.
struct CompanionLiveBackdrop: View {
    @ObservedObject var live: CompanionLive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.035, blue: 0.05)
            #if DEBUG
            if let sample = live.sample { GeometryReader { Image(uiImage: sample).resizable().scaledToFill().frame(width: $0.size.width, height: $0.size.height).clipped() } }
            #endif
            CompanionLivePreview(camera: live.camera)
                .opacity(live.sight == .live && !live.paused ? 1 : 0)
                .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(live.flips) * 180), axis: (x: 0, y: 1, z: 0), perspective: 0.35)
                .scaleEffect(x: reduceMotion || live.flips.isMultiple(of: 2) ? 1 : -1, y: 1)
            LinearGradient(stops: [.init(color: .black.opacity(0.42), location: 0), .init(color: .clear, location: 0.2),
                                   .init(color: .clear, location: 0.55), .init(color: .black.opacity(0.62), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.3), value: live.paused)
        .animation(.easeOut(duration: 0.3), value: live.sight)
        .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.1), value: live.flips)
        .accessibilityHidden(true)
    }
}

private struct CompanionLivePreview: UIViewRepresentable {
    let camera: CompanionLiveCamera

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var video: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            let angle: CGFloat = switch window?.windowScene?.effectiveGeometry.interfaceOrientation {
            case .landscapeLeft: 180
            case .landscapeRight: 0
            case .portraitUpsideDown: 270
            default: 90
            }
            if let connection = video.connection, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.videoGravity = .resizeAspectFill
        view.video.session = camera.session
        return view
    }
    func updateUIView(_ view: Surface, context: Context) { view.setNeedsLayout() }
}

/// Captions and five controls. Everything else on screen is the camera.
struct CompanionLiveHUD: View {
    @ObservedObject var live: CompanionLive
    @ObservedObject var m: CompanionExperience
    let top: CGFloat
    let gutter: CGFloat
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var direction
    @Environment(\.openURL) private var openURL
    @Namespace private var glass

    private func text(_ key: String) -> String { companionText("companion.live." + key) }
    private var surface: Glass { (reduceTransparency ? Glass.regular : .clear).tint(.black.opacity(0.34)).interactive(!reduceMotion) }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.38, bounce: 0.16) }

    private var status: String {
        if live.paused { return text("paused") }
        if live.stranded { return text("waiting") }
        switch m.phase {
        case .listening: return live.muted ? companionText("companion.muted") : companionText("companion.listening")
        case .thinking: return companionText("companion.thinking")
        case .connecting: return companionText("companion.connecting")
        case .reconnecting: return companionText("companion.reconnecting")
        case .speaking: return ""
        case .muted: return companionText("companion.muted")
        case .idle: return live.muted ? companionText("companion.muted") : ""
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                // Touching the picture is how you cut in without speaking.
                Color.clear.contentShape(.rect).onTapGesture { cutIn() }.accessibilityHidden(true)
                card(in: CGSize(width: proxy.size.width, height: proxy.size.height))
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    message
                    words.padding(.bottom, 18)
                    controls
                }
                .padding(.horizontal, gutter).padding(.top, 6).padding(.bottom, 10)
            }
        }
        .buttonStyle(CompanionPressStyle())
        .foregroundStyle(.white)
        .animation(motion, value: live.notice)
        .animation(motion, value: live.sight)
        .animation(motion, value: live.paused)
        .animation(motion, value: live.muted)
        .animation(motion, value: m.online)
        .animation(.easeInOut(duration: reduceMotion ? 0.1 : 0.2), value: m.subtitle)
        .animation(.easeInOut(duration: 0.2), value: m.phase)
        .sensoryFeedback(.selection, trigger: m.online)
        .sensoryFeedback(.impact(weight: .light), trigger: live.flips)
        .task(id: m.phase) { await live.settle(after: m.phase) }
        .onReceive(events(AVCaptureSession.wasInterruptedNotification)) { _ in live.interrupted() }
        .onReceive(events(AVCaptureSession.interruptionEndedNotification)) { _ in live.resumed() }
        .confirmationDialog(text("share"), isPresented: $live.confirming, titleVisibility: .visible) {
            Button(text("goOnline")) { live.goOnline() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.live")
        .accessibilityAction(.escape, close)
    }

    private func events(_ name: Notification.Name) -> some Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: name, object: live.camera.session).receive(on: DispatchQueue.main)
    }

    private func cutIn() {
        if live.paused { live.togglePause() }
        else if m.phase == .speaking { m.interrupt(); live.talk() }
        else { live.talk() }
    }

    /// Her card's edge. She is drawn underneath by the stage itself.
    private func card(in size: CGSize) -> some View {
        let origin = CompanionLiveCard.origin(in: size, top: 0, gutter: gutter, rtl: direction == .rightToLeft)
        let shape = RoundedRectangle(cornerRadius: CompanionLiveCard.radius, style: .continuous)
        let talking = m.phase == .speaking
        return shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.12), .white.opacity(0.35)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            .overlay { shape.strokeBorder(CompanionInk.accent, lineWidth: 2).opacity(talking ? 0.9 : 0) }
            .shadow(color: CompanionInk.accent.opacity(talking ? 0.6 : 0), radius: 12)
            .animation(.easeInOut(duration: 0.3), value: talking)
            .frame(width: CompanionLiveCard.size.width, height: CompanionLiveCard.size.height)
            .position(x: (direction == .rightToLeft ? size.width - origin.x - CompanionLiveCard.size.width : origin.x) + CompanionLiveCard.size.width / 2,
                      y: origin.y + CompanionLiveCard.size.height / 2)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var header: some View {
        HStack {
            mode
            Spacer(minLength: 8)
            if live.canFlip {
                round("arrow.triangle.2.circlepath.camera", text("flip"), id: "flip") { live.flip() }
                    .transition(.opacity)
            }
        }
    }

    private var mode: some View {
        let both = m.offersLocal && m.offersOnline
        return Button { live.switchMode() } label: {
            HStack(spacing: 8) {
                Circle().fill(m.online ? Color(red: 0.42, green: 0.93, blue: 0.62) : Color(red: 1, green: 0.78, blue: 0.42))
                    .frame(width: 8, height: 8)
                Text(text(m.online ? "online" : "offline")).font(.face(.subheadline,.semibold)).contentTransition(.opacity)
                if both { PressedIcon("chevron.up.chevron.down").font(.face(size: 10, weight: .bold)).opacity(0.7) }
            }
            .padding(.horizontal, 15).frame(minHeight: 46).contentShape(.capsule)
        }
        .disabled(!both)
        .glassEffect(surface, in: .capsule)
        .accessibilityLabel(text(m.online ? "online" : "offline"))
        .accessibilityHint(both ? text(m.online ? "goOffline" : "goOnline") : "")
        .accessibilityIdentifier("companion.live.mode")
    }

    @ViewBuilder private var message: some View {
        if let notice = live.notice {
            Text(notice).font(.face(.footnote,.medium)).multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(surface, in: .rect(cornerRadius: 20))
                .padding(.bottom, 14)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("companion.live.notice")
        }
        if live.sight == .denied || live.sight == .missing {
            VStack(spacing: 10) {
                Text(live.sight == .denied ? String(format: text("denied"), m.character.name) : text("missing"))
                    .font(.callout).multilineTextAlignment(.center)
                if live.sight == .denied {
                    Button(text("settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                        .font(.face(.callout,.semibold)).padding(.horizontal, 18).frame(minHeight: 44)
                        .glassEffect(surface, in: .capsule)
                }
            }
            .padding(.bottom, 22)
        }
    }

    @ViewBuilder private var words: some View {
        VStack(spacing: 6) {
            if let phrase = m.subtitle, m.captions {
                CompanionSubtitle(phrase: phrase, compact: true)
            } else if m.phase == .listening, !m.prompt.isEmpty {
                Text(verbatim: m.prompt).font(.face(.title3,.medium)).multilineTextAlignment(.center)
                    .lineLimit(4).truncationMode(.head)
                    .shadow(color: .black.opacity(0.6), radius: 5, y: 1)
                    .accessibilityIdentifier("companion.live.heard")
            } else if !m.note.isEmpty {
                Text(m.note).font(.face(.footnote,.medium)).multilineTextAlignment(.center).shadow(color: .black, radius: 4)
            }
            if !status.isEmpty {
                Text(status).font(.face(.subheadline,.semibold)).opacity(0.85).shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                    .contentTransition(.opacity).accessibilityIdentifier("companion.live.status")
            }
        }
        .frame(maxWidth: 520, minHeight: 56, alignment: .bottom)
        .allowsHitTesting(false)
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 22) {
                round(live.muted ? "mic.slash.fill" : "mic.fill", text(live.muted ? "unmute" : "mute"), id: "mute", size: 60, lit: live.muted) { live.toggleMute() }
                round(live.paused ? "play.fill" : "pause.fill", text(live.paused ? "resume" : "pause"), id: "pause", size: 60, lit: live.paused) { live.togglePause() }
                Button(action: close) {
                    PressedIcon("xmark").font(.face(size: 21, weight: .bold)).frame(width: 60, height: 60).contentShape(.circle)
                }
                .glassEffect(.regular.tint(Color(red: 0.86, green: 0.16, blue: 0.2).opacity(0.85)).interactive(!reduceMotion), in: .circle)
                .accessibilityLabel(text("end")).accessibilityIdentifier("companion.live.end")
            }
        }
    }

    private func round(_ symbol: String, _ label: String, id: String, size: CGFloat = 46, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PressedIcon(symbol).font(.face(size: size > 50 ? 22 : 17, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(lit ? .black : .white)
                .frame(width: size, height: size).contentShape(.circle)
        }
        .glassEffect(lit ? .regular.tint(.white.opacity(0.92)).interactive(!reduceMotion) : surface, in: .circle)
        .accessibilityLabel(label).accessibilityIdentifier("companion.live." + id)
    }
}
