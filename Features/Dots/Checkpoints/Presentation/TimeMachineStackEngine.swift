import Combine
import SwiftUI
import UIKit

// MARK: - Checkpoint Card Presentation Model

struct TimeMachineCardItem: Identifiable, Equatable, Sendable {
    let manifest: DotCheckpointManifest
    let dotName: String
    let portraitImage: UIImage
    let signaturePhrase: String
    let summaryTitle: String
    let summaryDetail: String
    let accentColor: UIColor
    let isLatest: Bool
    let isGroupRepresentative: Bool
    let duplicateCount: Int

    var id: UUID { manifest.id }

    static func == (lhs: TimeMachineCardItem, rhs: TimeMachineCardItem) -> Bool {
        lhs.manifest == rhs.manifest &&
        lhs.dotName == rhs.dotName &&
        lhs.signaturePhrase == rhs.signaturePhrase &&
        lhs.summaryTitle == rhs.summaryTitle &&
        lhs.summaryDetail == rhs.summaryDetail &&
        lhs.isLatest == rhs.isLatest &&
        lhs.duplicateCount == rhs.duplicateCount
    }
}

// MARK: - Virtual Optical Camera

/// Unified thin-lens optical and pinhole projection parameters driven continuously by timeline progress.
struct TimeMachineCamera: Equatable, Sendable {
    var focalPlaneDepth: Double = 0.0

    var perspectiveFactor: Double { 0.17 }

    var verticalDecayRate: Double { 0.50 }

    func vanishingPoint(isWideCanvas: Bool = false) -> CGPoint {
        CGPoint(x: isWideCanvas ? 0.485 : 0.455, y: 0.12)
    }

    func perspectiveScale(forDepth depth: Double) -> CGFloat {
        if depth >= 0 {
            return CGFloat(1.0 / (1.0 + depth * perspectiveFactor))
        }
        return CGFloat(1.0 + abs(depth) * 0.28)
    }

    func verticalTunnelProgress(forDepth depth: Double) -> Double {
        guard depth > 0 else { return 0 }
        return 1.0 - exp(-depth * verticalDecayRate)
    }

    /// The foreground card leaves the visible stack in a fraction of one
    /// step. Defocus it faster than the cards receding into the stack.
    func circleOfConfusionPoints(forDepth depth: Double) -> Double {
        let focalDelta = abs(depth - focalPlaneDepth)
        let shifted = max(0.0, focalDelta - 0.04)
        if depth < focalPlaneDepth {
            return min(11.5, 9.0 * pow(shifted, 1.35))
        }
        return min(12.5, 2.6 * pow(shifted, 1.25) / (1.0 + shifted * 0.11))
    }

    /// Smooth atmospheric visibility envelope; exiting card sweeps downward past the lens cleanly
    /// before dissolving so foreground and incoming Dot silhouettes never double-expose.
    func opticalAlpha(forDepth depth: Double) -> CGFloat {
        if depth < -0.68 { return 0 }
        if depth < 0 {
            let t = max(0.0, (abs(depth) - 0.10) / 0.48)
            return CGFloat(max(0.0, 1.0 - pow(min(t, 1.0), 1.15)))
        }
        if depth > 8.6 { return 0 }
        let fade = max(0.0, depth - 4.4) / 4.2
        return CGFloat(max(0.06, 1.0 - 0.92 * pow(min(fade, 1.0), 1.25)))
    }
}

// MARK: - Unified Spatial Interaction Coordinator

@MainActor
final class TimeMachineNavigationState: ObservableObject {
    @Published private(set) var selectedIndex: Int = 0
    @Published private(set) var totalCount: Int = 0
    @Published private(set) var continuousProgress: Double = 0
    @Published private(set) var isInteracting: Bool = false
    @Published private(set) var dragOvershoot: Double = 0

    var crossingTierResolver: ((_ from: Int, _ to: Int) -> TimeMachineHaptics.CrossingTier)?
    var densityResolver: ((_ progress: Double) -> Double)?
    var onFocusChanged: ((Int) -> Void)?
    var frameDidTick: ((_ progress: Double, _ velocity: Double) -> Void)?

    private var targetProgress: Double = 0
    private var velocity: Double = 0
    private var previousVelocity: Double = 0
    private var lastSampleTimestamp: TimeInterval = 0
    private var displayLink: CADisplayLink?
    private var isCoastingOrSettling: Bool = false
    private var lastHapticCrossIndex: Int = 0

    deinit {
        displayLink?.invalidate()
    }

    func configure(count: Int, focusIndex: Int? = nil) {
        let clampedCount = max(0, count)
        totalCount = clampedCount
        let maxIdx = max(0, clampedCount - 1)
        let desired = min(max(0, focusIndex ?? selectedIndex), maxIdx)
        if !isInteracting && !isCoastingOrSettling {
            continuousProgress = Double(desired)
            targetProgress = Double(desired)
            selectedIndex = desired
            lastHapticCrossIndex = desired
            frameDidTick?(continuousProgress, 0)
        }
    }

