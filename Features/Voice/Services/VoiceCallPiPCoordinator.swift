import AVFoundation
import AVKit
import UIKit

// MARK: - Dual Picture-in-Picture State Machine

enum CallPresentationState: String, Equatable, Sendable {
    case idle
    case fullScreen
    case inAppPiP
    case systemPiP
    case backgroundAudio
    case restoring
    case ended
}

struct CallPiPStateMachine: Equatable, Sendable {
    private(set) var state: CallPresentationState = .idle
    private(set) var foregroundReturnState: CallPresentationState = .fullScreen

    var isActiveCall: Bool {
        switch state {
        case .fullScreen, .inAppPiP, .systemPiP, .backgroundAudio, .restoring:
            return true
        case .idle, .ended:
            return false
        }
    }

    var shouldShowInAppOverlay: Bool {
        state == .inAppPiP
    }

    mutating func beginCall() {
        state = .fullScreen
        foregroundReturnState = .fullScreen
    }

    mutating func minimizeToInAppPiP() {
        guard isActiveCall else { return }
        state = .inAppPiP
        foregroundReturnState = .inAppPiP
    }

    mutating func expandToFullScreen() {
        guard isActiveCall else { return }
        state = .fullScreen
        foregroundReturnState = .fullScreen
    }

    @discardableResult
    mutating func appDidEnterBackground(supportsSystemPiP: Bool) -> CallPresentationState {
        guard isActiveCall else { return state }
        if state == .fullScreen || state == .inAppPiP {
            foregroundReturnState = state
        }
        state = supportsSystemPiP ? .systemPiP : .backgroundAudio
        return state
    }

    mutating func systemPiPDidStart() {
        guard isActiveCall else { return }
        if state == .fullScreen || state == .inAppPiP {
            foregroundReturnState = state
        }
        state = .systemPiP
    }

    mutating func systemPiPFailedToStart() {
        guard isActiveCall else { return }
        state = .backgroundAudio
    }

    mutating func systemPiPWillRestoreUserInterface() {
        guard isActiveCall else { return }
        state = .restoring
    }

    @discardableResult
    mutating func appDidReturnToForeground(expandFromSystemPiP: Bool = false) -> CallPresentationState {
        guard isActiveCall else { return state }
        let target: CallPresentationState
        if expandFromSystemPiP {
            target = .fullScreen
            foregroundReturnState = .fullScreen
        } else {
            target = (foregroundReturnState == .inAppPiP) ? .inAppPiP : .fullScreen
        }
        state = target
        return target
    }

    mutating func endCall() {
        state = .ended
        foregroundReturnState = .fullScreen
    }

    mutating func reset() {
        state = .idle
        foregroundReturnState = .fullScreen
    }
}

// MARK: - Unified Shared Element Transition & Dual PiP Coordinator

@MainActor
final class VoiceCallPiPCoordinator: NSObject, AVPictureInPictureControllerDelegate {
    static let shared = VoiceCallPiPCoordinator()

    private(set) var machine = CallPiPStateMachine()
    private(set) var activeSession: VoiceConversation?
    private weak var hostWindow: UIWindow?
    private weak var hostRootController: UIViewController?

    private(set) var portalView: VoiceCallPortalView?
    private var pipController: AVPictureInPictureController?
    private var systemPiPViewController: DotSystemPiPViewController?
    private var restoringFromSystemPiP = false

    var isSystemPiPActive: Bool {
        machine.state == .systemPiP || pipController?.isPictureInPictureActive == true
    }

