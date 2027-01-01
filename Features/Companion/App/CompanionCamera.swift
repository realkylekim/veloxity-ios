import AVFoundation
import Combine
import ImageIO
import SwiftUI
import UIKit

/// The caller owns permission and presentation. Only the confirmed, downsized
/// attachment leaves this screen. No photos are written to the camera roll.
struct CompanionCamera: View {
    let done: (Data?) -> Void
    @StateObject private var lens = CompanionLensController()
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var controls

    private var motion: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.32, extraBounce: 0.09)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CompanionViewfinder(lens: lens)
                .opacity(scene == .active && lens.showPreview ? (lens.phase == .switching ? 0.45 : 1) : 0)
                .scaleEffect(!reduceMotion && lens.phase == .switching ? 0.965 : 1)
                .accessibilityHidden(true)
            if scene == .active {
                if let photo = lens.review {
                    Image(uiImage: photo.image).resizable().scaledToFit()
                        .transition(.opacity)
                        .accessibilityHidden(true)
                } else if lens.phase == .unavailable {
                    Text(companionText("companion.cameraUnavailable"))
                        .font(.callout).multilineTextAlignment(.center).padding(24)
                } else if lens.phase == .opening || lens.phase == .paused {
                    ProgressView().accessibilityLabel(companionText("companion.loading"))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if lens.captureFailed {
                    Text(companionText("companion.photoError"))
                        .font(.footnote).multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                shutterRail
            }.padding(.vertical, 12)
        }
        .background(.black).preferredColorScheme(.dark)
        .foregroundStyle(.white).tint(.white)
        .animation(motion, value: lens.phase)
        .sensoryFeedback(.selection, trigger: lens.switchCount)
        .sensoryFeedback(.impact(weight: .light), trigger: lens.shots)
        .onChange(of: scene, initial: true) { _, value in
            if value == .active { lens.resume() } else { lens.suspend() }
        }
        .onDisappear { lens.suspend() }
        .onReceive(events(AVCaptureSession.wasInterruptedNotification)) { _ in
            lens.suspend()
        }
        .onReceive(events(AVCaptureSession.interruptionEndedNotification)) { _ in
            if scene == .active { lens.resume() }
        }
        .onReceive(events(AVCaptureSession.runtimeErrorNotification)) { _ in
            lens.fail()
        }
        .accessibilityAction(.escape) { finish(nil) }
    }

    private func events(_ name: Notification.Name) -> some Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: name, object: lens.session)
            .receive(on: DispatchQueue.main)
    }

    private var shutterRail: some View {
        GlassEffectContainer(spacing: 18) {
            HStack(spacing: 10) {
                Button { finish(nil) } label: {
                    CompanionGlyph(.close)
                        .frame(width: 23, height: 23)
                        .frame(width: 52, height: 52).contentShape(.circle)
                }
                .glassEffect(CompanionGlass.surface(bright: false, interactive: !reduceMotion), in: .circle)
                .glassEffectID("close", in: controls)
                .accessibilityLabel(companionText("companion.closeCamera"))
                .accessibilityIdentifier("companion.camera.close")
                if lens.phase != .unavailable {
                    Button {
                        if let photo = lens.review { finish(photo.jpeg) } else { lens.takePhoto() }
                    } label: {
                        ZStack {
                            Circle().fill(.white).frame(width: lens.phase == .capturing ? 38 : 52)
                            if lens.review != nil {
                                CompanionGlyph(.check).frame(width: 26, height: 26)
                                    .foregroundStyle(.black)
                                    .transition(reduceMotion ? .opacity : .scale(scale: 0.58).combined(with: .opacity))
                            } else if lens.phase == .capturing {
                                ProgressView().tint(.black)
                            }
                        }
                        .frame(width: 66, height: 66).contentShape(.circle)
                    }
                    .disabled(lens.phase != .live && lens.review == nil)
                    .glassEffect(CompanionGlass.surface(bright: false, interactive: !reduceMotion), in: .circle)
                    .glassEffectID("shutter", in: controls)
                    .accessibilityLabel(companionText(lens.review == nil ? "companion.camera" : "companion.attach"))
                    .accessibilityIdentifier(lens.review == nil ? "companion.camera.capture" : "companion.camera.confirm")

                    if lens.canFlip || lens.review != nil {
                        Button {
                            if lens.review != nil { lens.retake() } else { lens.flip() }
                        } label: {
                            CompanionGlyph(lens.review == nil ? .flip : .retake, active: lens.review == nil && lens.isFront)
                                .frame(width: 25, height: 25)
                                .animation(reduceMotion ? nil : motion, value: lens.isFront)
                                .rotation3DEffect(.degrees(!reduceMotion && lens.phase == .switching ? 80 : 0),
                                                  axis: (x: 0, y: 1, z: 0))
                                .frame(width: 52, height: 52).contentShape(.circle)
                        }
                        .disabled(lens.phase != .live && lens.review == nil)
                        .glassEffect(CompanionGlass.surface(bright: false, interactive: !reduceMotion), in: .circle)
                        .glassEffectID("lens", in: controls)
                        .accessibilityLabel(companionText(lens.review == nil ? "companion.switchCamera" : "companion.retake"))
                        .accessibilityIdentifier(lens.review == nil ? "companion.camera.flip" : "companion.camera.retake")
                    }
                }
            }
            .buttonStyle(CompanionPressStyle())
            .foregroundStyle(.white)
        }
    }

    private func finish(_ value: Data?) {
        guard lens.dismiss() else { return }
        done(value)
    }

    nonisolated static func thumbnail(_ bytes: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1440
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.84)
    }
}