    func setImmediate(progress: Double) {
        stopDisplayLink()
        let maxIdx = Double(max(0, totalCount - 1))
        let clamped = min(max(0, progress), maxIdx)
        continuousProgress = clamped
        targetProgress = clamped
        dragOvershoot = 0
        velocity = 0
        isInteracting = false
        let rounded = min(max(0, Int(clamped.rounded())), max(0, totalCount - 1))
        if rounded != selectedIndex {
            selectedIndex = rounded
            lastHapticCrossIndex = rounded
            onFocusChanged?(rounded)
        }
        frameDidTick?(continuousProgress, 0)
    }

    func beginInteractiveDrag() {
        stopDisplayLink()
        isInteracting = true
        isCoastingOrSettling = false
        velocity = 0
        previousVelocity = 0
        lastSampleTimestamp = ProcessInfo.processInfo.systemUptime
        lastHapticCrossIndex = Int(continuousProgress.rounded())
        TimeMachineHaptics.shared.prepare()
    }

    func updateInteractiveProgress(
        rawProgress: Double,
        instantaneousVelocity: Double? = nil
    ) {
        guard totalCount > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(now - lastSampleTimestamp, 1.0 / 240.0)
        lastSampleTimestamp = now

        let prev = continuousProgress
        let maxProgress = Double(max(0, totalCount - 1))

        let resolved: Double
        let overshoot: Double
        if rawProgress < 0 {
            let excess = abs(rawProgress)
            overshoot = -excess
            resolved = -(0.30 * tanh(excess * 1.45))
            TimeMachineHaptics.shared.playBoundaryResistance(overshoot: excess, atLowerEdge: true)
        } else if rawProgress > maxProgress {
            let excess = rawProgress - maxProgress
            overshoot = excess
            resolved = maxProgress + 0.30 * tanh(excess * 1.45)
            TimeMachineHaptics.shared.playBoundaryResistance(overshoot: excess, atLowerEdge: false)
        } else {
            overshoot = 0
            resolved = rawProgress
        }

        let computedVel = instantaneousVelocity ?? ((resolved - prev) / dt)
        let accel = (computedVel - previousVelocity) / dt
        previousVelocity = velocity
        velocity = computedVel

        continuousProgress = resolved
        targetProgress = min(max(0, resolved), maxProgress)
        dragOvershoot = overshoot

        evaluateContinuousHaptics(
            previousProgress: prev,
            currentProgress: resolved,
            velocity: computedVel,
            acceleration: accel
        )

        let rounded = min(max(0, Int(resolved.rounded())), max(0, totalCount - 1))
        if rounded != selectedIndex {
            selectedIndex = rounded
            onFocusChanged?(rounded)
        }
        frameDidTick?(continuousProgress, velocity)
    }

    func endInteractiveDrag(velocityIndicesPerSecond: Double) {
        isInteracting = false
        let maxIdx = Double(max(0, totalCount - 1))
        guard totalCount > 0 else { return }

        if continuousProgress < 0 || continuousProgress > maxIdx {
            targetProgress = min(max(0, continuousProgress), maxIdx)
            velocity = 0
            dragOvershoot = 0
            startDisplayLink()
            return
        }

        if UIAccessibility.isReduceMotionEnabled {
            let nearest = min(max(0, Int(continuousProgress.rounded())), max(0, totalCount - 1))
            setImmediate(progress: Double(nearest))
            TimeMachineHaptics.shared.playFocalLatch(settledIndex: nearest, impactSpeed: 0.4)
            return
        }

        let clampedVel = min(max(velocityIndicesPerSecond, -34.0), 34.0)
        velocity = clampedVel
        let projected = continuousProgress + clampedVel * 0.19
        let snapped = min(max(0, Int(projected.rounded())), max(0, totalCount - 1))
        targetProgress = Double(snapped)
        startDisplayLink()
    }

    func animateTo(index: Int) {
        let maxIdx = max(0, totalCount - 1)
        let clamped = min(max(0, index), maxIdx)
        isInteracting = false
        dragOvershoot = 0
        TimeMachineHaptics.shared.prepare()
        if UIAccessibility.isReduceMotionEnabled {
            setImmediate(progress: Double(clamped))
            TimeMachineHaptics.shared.playFocalLatch(settledIndex: clamped, impactSpeed: 0.4)
            return
        }
        targetProgress = Double(clamped)
        lastHapticCrossIndex = Int(continuousProgress.rounded())
        startDisplayLink()
    }

