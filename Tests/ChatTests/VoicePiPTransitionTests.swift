import UIKit
import XCTest
@testable import Veloxity

final class VoicePiPTransitionTests: XCTestCase {

    func testSpatialSpringConvergesAndIsInterruptibleAndReversible() {
        var spring = SpatialSpring1D(value: 0, target: 1.0, stiffness: 340, damping: 31.5)
        let dt: CGFloat = 1.0 / 120.0

        // Step partway into minimize (~120ms)
        for _ in 0..<15 {
            spring.step(dt: dt)
        }
        let midValue = spring.value
        let midVelocity = spring.velocity
        XCTAssertGreaterThan(midValue, 0.25)
        XCTAssertLessThan(midValue, 0.98)
        XCTAssertGreaterThan(midVelocity, 0)

        // Interrupt and reverse target mid-flight (Expand back to Full Screen)
        spring.target = 0.0
        let firstStepValueBefore = spring.value
        spring.step(dt: dt)
        // Must not teleport or produce NaN; velocity reverses smoothly
        XCTAssertFalse(spring.value.isNaN)
        XCTAssertLessThan(abs(spring.value - firstStepValueBefore), 0.12)

        for _ in 0..<180 {
            spring.step(dt: dt)
        }
        XCTAssertTrue(spring.isSettled)
        XCTAssertEqual(spring.value, 0.0, accuracy: 0.001)
    }

    func testSpatialCubicBezierIsMonotonicAndNonLinear() {
        let curves: [SpatialCubicBezier] = [.appleWindow, .chromeDissolve, .glassBloom, .controlSettle]
        for curve in curves {
            XCTAssertEqual(curve.evaluate(0), 0, accuracy: 1e-5)
            XCTAssertEqual(curve.evaluate(1), 1, accuracy: 1e-5)
            var previous: CGFloat = 0
            for step in 1...40 {
                let x = CGFloat(step) / 40.0
                let y = curve.evaluate(x)
                XCTAssertGreaterThanOrEqual(y, previous - 1e-4)
                XCTAssertLessThanOrEqual(y, 1.0001)
                previous = y
            }
            // Verify genuinely non-linear shaping
            XCTAssertNotEqual(curve.evaluate(0.5), 0.5, accuracy: 0.02)
        }
    }

    func testRubberBandResistanceIsAsymptoticAndSignPreserving() {
        let limit: CGFloat = 58
        let small = SpatialSpring1D.rubberBand(10, limit: limit)
        let large = SpatialSpring1D.rubberBand(500, limit: limit)
        let neg = SpatialSpring1D.rubberBand(-40, limit: limit)

        XCTAssertGreaterThan(small, 0)
        XCTAssertLessThan(small, 10)
        XCTAssertGreaterThan(large, small)
        XCTAssertLessThan(large, limit)
        XCTAssertLessThan(neg, 0)
    }

    func testCallPiPStateMachineHandlesRapidCyclesAndBackgroundRecovery() {
        var sm = CallPiPStateMachine()
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isActiveCall)

        sm.beginCall()
        XCTAssertEqual(sm.state, .fullScreen)
        XCTAssertTrue(sm.isActiveCall)

        // Rapid minimize -> expand -> minimize
        sm.minimizeToInAppPiP()
        XCTAssertEqual(sm.state, .inAppPiP)
        sm.expandToFullScreen()
        XCTAssertEqual(sm.state, .fullScreen)
        sm.minimizeToInAppPiP()
        XCTAssertEqual(sm.state, .inAppPiP)

        // Background -> System PiP fails -> Foreground restores In-App PiP
        let bg = sm.appDidEnterBackground(supportsSystemPiP: true)
        XCTAssertEqual(bg, .systemPiP)
        sm.systemPiPFailedToStart()
        XCTAssertEqual(sm.state, .backgroundAudio)
        let fg = sm.appDidReturnToForeground(expandFromSystemPiP: false)
        XCTAssertEqual(fg, .inAppPiP)

        // Background -> System PiP succeeds -> Restore UI expands to Full Screen
        _ = sm.appDidEnterBackground(supportsSystemPiP: true)
        sm.systemPiPDidStart()
        sm.systemPiPWillRestoreUserInterface()
        let restored = sm.appDidReturnToForeground(expandFromSystemPiP: true)
        XCTAssertEqual(restored, .fullScreen)

        sm.endCall()
        XCTAssertFalse(sm.isActiveCall)
        sm.reset()
        XCTAssertEqual(sm.state, .idle)
    }

    @MainActor
    func testPortalMaintainsSingleSharedAvatarIdentityAcrossMorphs() {
        let portal = VoiceCallPortalView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let stage = VoiceStage(frame: portal.bounds)
        portal.mount(stage: stage)

        let avatarBefore = portal.sharedAvatar
        XCTAssertTrue(stage.usesExternalSharedAvatar)
        XCTAssertEqual(portal.currentMorphProgress, 0, accuracy: 0.001)

        portal.setPresentation(minimized: true, animated: false, playHaptic: false)
        XCTAssertEqual(portal.currentMorphProgress, 1.0, accuracy: 0.001)
        XCTAssertTrue(portal.sharedAvatar === avatarBefore)
        XCTAssertNotNil(portal.sharedAvatar.superview)

        portal.setPresentation(minimized: false, animated: false, playHaptic: false)
        XCTAssertEqual(portal.currentMorphProgress, 0.0, accuracy: 0.001)
        XCTAssertTrue(portal.sharedAvatar === avatarBefore)

        portal.teardown()
    }

    @MainActor
    func testCoordinatorPresentCallInsideRootViewDoesNotThrowHierarchyInconsistency() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let root = UIViewController()
        root.loadViewIfNeeded()
        window.rootViewController = root
        window.makeKeyAndVisible()

        let workspace = NativeWorkspace()
        let session = VoiceConversation(workspace: workspace, offerCall: false)
        let coordinator = VoiceCallPiPCoordinator.shared
        coordinator.presentCall(session, from: root)

        XCTAssertTrue(coordinator.hasActiveCall)
        XCTAssertTrue(coordinator.isManaging(session))
        XCTAssertTrue(session.parent === root)
        XCTAssertTrue(coordinator.portalView?.superview === root.view)
        XCTAssertTrue(session.view.isDescendant(of: root.view))

        coordinator.minimizeToInAppPiP()
        XCTAssertEqual(coordinator.machine.state, .inAppPiP)
        coordinator.expandToFullScreen()
        XCTAssertEqual(coordinator.machine.state, .fullScreen)

        let portal = try XCTUnwrap(coordinator.portalView)
        coordinator.endCall()
        XCTAssertFalse(coordinator.hasActiveCall)
        XCTAssertEqual(portal.alpha, 1)
        XCTAssertEqual(portal.morphCard.transform, .identity)
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertFalse(portal.isUserInteractionEnabled)
            XCTAssertEqual(portal.transform.ty, portal.bounds.height)
        }
    }
}