private struct CompanionViewfinder: UIViewRepresentable {
    let lens: CompanionLensController

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer {
            // Show the complete photo bounds so review never reveals an unseen margin.
            layer.videoGravity = .resizeAspect
            layer.session = lens.session
            lens.preview = layer
        }
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {}
}

@MainActor
private final class CompanionLensController: ObservableObject {
    enum Phase { case paused, opening, live, switching, capturing, review, unavailable, closed }
    @Published private(set) var phase: Phase = .paused
    private(set) var review: (jpeg: Data, image: UIImage)?
    private(set) var captureFailed = false
    private(set) var isFront = false
    private(set) var canFlip = false
    private(set) var switchCount = 0
    private(set) var shots = 0
    private var generation = 0
    private let driver = CompanionStillCamera()
    weak var preview: AVCaptureVideoPreviewLayer?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observer: NSKeyValueObservation?

    var session: AVCaptureSession { driver.session }
    var showPreview: Bool { phase == .live || phase == .capturing || phase == .switching }

    func resume() {
        guard phase == .paused else { return }
        configure(flip: false)
    }

    func flip() {
        guard phase == .live && canFlip else { return }
        configure(flip: true)
    }

    private func configure(flip: Bool) {
        generation &+= 1
        let request = generation
        observer = nil
        rotation = nil
        phase = flip ? .switching : .opening
        driver.open(flip: flip) { [weak self] identifier, canSwitch in
            guard let self, generation == request else { return }
            guard let identifier, let device = AVCaptureDevice(uniqueID: identifier) else { fail(); return }
            let front = device.position == .front
            if flip && front != isFront { switchCount &+= 1 }
            canFlip = canSwitch
            isFront = front
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
            rotation = coordinator
            observer = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
                [weak self] current, _ in
                // AVFoundation delivers these updates on the main queue.
                MainActor.assumeIsolated {
                    guard let self, self.rotation === current, let connection = self.preview?.connection else { return }
                    let angle = current.videoRotationAngleForHorizonLevelPreview
                    if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                }
            }
            phase = .live
        }
    }

    func takePhoto() {
        guard phase == .live, let rotation else { return }
        captureFailed = false
        shots &+= 1
        phase = .capturing
        let request = generation
        driver.capture(angle: rotation.videoRotationAngleForHorizonLevelCapture) { [weak self] jpeg in
            guard let self, generation == request, phase == .capturing else { return }
            guard let jpeg, let image = UIImage(data: jpeg) else {
                captureFailed = true
                phase = .live
                return
            }
            review = (jpeg, image)
            stop(.review)
        }
    }

    func retake() {
        guard phase == .review else { return }
        review = nil
        configure(flip: false)
    }

    func suspend() {
        if showPreview || phase == .opening { stop(.paused) }
    }

    func fail() {
        if showPreview || phase == .opening { stop(.unavailable) }
    }

    func dismiss() -> Bool {
        guard phase != .closed else { return false }
        stop(.closed)
        return true
    }

    private func stop(_ next: Phase) {
        // Late camera, interruption or processing callbacks must not attach an
        // image after dismissal, even if the user reopens the camera immediately.
        generation &+= 1
        observer = nil
        rotation = nil
        phase = next
        driver.stop()
    }
}