    private func startDisplayLink() {
        isCoastingOrSettling = true
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        isCoastingOrSettling = false
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let dt = min(max(link.targetTimestamp - link.timestamp, 1.0 / 240.0), 1.0 / 30.0)
        let maxIdx = Double(max(0, totalCount - 1))
        let prev = continuousProgress
        let prevVel = velocity

        if abs(velocity) > 3.2 && continuousProgress >= 0 && continuousProgress <= maxIdx {
            continuousProgress += velocity * dt
            velocity *= pow(0.018, dt)
            if continuousProgress < 0 {
                continuousProgress = 0
                velocity = 0
                targetProgress = 0
                TimeMachineHaptics.shared.playBoundaryResistance(overshoot: 0.28, atLowerEdge: true)
            } else if continuousProgress > maxIdx {
                continuousProgress = maxIdx
                velocity = 0
                targetProgress = maxIdx
                TimeMachineHaptics.shared.playBoundaryResistance(overshoot: 0.28, atLowerEdge: false)
            } else {
                targetProgress = min(max(0, (continuousProgress + velocity * 0.14).rounded()), maxIdx)
            }
        } else {
            let displacement = continuousProgress - targetProgress
            let stiffness: Double = 245.0
            let damping: Double = 2.0 * sqrt(stiffness) * 0.96
            let accel = -stiffness * displacement - damping * velocity
            velocity += accel * dt
            continuousProgress += velocity * dt
        }

        let accel = (velocity - prevVel) / dt
        evaluateContinuousHaptics(
            previousProgress: prev,
            currentProgress: continuousProgress,
            velocity: velocity,
            acceleration: accel
        )

        let rounded = min(max(0, Int(continuousProgress.rounded())), max(0, totalCount - 1))
        if rounded != selectedIndex {
            selectedIndex = rounded
            onFocusChanged?(rounded)
        }

        frameDidTick?(continuousProgress, velocity)

        let settled = abs(continuousProgress - targetProgress) < 0.0022 && abs(velocity) < 0.04
        if settled {
            continuousProgress = targetProgress
            velocity = 0
            dragOvershoot = 0
            let finalIdx = min(max(0, Int(targetProgress.rounded())), max(0, totalCount - 1))
            if finalIdx != selectedIndex {
                selectedIndex = finalIdx
                onFocusChanged?(finalIdx)
            }
            frameDidTick?(continuousProgress, 0)
            stopDisplayLink()
            TimeMachineHaptics.shared.playFocalLatch(settledIndex: finalIdx, impactSpeed: abs(prevVel))
        }
    }

    private func evaluateContinuousHaptics(
        previousProgress: Double,
        currentProgress: Double,
        velocity: Double,
        acceleration: Double
    ) {
        guard totalCount > 1 else { return }
        let maxIdx = totalCount - 1
        let prevIdx = min(max(0, Int(previousProgress.rounded())), maxIdx)
        let currIdx = min(max(0, Int(currentProgress.rounded())), maxIdx)

        let reversed = (previousVelocity > 0.35 && velocity < -0.35) || (previousVelocity < -0.35 && velocity > 0.35)

        if currIdx != prevIdx && currIdx != lastHapticCrossIndex {
            let tier = crossingTierResolver?(lastHapticCrossIndex, currIdx) ?? .standard
            let density = densityResolver?(currentProgress) ?? 1.0
            lastHapticCrossIndex = currIdx
            TimeMachineHaptics.shared.playDetentCrossing(
                tier: tier,
                velocityIndicesPerSecond: velocity,
                acceleration: acceleration,
                checkpointDensity: density,
                directionReversed: reversed
            )
            return
        }

        let fractional = currentProgress - currentProgress.rounded()
        if abs(velocity) > 0.15 && abs(velocity) < 8.5 && abs(fractional) > 0.07 && abs(fractional) < 0.24 {
            TimeMachineHaptics.shared.playApproachFocusDetent(
                targetIndex: currIdx,
                velocityIndicesPerSecond: velocity
            )
        }
    }
}

// MARK: - SwiftUI Bridge

struct TimeMachineSpatialStackRepresentable: UIViewRepresentable {
    let items: [TimeMachineCardItem]
    @ObservedObject var navigation: TimeMachineNavigationState
    let onTapForeground: (TimeMachineCardItem) -> Void
    var onProgressFrame: ((Double, Double) -> Void)?

    func makeUIView(context: Context) -> TimeMachineTunnelView {
        let view = TimeMachineTunnelView()
        view.attach(navigation: navigation)
        view.onTapForeground = onTapForeground
        view.onProgressFrame = onProgressFrame
        view.updateItems(items)
        return view
    }

    func updateUIView(_ uiView: TimeMachineTunnelView, context: Context) {
        uiView.onTapForeground = onTapForeground
        uiView.onProgressFrame = onProgressFrame
        uiView.updateItems(items)
        uiView.syncCameraToCurrentState()
    }
}

// MARK: - 3D Spatial Tunnel Viewport

final class TimeMachineTunnelView: UIView, UIGestureRecognizerDelegate {
    private static let maxPoolSize = 13

    var onTapForeground: ((TimeMachineCardItem) -> Void)?
    var onProgressFrame: ((Double, Double) -> Void)?

    private weak var navigation: TimeMachineNavigationState?
    private var items: [TimeMachineCardItem] = []
    private var pool: [TimeMachineWindowCardView] = []
    private var activeSlots: [UUID: TimeMachineWindowCardView] = [:]