    var hasActiveCall: Bool {
        activeSession != nil && machine.isActiveCall
    }

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleKeyboardFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(handleAppWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(handleAppDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func isManaging(_ session: VoiceConversation) -> Bool {
        activeSession === session
    }

    // MARK: - Lifecycle Entry Points (Single Persistent Window Portal — Zero Modal Flash)

    func presentCall(_ session: VoiceConversation, from presenter: UIViewController) {
        if let existing = activeSession, existing !== session, machine.isActiveCall {
            expandToFullScreen()
            return
        }

        cleanupPresentationArtifacts()

        guard let window = presenter.viewIfLoaded?.window ?? activeKeyWindow(),
              let root = window.rootViewController else {
            presenter.present(session, animated: true)
            return
        }

        activeSession = session
        hostWindow = window
        hostRootController = root
        machine.beginCall()
        session.isMinimized = false

        // Create single persistent portal inside root.view so VoiceConversation is a 100% legal child VC of root.
        let portal = VoiceCallPortalView(frame: root.view.bounds)
        portal.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        portal.onRequestExpand = { [weak self] velocity in
            self?.expandToFullScreen(initialVelocity: velocity)
        }
        portal.onRequestMinimize = { [weak self] velocity in
            self?.minimizeToInAppPiP(initialVelocity: velocity)
        }
        portal.onToggleMute = { [weak self] in
            self?.activeSession?.toggleMuteFromPiP()
        }
        portal.onEndCall = { [weak self] in
            self?.activeSession?.endCallFromPiP()
        }
        portal.onPiPBoundsChanged = { [weak self] sourceView in
            self?.attachNativePiPSourceView(sourceView)
        }

        root.view.addSubview(portal)
        root.view.bringSubviewToFront(portal)
        portalView = portal

        // Attach VoiceConversation persistently as a child of root (never dismissed/re-presented on minimize/expand!)
        root.addChild(session)
        session.loadViewIfNeeded()
        portal.mount(stage: session.stageView)
        session.didMove(toParent: root)

        if let current = session.latestStageState {
            portal.apply(state: current, muted: session.isCallMuted)
        }

        // Smooth native entrance into Full Screen
        if !UIAccessibility.isReduceMotionEnabled {
            // The PiP spring owns morphCard.frame. Move only its enclosing portal.
            portal.transform = CGAffineTransform(translationX: 0, y: portal.bounds.height)
            UIView.animate(
                withDuration: 0.34,
                delay: 0,
                usingSpringWithDamping: 0.90,
                initialSpringVelocity: 0.2,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                portal.transform = .identity
            }
        }

        setupNativePiPIfSupported(sourceView: portal.morphCard)
    }

    func syncLiveState(_ state: VoiceStageState, muted: Bool) {
        portalView?.apply(state: state, muted: muted)
        systemPiPViewController?.apply(state: state)
    }

    func syncAudio(level: CGFloat, pitch: CGFloat) {
        portalView?.updateAudio(level: level, pitch: pitch)
        systemPiPViewController?.updateAudio(level: level, pitch: pitch)
    }

    func syncSpeechBoundary() {
        portalView?.speechBoundary()
    }

    // MARK: - Interruptible & Reversible Full Screen <-> In-App Liquid Glass PiP

    func minimizeToInAppPiP(initialVelocity: CGFloat = 0) {
        guard let session = activeSession, machine.isActiveCall, let portal = portalView else { return }
        if let container = hostRootController?.view ?? hostWindow?.rootViewController?.view {
            if portal.superview !== container {
                portal.frame = container.bounds
                container.addSubview(portal)
            }
            container.bringSubviewToFront(portal)
        }
        session.isMinimized = true
        machine.minimizeToInAppPiP()
        portal.isHidden = false
        portal.alpha = 1
        if let current = session.latestStageState {
            portal.apply(state: current, muted: session.isCallMuted)
        }
        portal.setPresentation(minimized: true, animated: true, initialVelocity: initialVelocity, playHaptic: true)
    }

    func expandToFullScreen(initialVelocity: CGFloat = 0) {
        guard let session = activeSession, machine.isActiveCall, let portal = portalView else { return }
        if let container = hostRootController?.view ?? hostWindow?.rootViewController?.view {
            container.bringSubviewToFront(portal)
        }
        session.isMinimized = false
        machine.expandToFullScreen()
        portal.isHidden = false
        portal.alpha = 1
        portal.setPresentation(minimized: false, animated: true, initialVelocity: initialVelocity, playHaptic: true)
    }

    // MARK: - Background / System Native PiP Handoff

    func handleAppDidEnterBackground() {
        guard activeSession != nil, machine.isActiveCall else { return }
        let supported = AVPictureInPictureController.isPictureInPictureSupported() && pipController != nil
        let next = machine.appDidEnterBackground(supportsSystemPiP: supported)
        if next == .systemPiP, let pipController, !pipController.isPictureInPictureActive {
            // Hide In-App portal while System PiP starts so two PiP windows never coexist.
            portalView?.isHidden = true
            pipController.startPictureInPicture()
        }
    }

    @objc private func handleAppWillEnterForeground() {
        guard activeSession != nil, machine.isActiveCall else { return }
        if let pipController, pipController.isPictureInPictureActive, !restoringFromSystemPiP {
            pipController.stopPictureInPicture()
        }
    }

    @objc private func handleAppDidBecomeActive() {
        guard activeSession != nil, machine.isActiveCall else { return }
        if machine.state == .backgroundAudio
            || (machine.state == .systemPiP && pipController?.isPictureInPictureActive != true)
            || (portalView?.isHidden == true) {
            restoreForegroundPresentation(forceExpand: false)
        }
    }

    private func restoreForegroundPresentation(forceExpand: Bool) {
        let target = machine.appDidReturnToForeground(expandFromSystemPiP: forceExpand)
        guard let portal = portalView else { return }
        if let container = hostRootController?.view ?? hostWindow?.rootViewController?.view {
            container.bringSubviewToFront(portal)
        }
        portal.isHidden = false
        portal.alpha = 1
        switch target {
        case .inAppPiP:
            activeSession?.isMinimized = true
            portal.setPresentation(minimized: true, animated: false, playHaptic: false)
            attachNativePiPSourceView(portal.morphCard)
        case .fullScreen:
            activeSession?.isMinimized = false
            portal.setPresentation(minimized: false, animated: forceExpand, playHaptic: false)
            attachNativePiPSourceView(portal.morphCard)
        default:
            break
        }
    }

    func endCall() {
        guard activeSession != nil || machine.isActiveCall || portalView != nil else { return }
        machine.endCall()
        if let pipController, pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
        let session = activeSession
        let portal = portalView
        activeSession = nil
        portalView = nil
        pipController?.delegate = nil
        pipController = nil
        systemPiPViewController = nil
        restoringFromSystemPiP = false
        machine.reset()

        let finalizeRemoval = {
            portal?.teardown()
            if let session {
                session.willMove(toParent: nil)
                session.viewIfLoaded?.removeFromSuperview()
                session.removeFromParent()
            }
            portal?.removeFromSuperview()
        }

        if let portal, !portal.isHidden, !UIAccessibility.isReduceMotionEnabled {
            portal.prepareForDismissal()
            let compact = portal.currentMorphProgress >= 0.5
            UIView.animate(
                withDuration: compact ? 0.18 : 0.32,
                delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState]
            ) {
                if compact {
                    portal.alpha = 0
                } else {
                    portal.transform = CGAffineTransform(translationX: 0, y: portal.bounds.height)
                }
            } completion: { _ in
                finalizeRemoval()
            }
        } else {
            finalizeRemoval()
        }
    }

    // MARK: - AVPictureInPictureController Setup & Delegate

    private func setupNativePiPIfSupported(sourceView: UIView) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let pipVC = DotSystemPiPViewController()
        systemPiPViewController = pipVC

        let contentSource = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: pipVC
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = controller
    }