/// Session configuration, start/stop and photo requests share one serial queue.
/// The preview layer is connected by the view before the first open.
private final class CompanionStillCamera: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "xythera.companion.stills", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var pending: (id: Int64, data: Data?, reply: @MainActor @Sendable (Data?) -> Void)?

    func open(flip: Bool, reply: @escaping @MainActor @Sendable (String?, Bool) -> Void) {
        queue.async { [self] in
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                DispatchQueue.main.async { reply(nil, false) }
                return
            }
            let rear = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            let original = input?.device
            let alternate = original?.position == .front ? rear : front
            let desired = (flip ? alternate : original) ?? rear ?? front ?? AVCaptureDevice.default(for: .video)
            if let desired, desired != original { configure(desired) }
            guard let device = input?.device, session.outputs.contains(output) else {
                DispatchQueue.main.async { reply(nil, false) }
                return
            }
            if !session.isRunning { session.startRunning() }
            let ready = session.isRunning && !session.isInterrupted
            let canFlip = rear != nil && front != nil && (!flip || original != device)
            let identifier = ready ? device.uniqueID : nil
            DispatchQueue.main.async { reply(identifier, canFlip) }
        }
    }

    private func configure(_ device: AVCaptureDevice) {
        guard let next = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // This is a stills-only session. Keep the conversation's audio category,
        // microphone, routing and echo cancellation under its own control.
        session.automaticallyConfiguresApplicationAudioSession = false
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        let previous = input
        if let previous { session.removeInput(previous) }
        input = nil
        if session.canAddInput(next) {
            session.addInput(next)
            input = next
        } else if let previous, session.canAddInput(previous) {
            session.addInput(previous)
            input = previous
        }
        if !session.outputs.contains(output), session.canAddOutput(output) {
            session.addOutput(output)
        }
    }

    func capture(angle: CGFloat, reply: @escaping @MainActor @Sendable (Data?) -> Void) {
        queue.async { [self] in
            guard pending == nil, session.isRunning, !session.isInterrupted,
                  let connection = output.connection(with: .video), connection.isActive else {
                DispatchQueue.main.async { reply(nil) }
                return
            }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            let settings = AVCapturePhotoSettings()
            pending = (settings.uniqueID, nil, reply)
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil else { return }
        let id = photo.resolvedSettings.uniqueID
        let bytes = photo.fileDataRepresentation()
        queue.async { [self] in
            if pending?.id == id { pending?.data = bytes }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        let id = resolvedSettings.uniqueID
        queue.async { [self] in
            guard let shot = pending, shot.id == id else { return }
            pending = nil
            let jpeg = error == nil ? shot.data.flatMap(CompanionCamera.thumbnail) : nil
            DispatchQueue.main.async { shot.reply(jpeg) }
        }
    }

    func stop() {
        queue.async { [self] in
            pending = nil
            if session.isRunning { session.stopRunning() }
        }
    }
}