    private var camera = TimeMachineCamera()
    private var lastRenderedProgress: Double = -999
    private var dragStartProgress: Double = 0
    private var lastFrameBounds: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        for _ in 0..<Self.maxPoolSize {
            let card = TimeMachineWindowCardView()
            card.isHidden = true
            card.onTapCard = { [weak self] tapped in
                self?.handleCardTap(tapped)
            }
            addSubview(card)
            pool.append(card)
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            for slot in self.pool {
                slot.invalidateOpticalCache()
            }
            self.lastRenderedProgress = -999
            self.syncCameraToCurrentState(force: true)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(navigation: TimeMachineNavigationState) {
        self.navigation = navigation
        navigation.frameDidTick = { [weak self] progress, velocity in
            self?.render(progress: progress, velocity: velocity)
            self?.onProgressFrame?(progress, velocity)
        }
    }

    func updateItems(_ newItems: [TimeMachineCardItem]) {
        guard items != newItems else { return }
        items = newItems
        lastRenderedProgress = -999
        syncCameraToCurrentState(force: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastFrameBounds.size {
            lastFrameBounds = bounds
            lastRenderedProgress = -999
            syncCameraToCurrentState(force: true)
        }
    }

    func syncCameraToCurrentState(force: Bool = false) {
        let progress = navigation?.continuousProgress ?? 0
        if force || abs(progress - lastRenderedProgress) > 0.0004 {
            render(progress: progress, velocity: 0)
        }
    }

    // MARK: - Gesture Handling

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let navigation, items.count > 1 else { return }
        let stridePt = max(bounds.height * 0.22, 128.0)

        switch recognizer.state {
        case .began:
            dragStartProgress = navigation.continuousProgress
            navigation.beginInteractiveDrag()

        case .changed:
            let translation = recognizer.translation(in: self)
            let deltaIndices = Double(translation.y) / Double(stridePt)
            let velIndices = Double(recognizer.velocity(in: self).y) / Double(stridePt)
            navigation.updateInteractiveProgress(
                rawProgress: dragStartProgress + deltaIndices,
                instantaneousVelocity: velIndices
            )

        case .ended, .cancelled, .failed:
            let velIndices = Double(recognizer.velocity(in: self).y) / Double(stridePt)
            navigation.endInteractiveDrag(velocityIndicesPerSecond: velIndices)

        default:
            break
        }
    }

    private func handleCardTap(_ card: TimeMachineWindowCardView) {
        guard let id = card.boundItemID,
              let index = items.firstIndex(where: { $0.id == id }),
              let navigation
        else {
            return
        }
        if index == navigation.selectedIndex && abs(navigation.continuousProgress - Double(index)) < 0.16 {
            onTapForeground?(items[index])
        } else {
            navigation.animateTo(index: index)
        }
    }

    // MARK: - 3D Virtual Camera Projection & Virtualization

    private func render(progress: Double, velocity: Double) {
        guard bounds.width > 40, bounds.height > 80 else { return }
        lastRenderedProgress = progress

        guard !items.isEmpty else {
            for slot in pool {
                slot.isHidden = true
                slot.unmarkSlot()
            }
            activeSlots.removeAll()
            return
        }

        let safeTop = safeAreaInsets.top
        let safeBottom = safeAreaInsets.bottom
        let isPad = bounds.width >= 600
        let isCompactHeight = bounds.height < 700
        let isRTL = traitCollection.layoutDirection == .rightToLeft

        // Slimmer vernier column + balanced optical center (approx 45% screen X on iPhone)
        // keeps hero card visually aligned with top header & bottom dock while clearing rail ticks.
        let railReserved: CGFloat = isPad ? 92 : 62
        let edgePadding: CGFloat = isPad ? 36 : 24
        let availableWidth = max(210, bounds.width - edgePadding - railReserved)

        let topClearance: CGFloat = safeTop + (isCompactHeight ? 42 : 50)
        let bottomClearance: CGFloat = safeBottom + (isPad ? 76 : 68)
        let stageHeight = max(240, bounds.height - topClearance - bottomClearance)

        let cardWidth: CGFloat = isPad ? min(availableWidth, 504) : min(availableWidth, 286)
        let cardHeight: CGFloat = isPad ? min(stageHeight * 0.48, 396) : min(stageHeight * 0.46, 332)
        let focalCenterRatio: CGFloat = 0.55

        let singleFactor = CGFloat(min(max(items.count - 1, 0), 3)) / 3.0
        let deadCenterY = topClearance + stageHeight * 0.49
        let tunnelCenterY = topClearance + stageHeight * focalCenterRatio
        let fgCenterY = deadCenterY + (tunnelCenterY - deadCenterY) * singleFactor
        let fgTopY = fgCenterY - cardHeight * 0.5
        let horizonTopY = topClearance + 10

        let baseCenterX: CGFloat = bounds.width * (
            isPad
                ? (isRTL ? 0.515 : 0.485)
                : (isRTL ? 0.545 : 0.455)
        )

        var visibleEntries: [(index: Int, item: TimeMachineCardItem, depth: Double)] = []
        let minVisible = max(0, Int(floor(progress - 0.72)))
        let maxVisible = min(items.count - 1, Int(ceil(progress + 8.6)))

        if minVisible <= maxVisible {
            for idx in minVisible...maxVisible {
                let depth = Double(idx) - progress
                if depth >= -0.72 && depth <= 8.6 {
                    visibleEntries.append((idx, items[idx], depth))
                }
            }
        }

        let sortedByDepth = visibleEntries.sorted { $0.depth < $1.depth }.prefix(pool.count)
        let visibleIDs = Set(sortedByDepth.map(\.item.id))

        for (id, slot) in activeSlots where !visibleIDs.contains(id) {
            slot.isHidden = true
            slot.unmarkSlot()
            activeSlots.removeValue(forKey: id)
        }

        let lateralVelocityShift = CGFloat(min(max(velocity * 0.35, -4.0), 4.0))
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        for entry in sortedByDepth {
            let slot: TimeMachineWindowCardView
            if let existing = activeSlots[entry.item.id] {
                slot = existing
            } else if let free = pool.first(where: { $0.boundItemID == nil }) {
                slot = free
                activeSlots[entry.item.id] = free
            } else {
                continue
            }

            let cardSize = CGSize(width: cardWidth, height: cardHeight)
            slot.bind(item: entry.item, targetSize: cardSize)

            let depth = entry.depth
            let scale = camera.perspectiveScale(forDepth: depth)
            let alpha = camera.opticalAlpha(forDepth: depth)
            let coc = camera.circleOfConfusionPoints(forDepth: depth)

            let centerY: CGFloat
            if depth >= 0 {
                let t = camera.verticalTunnelProgress(forDepth: depth)
                let projectedTopY = fgTopY + (horizonTopY - fgTopY) * CGFloat(t)
                centerY = projectedTopY + (cardHeight * scale) * 0.5
            } else {
                centerY = fgCenterY + CGFloat(abs(depth)) * 235.0
            }

            let convergeT = CGFloat(min(max(depth, 0), 8) * 0.008)
            let corridorX = bounds.width * (
                isPad
                    ? (isRTL ? 0.515 : 0.485)
                    : (isRTL ? 0.54 : 0.46)
            )
            let centerX = baseCenterX + (corridorX - baseCenterX) * convergeT
            let sway = reduceMotion ? 0 : lateralVelocityShift * CGFloat(max(0, 1.0 - depth * 0.14))

            slot.bounds = CGRect(origin: .zero, size: cardSize)
            slot.center = CGPoint(x: centerX + sway, y: centerY)
            slot.isHidden = alpha < 0.015
            slot.alpha = alpha
            slot.layer.zPosition = CGFloat(1000.0 - depth * 12.0)

            var transform = CATransform3DIdentity
            transform.m34 = -1.0 / 980.0
            transform = CATransform3DScale(transform, scale, scale, 1.0)
            if !reduceMotion {
                let pitch = CGFloat((-1.5 - min(max(depth, 0), 6) * 0.38) * .pi / 180.0)
                transform = CATransform3DRotate(transform, pitch, 1, 0, 0)
            }
            slot.layer.transform = transform

            let isForeground = abs(depth) < 0.22
            slot.isUserInteractionEnabled = depth > -0.35 && depth < 5.0
            slot.applyOpticalFocus(
                depth: depth,
                circleOfConfusionPoints: coc,
                isForeground: isForeground
            )
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}

// MARK: - 3-Stop Full-Retina Optical Bokeh Cache

private final class OpticalBokehSet: NSObject {
    let near: UIImage?
    let mid: UIImage?
    let far: UIImage?

    init(near: UIImage?, mid: UIImage?, far: UIImage?) {
        self.near = near
        self.mid = mid
        self.far = far
    }
}

// MARK: - Pure Apple Liquid Glass Checkpoint Window

final class TimeMachineWindowCardView: UIView {
    private static let bokehCache: NSCache<NSString, OpticalBokehSet> = {
        let cache = NSCache<NSString, OpticalBokehSet>()
        cache.countLimit = 48
        return cache
    }()

    var onTapCard: ((TimeMachineWindowCardView) -> Void)?
    private(set) var boundItemID: UUID?

    private let shadowShell = UIView()
    private let glassEffectView = UIVisualEffectView(effect: nil)
    private let rimHighlightView = UIView()
    private let specularTopLine = CAGradientLayer()

    private let opticalStage = UIView()
    private let crispContentView = UIView()
    private let bokehNearImageView = UIImageView()
    private let bokehMidImageView = UIImageView()
    private let bokehFarImageView = UIImageView()

    // Clean Editorial Interior (Zero rings, zero divider hairlines, zero clutter)
    private let headerBar = UIView()
    private let versionLabel = UILabel()
    private let kindIconView = UIImageView()
    private let liveIndicatorDot = UIView()
    private let dateLabel = UILabel()

    private let avatarImageView = UIImageView()
    private let dotNameLabel = UILabel()
    private let signatureLabel = UILabel()

    private let narrativeContainer = UIView()
    private let summaryTitleLabel = UILabel()
    private let summaryDetailLabel = UILabel()

    private var currentItem: TimeMachineCardItem?
    private var currentTargetSize: CGSize = .zero
    private var cachedBokehKey: NSString?

    private let cardCornerRadius: CGFloat = 24

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        setupHierarchy()

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applySurfaceAppearance()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func unmarkSlot() {
        boundItemID = nil
        currentItem = nil
        cachedBokehKey = nil
    }

    func invalidateOpticalCache() {
        cachedBokehKey = nil
        bokehNearImageView.image = nil
        bokehMidImageView.image = nil
        bokehFarImageView.image = nil
    }

    func bind(item: TimeMachineCardItem, targetSize: CGSize) {
        let sizeChanged = abs(currentTargetSize.width - targetSize.width) > 1
            || abs(currentTargetSize.height - targetSize.height) > 1

        if boundItemID == item.id && !sizeChanged {
            return
        }

        boundItemID = item.id
        currentItem = item
        currentTargetSize = targetSize

        populateContent(item)
        bounds = CGRect(origin: .zero, size: targetSize)
        layoutIfNeeded()
        applySurfaceAppearance()
        prepareOpticalBokehIfNeeded(for: item, size: targetSize)
    }

    func applyOpticalFocus(
        depth: Double,
        circleOfConfusionPoints coc: Double,
        isForeground: Bool
    ) {
        let clampedDepth = max(-0.90, min(depth, 8.6))

        // 3-stop smooth optical CoC interpolation: 0 -> 1.65 (near) -> 4.8 (mid) -> 11.5 (far)
        @inline(__always) func smootherstep(_ t: Double) -> CGFloat {
            let x = max(0.0, min(1.0, t))
            return CGFloat(x * x * x * (x * (x * 6.0 - 15.0) + 10.0))
        }

        if coc <= 0.15 {
            crispContentView.alpha = 1
            bokehNearImageView.alpha = 0
            bokehMidImageView.alpha = 0
            bokehFarImageView.alpha = 0
            opticalStage.transform = .identity
        } else if coc <= 1.65 {
            let w = smootherstep((coc - 0.15) / 1.50)
            crispContentView.alpha = 1.0 - w
            bokehNearImageView.alpha = w
            bokehMidImageView.alpha = 0
            bokehFarImageView.alpha = 0
            opticalStage.transform = .identity
        } else if coc <= 4.8 {
            let w = smootherstep((coc - 1.65) / 3.15)
            crispContentView.alpha = 0
            bokehNearImageView.alpha = 1.0 - w
            bokehMidImageView.alpha = w
            bokehFarImageView.alpha = 0
            let breathe = 1.0 + w * 0.005
            opticalStage.transform = CGAffineTransform(scaleX: breathe, y: breathe)
        } else {
            let w = smootherstep((coc - 4.8) / 6.7)
            crispContentView.alpha = 0
            bokehNearImageView.alpha = 0
            bokehMidImageView.alpha = 1.0 - w
            bokehFarImageView.alpha = w
            let breathe = 1.005 + w * 0.008
            opticalStage.transform = CGAffineTransform(scaleX: breathe, y: breathe)
        }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let depthFraction = CGFloat(min(max(clampedDepth, 0), 6.5) / 6.5)

        // Pure clear glass stays bright in foreground and attenuates interior legibility smoothly in far distance.
        opticalStage.alpha = 1.0 - depthFraction * 0.36
        shadowShell.layer.shadowOpacity = isForeground
            ? (isDark ? 0.36 : 0.14)
            : max(0.02, (isDark ? 0.22 : 0.08) * Float(1.0 - depthFraction * 0.90))
        rimHighlightView.alpha = isForeground ? 1.0 : max(0.22, 1.0 - depthFraction * 0.72)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        shadowShell.frame = b
        shadowShell.layer.shadowPath = UIBezierPath(roundedRect: b, cornerRadius: cardCornerRadius).cgPath
        glassEffectView.frame = b
        rimHighlightView.frame = b
        specularTopLine.frame = CGRect(x: 20, y: 0.5, width: max(0, b.width - 40), height: 1.0)
        opticalStage.frame = b
        crispContentView.frame = b
        bokehNearImageView.frame = b
        bokehMidImageView.frame = b
        bokehFarImageView.frame = b

        let pad: CGFloat = b.width > 400 ? 24 : 20
        let headerH: CGFloat = 42
        headerBar.frame = CGRect(x: 0, y: 4, width: b.width, height: headerH)

        // Header leading: compact version + kind icon
        versionLabel.sizeToFit()
        var leadingX: CGFloat = pad
        if !liveIndicatorDot.isHidden {
            liveIndicatorDot.frame = CGRect(x: leadingX, y: (headerH - 5) * 0.5, width: 5, height: 5)
            liveIndicatorDot.layer.cornerRadius = 2.5
            leadingX += 10
        }
        kindIconView.frame = CGRect(x: leadingX, y: (headerH - 12) * 0.5, width: 12, height: 12)
        leadingX += 17
        versionLabel.frame = CGRect(
            x: leadingX,
            y: (headerH - versionLabel.bounds.height) * 0.5,
            width: versionLabel.bounds.width,
            height: versionLabel.bounds.height
        )

        let dateLeft = versionLabel.frame.maxX + 10
        let dateW = max(60, b.width - pad - dateLeft)
        dateLabel.frame = CGRect(
            x: dateLeft,
            y: (headerH - 16) * 0.5,
            width: dateW,
            height: 16
        )

        // Bottom evolution narrative
        let narrativeH: CGFloat = b.height > 360 ? 78 : 68
        narrativeContainer.frame = CGRect(
            x: 0,
            y: b.height - narrativeH - 6,
            width: b.width,
            height: narrativeH
        )
        summaryTitleLabel.frame = CGRect(x: pad, y: 4, width: max(40, b.width - pad * 2), height: 20)
        summaryDetailLabel.frame = CGRect(
            x: pad,
            y: 26,
            width: max(40, b.width - pad * 2),
            height: narrativeH - 30
        )

        // Visual core: unringed living Dot character breathing gracefully inside glass
        let heroTop = headerBar.frame.maxY + 4
        let heroBottom = narrativeContainer.frame.minY - 6
        let heroH = max(72, heroBottom - heroTop)
        let avatarSize: CGFloat = min(max(heroH * 0.56, 76), b.width > 400 ? 128 : 102)

        let blockH = avatarSize + 44
        let blockStartY = heroTop + max(0, (heroH - blockH) * 0.42)

        avatarImageView.frame = CGRect(
            x: (b.width - avatarSize) * 0.5,
            y: blockStartY,
            width: avatarSize,
            height: avatarSize
        )
        dotNameLabel.frame = CGRect(
            x: pad,
            y: avatarImageView.frame.maxY + 6,
            width: max(40, b.width - pad * 2),
            height: 22
        )
        signatureLabel.frame = CGRect(
            x: pad,
            y: dotNameLabel.frame.maxY + 2,
            width: max(40, b.width - pad * 2),
            height: 16
        )
    }

    // MARK: - Private Setup

    private func setupHierarchy() {
        shadowShell.backgroundColor = .clear
        shadowShell.layer.shadowColor = UIColor.black.cgColor
        shadowShell.layer.shadowOffset = CGSize(width: 0, height: 14)
        shadowShell.layer.shadowRadius = 24
        shadowShell.layer.shadowOpacity = 0.24
        addSubview(shadowShell)

        configureGlassEffect()
        addSubview(glassEffectView)

        opticalStage.clipsToBounds = true
        opticalStage.layer.cornerRadius = cardCornerRadius
        opticalStage.layer.cornerCurve = .continuous
        glassEffectView.contentView.addSubview(opticalStage)

        crispContentView.backgroundColor = .clear
        opticalStage.addSubview(crispContentView)

        for imgView in [bokehNearImageView, bokehMidImageView, bokehFarImageView] {
            imgView.contentMode = .scaleToFill
            imgView.alpha = 0
            opticalStage.addSubview(imgView)
        }

        rimHighlightView.isUserInteractionEnabled = false
        rimHighlightView.backgroundColor = .clear
        rimHighlightView.layer.cornerRadius = cardCornerRadius
        rimHighlightView.layer.cornerCurve = .continuous
        rimHighlightView.layer.borderWidth = 0.6
        specularTopLine.startPoint = CGPoint(x: 0, y: 0.5)
        specularTopLine.endPoint = CGPoint(x: 1, y: 0.5)
        rimHighlightView.layer.addSublayer(specularTopLine)
        glassEffectView.contentView.addSubview(rimHighlightView)

        crispContentView.addSubview(headerBar)
        headerBar.addSubview(liveIndicatorDot)
        headerBar.addSubview(kindIconView)
        headerBar.addSubview(versionLabel)
        headerBar.addSubview(dateLabel)

        kindIconView.contentMode = .scaleAspectFit
        versionLabel.font = UIFont.digits(ofSize: 13, weight: .semibold)
        dateLabel.font = UIFont.digits(ofSize: 12, weight: .medium)
        dateLabel.textAlignment = .right

        avatarImageView.contentMode = .scaleAspectFit
        crispContentView.addSubview(avatarImageView)

        dotNameLabel.font = UIFont.face(ofSize: 18, weight: .semibold)
        dotNameLabel.textAlignment = .center
        dotNameLabel.lineBreakMode = .byTruncatingTail
        crispContentView.addSubview(dotNameLabel)

        signatureLabel.font = UIFont.face(ofSize: 12.5, weight: .regular)
        signatureLabel.textAlignment = .center
        signatureLabel.lineBreakMode = .byTruncatingTail
        crispContentView.addSubview(signatureLabel)

        crispContentView.addSubview(narrativeContainer)
        summaryTitleLabel.font = UIFont.face(ofSize: 14.5, weight: .semibold)
        summaryTitleLabel.textAlignment = .center
        summaryTitleLabel.lineBreakMode = .byTruncatingTail
        narrativeContainer.addSubview(summaryTitleLabel)

        summaryDetailLabel.font = UIFont.face(ofSize: 12.5, weight: .regular)
        summaryDetailLabel.textAlignment = .center
        summaryDetailLabel.numberOfLines = 2
        summaryDetailLabel.lineBreakMode = .byTruncatingTail
        narrativeContainer.addSubview(summaryDetailLabel)
    }

    private func configureGlassEffect() {
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = false
            glassEffectView.effect = glass
            glassEffectView.cornerConfiguration = .uniformCorners(radius: .fixed(cardCornerRadius))
        } else {
            glassEffectView.effect = UIBlurEffect(style: .systemUltraThinMaterial)
            glassEffectView.layer.cornerRadius = cardCornerRadius
            glassEffectView.layer.cornerCurve = .continuous
            glassEffectView.clipsToBounds = true
        }
    }

    private func populateContent(_ item: TimeMachineCardItem) {
        liveIndicatorDot.isHidden = !item.isLatest
        kindIconView.image = UIImage(icon: item.manifest.kind.symbol)
        versionLabel.text = "v\(item.manifest.version)"
        dateLabel.text = Self.compactDateLabel(for: item.manifest.createdAt)

        avatarImageView.image = item.portraitImage
        dotNameLabel.text = item.dotName
        signatureLabel.text = item.signaturePhrase

        summaryTitleLabel.text = item.summaryTitle
        summaryDetailLabel.text = item.summaryDetail

        accessibilityLabel = "\(item.dotName), v\(item.manifest.version), \(dateLabel.text ?? ""), \(item.summaryTitle)"
    }

    private func applySurfaceAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark

        rimHighlightView.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.22)
            : UIColor.white.withAlphaComponent(0.84)
        ).cgColor