    private func attachNativePiPSourceView(_ view: UIView) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let pipVC = systemPiPViewController,
              let pipController,
              !pipController.isPictureInPictureActive else { return }
        pipController.contentSource = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: view,
            contentViewController: pipVC
        )
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.machine.systemPiPDidStart()
            self.portalView?.isHidden = true
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.machine.systemPiPDidStart()
            self.portalView?.isHidden = true
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            self.machine.systemPiPFailedToStart()
            if UIApplication.shared.applicationState == .active {
                self.restoreForegroundPresentation(forceExpand: false)
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            self.restoringFromSystemPiP = true
            self.machine.systemPiPWillRestoreUserInterface()
            self.restoreForegroundPresentation(forceExpand: true)
            self.restoringFromSystemPiP = false
            completionHandler(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            guard self.activeSession != nil, self.machine.isActiveCall else { return }
            if !self.restoringFromSystemPiP && UIApplication.shared.applicationState != .background {
                self.restoreForegroundPresentation(forceExpand: false)
            }
        }
    }

    // MARK: - Cleanup & Keyboard Avoidance

    private func cleanupPresentationArtifacts() {
        portalView?.teardown()
        if let session = activeSession {
            session.willMove(toParent: nil)
            session.viewIfLoaded?.removeFromSuperview()
            session.removeFromParent()
        }
        portalView?.removeFromSuperview()
        portalView = nil
        pipController?.delegate = nil
        pipController = nil
        systemPiPViewController = nil
        restoringFromSystemPiP = false
    }

    @objc private func handleKeyboardFrame(_ note: Notification) {
        guard let portal = portalView, !portal.isHidden, let window = portal.superview else { return }
        guard let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = max(0, window.bounds.maxY - window.convert(endFrame, from: nil).minY)
        portal.updateKeyboardAvoidance(height: overlap, animated: true)
    }

    private func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}
