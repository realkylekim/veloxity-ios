import UIKit
import MetalKit
import simd

/// Passive recognizer on the Metal view. It cannot steal taps from SwiftUI,
/// block navigation, cancel an existing recognizer or delay touch delivery.
@MainActor final class CompanionGlassInteraction: UIGestureRecognizer {
    typealias V = SIMD2<Float>
    typealias Contact = CompanionTouchPerceptionEngine.Contact

    let perception = CompanionTouchPerceptionEngine()
    var query: CompanionSurfaceQuery?
    private var fingers: [ObjectIdentifier: Int] = [:]
    private var serial: Int = 0
    private var pinching = false
    private var lastCapture = -1.0
    private var freshAfter = -Double.infinity
    private var surface: CompanionSurfaceQuery? {
        guard let query, let time = query.time, time >= freshAfter else { return nil }
        return query
    }
    private weak var graphics: CompanionGraphics?
    private var projection: simd_float4x4?
    private(set) var contacts: [Contact] = []
    #if DEBUG
    private let debug = ProcessInfo.processInfo.arguments.contains("-companion-touch-debug")
    private var lastReport: Double = 0
    #endif

    init(graphics: CompanionGraphics) {
        self.graphics = graphics
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                             NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private var size: V {
        guard let view else { return .zero }
        return V(Float(view.bounds.width), Float(view.bounds.height))
    }

    private func blocked(_ point: CGPoint) -> Bool {
        guard let view, let graphics, let stage = graphics.glassRegions.first else { return true }
        let insets = view.safeAreaInsets
        guard view.bounds.inset(by: .init(top: max(insets.top, 12), left: max(18, insets.left),
                                          bottom: max(18, insets.bottom), right: max(18, insets.right))).contains(point)
        else { return true }
        let world = CGPoint(x: stage.minX + point.x, y: stage.minY + point.y)
        return graphics.glassRegions.dropFirst().contains { !$0.isEmpty && $0.insetBy(dx: -5, dy: -5).contains(world) }
    }

    func owns(_ p: CGPoint) -> Bool {
        guard isEnabled, !blocked(p), size.x > 0, size.y > 0 else { return false }
        return surface?.hit(V(Float(p.x), Float(p.y)) / size) != nil
    }

    func setZooming(_ value: Bool) {
        guard pinching != value else { return }
        pinching = value
        if value { cancelAll() }
    }

    func cancelAll() {
        // An in-flight readback can still be projected through the pre-zoom
        // camera. Keep the immutable topology but reject those old picks.
        freshAfter = CACurrentMediaTime()
        lastCapture = -1
        fingers.removeAll()
        perception.reset()
        contacts.removeAll()
    }

    private func route(_ touch: UITouch, _ phase: CompanionTouchPerceptionEngine.Phase, event: UIEvent) {
        guard !pinching, let view, size.x > 0, size.y > 0 else { return }
        let key = ObjectIdentifier(touch)
        if phase == .began {
            guard fingers.count < CompanionTouchPerceptionEngine.limit,
                  !blocked(touch.location(in: view)) else { return }
            serial &+= 1
            fingers[key] = serial
        }
        guard let id = fingers[key] else { return }
        let samples = phase == .moved ? event.coalescedTouches(for: touch) ?? [touch] : [touch]
        for sample in samples {
            let p = sample.location(in: view)
            let state = blocked(p) ? .cancelled : phase
            let hasForce = sample.type == .pencil || view.traitCollection.forceTouchCapability == .available
            let pressure: Float? = hasForce && sample.maximumPossibleForce > 0
                ? Float(sample.force / sample.maximumPossibleForce) : nil
            perception.input(id: id, phase: state, point: V(Float(p.x), Float(p.y)) / size,
                             size: size, time: sample.timestamp, force: pressure, radius: Float(sample.majorRadius))
            if state == .ended || state == .cancelled { fingers[key] = nil; break }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { route(touch, .began, event: event) }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { route(touch, .moved, event: event) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { route(touch, .ended, event: event) }
        if fingers.isEmpty { state = .failed }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { route(touch, .cancelled, event: event) }
        if fingers.isEmpty { state = .failed }
    }
    override func reset() {
        if !fingers.isEmpty { cancelAll() }
        super.reset()
    }

    func update(_ model: CompanionExperience, asset: YunaAsset, now: Double, reduced: Bool) {
        #if DEBUG
        let start = CACurrentMediaTime()
        #endif
        perception.allowsReactions = model.touchAllowed
        contacts = perception.advance(time: now, size: size, query: surface, phase: model.phase.rawValue,
                                      personality: model.touchPersona, reduced: reduced)
        if let projection {
            asset.physics.touches = contacts.compactMap { contact in
                guard let hit = contact.hit else { return nil }
                return CompanionTouchForce(hit: hit, drag: contact.drag, velocity: contact.velocity,
                                           strength: contact.strength, active: contact.active,
                                           viewProjection: projection, size: size)
            }
        } else { asset.physics.touches = [] }
        #if DEBUG
        if debug, now - lastReport > 0.25, let c = contacts.first, let hit = c.hit {
            lastReport = now
            print("TOUCH hit", hit.body.rawValue, hit.triangle, hit.position, hit.normal,
                  hit.jointName, hit.weights, "guides",hit.guideWeights, "drag", c.drag,
                  "source", c.force == nil ? "estimated" : "sensor", "CPU ms", (CACurrentMediaTime()-start)*1000)
        }
        #endif
    }

    func sample(_ command: MTLCommandBuffer, asset: YunaAsset, frame: NativePortraitRenderer.Frame,
                now: Double, quality: Int) {
        projection = frame.viewProjection
        guard isEnabled, !pinching, let query else { return }
        let interacting = !contacts.isEmpty || !fingers.isEmpty
        let hz: Double = interacting ? (quality >= 2 ? 60 : 30) : (quality >= 2 ? 10 : 5)
        guard now - lastCapture >= 1/hz - 0.001 else { return }
        query.capture(command, asset: asset, frame: frame, time: now)
        lastCapture = now
    }
}