        specularTopLine.colors = [
            UIColor.clear.cgColor,
            (isDark ? UIColor.white.withAlphaComponent(0.46) : UIColor.white).cgColor,
            UIColor.clear.cgColor,
        ]

        liveIndicatorDot.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.92) : UIColor(white: 0.12, alpha: 1)
        kindIconView.tintColor = isDark ? UIColor.white.withAlphaComponent(0.70) : UIColor(white: 0.30, alpha: 1)
        versionLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.94) : UIColor(white: 0.10, alpha: 1)
        dateLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.64) : UIColor(white: 0.34, alpha: 1)

        dotNameLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.96) : UIColor(white: 0.08, alpha: 1)
        signatureLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.58) : UIColor(white: 0.38, alpha: 1)

        summaryTitleLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.92) : UIColor(white: 0.10, alpha: 1)
        summaryDetailLabel.textColor = isDark ? UIColor.white.withAlphaComponent(0.60) : UIColor(white: 0.36, alpha: 1)
    }

    private func prepareOpticalBokehIfNeeded(for item: TimeMachineCardItem, size: CGSize) {
        let style = traitCollection.userInterfaceStyle == .dark ? "d" : "l"
        let key = "v4_\(item.id.uuidString)_\(style)_\(Int(size.width))x\(Int(size.height))" as NSString
        guard cachedBokehKey != key else { return }
        cachedBokehKey = key

        if let cached = Self.bokehCache.object(forKey: key) {
            bokehNearImageView.image = cached.near
            bokehMidImageView.image = cached.mid
            bokehFarImageView.image = cached.far
            return
        }

        guard size.width > 16, size.height > 16 else { return }
        let prevAlpha = crispContentView.alpha
        crispContentView.alpha = 1
        let renderer = UIGraphicsImageRenderer(size: size)
        let snapshot = renderer.image { ctx in
            crispContentView.layer.render(in: ctx.cgContext)
        }
        crispContentView.alpha = prevAlpha

        let near = TimeMachineOpticalDefocusEngine.shared.renderOpticalBokeh(from: snapshot, radiusPoints: 1.65, highlightBoost: 0.12)
        let mid = TimeMachineOpticalDefocusEngine.shared.renderOpticalBokeh(from: snapshot, radiusPoints: 4.8, highlightBoost: 0.24)
        let far = TimeMachineOpticalDefocusEngine.shared.renderOpticalBokeh(from: snapshot, radiusPoints: 11.5, highlightBoost: 0.38)
        Self.bokehCache.setObject(OpticalBokehSet(near: near, mid: mid, far: far), forKey: key)
        bokehNearImageView.image = near
        bokehMidImageView.image = mid
        bokehFarImageView.image = far
    }

    @objc private func handleTap() {
        onTapCard?(self)
    }

    static func cleanRelativeDay(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: ",， \t\n"))
    }

    private static func compactDateLabel(for date: Date) -> String {
        let locale = AppLocalePreferences.shared.formattingLocale
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            let today = cleanRelativeDay(L10n.string("checkpoints.dot_checkpoints.today", table: .checkpoints))
            return "\(today) · \(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)))"
        }
        if cal.isDateInYesterday(date) {
            let yesterday = cleanRelativeDay(L10n.string("checkpoints.dot_checkpoints.yesterday", table: .checkpoints))
            return "\(yesterday) · \(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)))"
        }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }
}
