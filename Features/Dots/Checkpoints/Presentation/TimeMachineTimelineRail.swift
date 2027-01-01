import SwiftUI
import UIKit

/// Unified Precision Vernier Timeline rail anchored at the trailing edge.
///
/// Renders continuous Focus+Context optical graduations (major/minor + interpolated sub-ticks),
/// collision-free temporal boundary labels, and a single unified Liquid Glass slider lens
/// synchronized 1:1 with the 3D spatial tunnel and velocity-aware Core Haptics.
struct TimeMachineTimelineRail: View {
    let items: [TimeMachineCardItem]
    @ObservedObject var navigation: TimeMachineNavigationState
    var onProgressFrame: ((Double, Double) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isDraggingThumb = false
    @State private var previousDragSample: (y: CGFloat, time: TimeInterval)?
    @State private var filteredDragVelocityIndices: Double = 0

    var body: some View {
        GeometryReader { geo in
            if items.isEmpty {
                EmptyView()
            } else if items.count == 1 {
                singleCheckpointScale(in: geo.size)
            } else {
                precisionScale(in: geo.size)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string("checkpoints.dot_checkpoints.time_machine", table: .checkpoints))
        .accessibilityValue(accessibilitySummary)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                navigation.animateTo(index: min(items.count - 1, navigation.selectedIndex + 1))
            case .decrement:
                navigation.animateTo(index: max(0, navigation.selectedIndex - 1))
            @unknown default:
                break
            }
        }
    }

    // MARK: - Single Checkpoint Baseline Scale

    private func singleCheckpointScale(in size: CGSize) -> some View {
        let isDark = colorScheme == .dark
        return ZStack(alignment: .trailing) {
            unifiedGlassLens(
                versionText: "v\(items[0].manifest.version)",
                dateText: nil,
                isActiveDrag: false,
                isDark: isDark
            )
            .position(x: size.width * 0.5, y: size.height * 0.5)
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Continuous Focus+Context Precision Scale

    private func precisionScale(in size: CGSize) -> some View {
        let count = items.count
        let progress = navigation.continuousProgress
        let isDark = colorScheme == .dark
        let trackHeight = adaptiveTrackHeight(forCount: count, availableHeight: size.height)
        let trackTopY = max(14, (size.height - trackHeight) * 0.5)

        let positions = computeFocusContextYPositions(
            count: count,
            focus: progress,
            trackHeight: trackHeight
        )
        let thumbY = min(max(0, interpolateY(at: progress, positions: positions, trackHeight: trackHeight)), trackHeight)
        let lensCenterY = trackTopY + thumbY

        let activeIndex = min(max(0, Int(progress.rounded())), count - 1)
        let activeItem = items[activeIndex]
        let tiers = boundaryTiers(for: items)
        let labels = computeVisibleBoundaryLabels(
            items: items,
            tiers: tiers,
            positions: positions,
            trackTopY: trackTopY,
            loupeCenterY: lensCenterY
        )

        return ZStack(alignment: .topTrailing) {
            // Precision continuous ruler markings & sub-tick subdivisions.
            Canvas { context, canvasSize in
                drawPrecisionGraduations(
                    context: &context,
                    canvasSize: canvasSize,
                    trackTopY: trackTopY,
                    trackHeight: trackHeight,
                    positions: positions,
                    tiers: tiers,
                    focus: progress,
                    isDark: isDark
                )
            }
            .allowsHitTesting(false)

            // Whisper-quiet boundary labels aligned clearly left of ticks + milestone dots.
            ForEach(labels) { entry in
                Text(entry.text)
                    .font(.face(size: 10, weight: entry.tier >= .monthBoundary ? .semibold : .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(
                        isDark
                            ? Color.white.opacity(entry.tier >= .monthBoundary ? 0.66 : 0.42)
                            : Color.black.opacity(entry.tier >= .monthBoundary ? 0.62 : 0.40)
                    )
                    .lineLimit(1)
                    .frame(width: max(36, size.width - 34), alignment: .trailing)
                    .position(x: max(18, (size.width - 34) * 0.5), y: entry.y)
                    .allowsHitTesting(false)
            }

            // Single unified Liquid Glass slider lens housing (never detached capsules).
            unifiedGlassLens(
                versionText: "v\(activeItem.manifest.version)",
                dateText: isDraggingThumb ? compactLoupeDate(for: activeItem.manifest.createdAt) : nil,
                isActiveDrag: isDraggingThumb,
                isDark: isDark
            )
            .frame(width: max(60, size.width - 4), alignment: .trailing)
            .position(x: max(30, (size.width - 4) * 0.5), y: lensCenterY)
            .scaleEffect(isDraggingThumb && !reduceMotion ? 1.04 : 1.0, anchor: .trailing)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.80), value: isDraggingThumb)
            .allowsHitTesting(false)

            // Continuous full-height drag & tap receiver.
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            handleDragChanged(
                                locationY: value.location.y,
                                trackTopY: trackTopY,
                                trackHeight: trackHeight,
                                count: count
                            )
                        }
                        .onEnded { value in
                            handleDragEnded(
                                startLocationY: value.startLocation.y,
                                endLocationY: value.location.y,
                                predictedEndY: value.predictedEndLocation.y,
                                trackTopY: trackTopY,
                                trackHeight: trackHeight,
                                positions: positions
                            )
                        }
                )
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Single Unified Liquid Glass Lens Thumb

    @ViewBuilder
    private func unifiedGlassLens(
        versionText: String,
        dateText: String?,
        isActiveDrag: Bool,
        isDark: Bool
    ) -> some View {
        let hairlineColor = isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.84)
        let lensBody = HStack(spacing: 6) {
            if let dateText {
                Text(dateText)
                    .font(.face(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(isDark ? Color.white.opacity(0.68) : Color.black.opacity(0.60))
                    .lineLimit(1)
            }
            Text(versionText)
                .font(.face(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88))
                .lineLimit(1)

            Capsule(style: .continuous)
                .fill(hairlineColor)
                .frame(width: 11, height: 1.75)
        }
        .padding(.leading, isActiveDrag ? 10 : 8)
        .padding(.trailing, 5)
        .padding(.vertical, isActiveDrag ? 6.5 : 5.5)
        .fixedSize()
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    isDark ? Color.white.opacity(isActiveDrag ? 0.34 : 0.18) : Color.white.opacity(0.86),
                    lineWidth: 0.6
                )
        )

        if #available(iOS 26.0, *), !reduceTransparency {
            lensBody
                .glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
                .shadow(color: Color.black.opacity(isDark ? 0.32 : 0.12), radius: 8, y: 2)
        } else {
            lensBody
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        }
    }

    // MARK: - Precision Vernier Canvas

    private func drawPrecisionGraduations(
        context: inout GraphicsContext,
        canvasSize: CGSize,
        trackTopY: CGFloat,
        trackHeight: CGFloat,
        positions: [CGFloat],
        tiers: [TimeMachineHaptics.CrossingTier],
        focus: Double,
        isDark: Bool
    ) {
        let count = positions.count
        guard count > 1 else { return }

        let railRightX = canvasSize.width - 7
        let inkBase: Color = isDark ? .white : .black

        // Subtle continuous meridian hair-axis anchored behind ticks.
        var meridian = Path()
        meridian.move(to: CGPoint(x: railRightX - 3, y: trackTopY))
        meridian.addLine(to: CGPoint(x: railRightX - 3, y: trackTopY + trackHeight))
        context.stroke(meridian, with: .color(inkBase.opacity(0.11)), lineWidth: 0.5)

        // Sub-tick micrometer subdivisions inside expanded intervals so few items still read as a continuous instrument.
        for i in 0..<(count - 1) {
            let y0 = trackTopY + positions[i]
            let y1 = trackTopY + positions[i + 1]
            let span = abs(y0 - y1)
            let subdivisions = span > 34 ? 4 : (span > 18 ? 2 : 0)
            guard subdivisions > 0 else { continue }
            let distMid = abs((Double(i) + 0.5) - focus)
            let subOpacity = max(0.08, 0.22 - distMid * 0.025)
            for step in 1..<subdivisions {
                let sy = y0 + (y1 - y0) * (CGFloat(step) / CGFloat(subdivisions))
                var sub = Path()
                sub.move(to: CGPoint(x: railRightX - 4.5, y: sy))
                sub.addLine(to: CGPoint(x: railRightX, y: sy))
                context.stroke(sub, with: .color(inkBase.opacity(subOpacity)), lineWidth: 0.6)
            }
        }

        let strideStep = count > 64 ? 3 : (count > 34 ? 2 : 1)

        for i in 0..<count {
            let dist = abs(Double(i) - focus)
            let tier = tiers[i]
            let inFocusZone = dist < 6.5
            if tier == .standard && !inFocusZone && (i % strideStep != 0) && i != 0 && i != count - 1 {
                continue
            }

            let y = trackTopY + positions[i]
            let proximity = max(0.0, 1.0 - dist / 4.2)

            let length: CGFloat
            let thickness: CGFloat
            let opacity: Double

            switch tier {
            case .yearOrMilestone:
                length = 15 + CGFloat(proximity * 3.5)
                thickness = 1.4
                opacity = 0.72
            case .monthBoundary:
                length = 12 + CGFloat(proximity * 3.0)
                thickness = 1.2
                opacity = 0.56
            case .dayBoundary:
                length = 9.5 + CGFloat(proximity * 2.5)
                thickness = 1.05
                opacity = 0.44
            case .standard:
                length = 6.5 + CGFloat(proximity * 4.0)
                thickness = proximity > 0.4 ? 1.05 : 0.75
                opacity = 0.24 + proximity * 0.44
            }

            var tick = Path()
            tick.move(to: CGPoint(x: railRightX - length, y: y))
            tick.addLine(to: CGPoint(x: railRightX, y: y))
            context.stroke(
                tick,
                with: .color(inkBase.opacity(dist < 0.5 ? min(1.0, opacity + 0.28) : opacity)),
                style: StrokeStyle(lineWidth: thickness, lineCap: .round)
            )

            if items[i].manifest.kind == .milestone {
                let pt = CGRect(x: railRightX - length - 4.5, y: y - 1.5, width: 3, height: 3)
                context.fill(Path(ellipseIn: pt), with: .color(inkBase.opacity(0.82)))
            }
        }
    }

    // MARK: - Drag & Tap Physics

    private func handleDragChanged(
        locationY: CGFloat,
        trackTopY: CGFloat,
        trackHeight: CGFloat,
        count: Int
    ) {
        if !isDraggingThumb {
            isDraggingThumb = true
            filteredDragVelocityIndices = 0
            previousDragSample = (locationY, ProcessInfo.processInfo.systemUptime)
            navigation.beginInteractiveDrag()
        }

        let targetY = locationY - trackTopY
        let targetProgress = solveProgress(forYInTrack: targetY, count: count, trackHeight: trackHeight)

        let now = ProcessInfo.processInfo.systemUptime
        var instVelocity: Double = filteredDragVelocityIndices
        if let prev = previousDragSample {
            let dt = max(now - prev.time, 1.0 / 240.0)
            let prevProgress = solveProgress(forYInTrack: prev.y - trackTopY, count: count, trackHeight: trackHeight)
            let rawVel = (targetProgress - prevProgress) / dt
            filteredDragVelocityIndices = filteredDragVelocityIndices * 0.55 + rawVel * 0.45
            instVelocity = filteredDragVelocityIndices
        }
        previousDragSample = (locationY, now)

        navigation.updateInteractiveProgress(
            rawProgress: targetProgress,
            instantaneousVelocity: instVelocity
        )
        onProgressFrame?(navigation.continuousProgress, instVelocity)
    }

    private func handleDragEnded(
        startLocationY: CGFloat,
        endLocationY: CGFloat,
        predictedEndY: CGFloat,
        trackTopY: CGFloat,
        trackHeight: CGFloat,
        positions: [CGFloat]
    ) {
        let travel = abs(endLocationY - startLocationY)
        isDraggingThumb = false
        previousDragSample = nil

        if travel < 5.0 {
            let localY = endLocationY - trackTopY
            if let nearest = positions.enumerated().min(by: { abs($0.element - localY) < abs($1.element - localY) }) {
                navigation.animateTo(index: nearest.offset)
            }
            return
        }

        let velocityFactor = Double(endLocationY - predictedEndY) / Double(max(trackHeight, 1))
        let releaseVel = filteredDragVelocityIndices + velocityFactor * Double(items.count) * 0.35
        navigation.endInteractiveDrag(velocityIndicesPerSecond: releaseVel)
    }

    // MARK: - Focus+Context Mathematics

    private func adaptiveTrackHeight(forCount count: Int, availableHeight: CGFloat) -> CGFloat {
        let maxUsable = max(140, availableHeight - 28)
        let natural = CGFloat(max(count - 1, 1)) * 34 + 110
        return min(maxUsable, natural)
    }

    private func computeFocusContextYPositions(
        count: Int,
        focus: Double,
        trackHeight: CGFloat
    ) -> [CGFloat] {
        guard count > 1 else { return [trackHeight * 0.5] }

        let sigma: Double = count > 28 ? 3.2 : 2.3
        let magnification: Double = count > 28 ? 4.4 : (count > 10 ? 2.4 : 1.1)

        var cumulative = [Double](repeating: 0, count: count)
        var running: Double = 0

        for i in 0..<(count - 1) {
            let midpoint = Double(i) + 0.5
            let d = (midpoint - focus) / sigma
            let weight = 1.0 + magnification * exp(-(d * d))
            running += weight
            cumulative[i + 1] = running
        }

        let total = max(running, 0.0001)
        return cumulative.map { cum in
            let normFromBottom = cum / total
            return trackHeight * CGFloat(1.0 - normFromBottom)
        }
    }

    private func interpolateY(at progress: Double, positions: [CGFloat], trackHeight: CGFloat) -> CGFloat {
        guard positions.count > 1 else { return trackHeight * 0.5 }
        let maxIdx = positions.count - 1
        let clamped = min(max(0, progress), Double(maxIdx))
        let lo = Int(floor(clamped))
        let hi = min(lo + 1, maxIdx)
        let frac = CGFloat(clamped - Double(lo))
        return positions[lo] + (positions[hi] - positions[lo]) * frac
    }

    private func solveProgress(forYInTrack y: CGFloat, count: Int, trackHeight: CGFloat) -> Double {
        guard count > 1 else { return 0 }
        let maxP = Double(count - 1)

        if y > trackHeight {
            let overRatio = Double((y - trackHeight) / max(trackHeight * 0.16, 26))
            return -overRatio * 0.65
        }
        if y < 0 {
            let overRatio = Double((-y) / max(trackHeight * 0.16, 26))
            return maxP + overRatio * 0.65
        }

        var lo: Double = 0
        var hi: Double = maxP
        for _ in 0..<18 {
            let mid = (lo + hi) * 0.5
            let pos = computeFocusContextYPositions(count: count, focus: mid, trackHeight: trackHeight)
            let midY = interpolateY(at: mid, positions: pos, trackHeight: trackHeight)
            if midY > y {
                lo = mid
            } else {
                hi = mid
            }
        }
        return (lo + hi) * 0.5
    }

    // MARK: - Collision-Free Date Markings

    private struct BoundaryLabel: Identifiable {
        let id: Int
        let text: String
        let y: CGFloat
        let tier: TimeMachineHaptics.CrossingTier
    }

    private func boundaryTiers(for items: [TimeMachineCardItem]) -> [TimeMachineHaptics.CrossingTier] {
        guard !items.isEmpty else { return [] }
        let cal = Calendar.current
        var result = [TimeMachineHaptics.CrossingTier](repeating: .standard, count: items.count)

        for i in 0..<items.count {
            if items[i].manifest.kind == .milestone {
                result[i] = .yearOrMilestone
                continue
            }
            guard i > 0 else {
                result[i] = .dayBoundary
                continue
            }
            let curr = items[i].manifest.createdAt
            let prev = items[i - 1].manifest.createdAt
            if cal.component(.year, from: curr) != cal.component(.year, from: prev) {
                result[i] = .yearOrMilestone
            } else if cal.component(.month, from: curr) != cal.component(.month, from: prev) {
                result[i] = .monthBoundary
            } else if !cal.isDate(curr, inSameDayAs: prev) {
                result[i] = .dayBoundary
            }
        }
        return result
    }

    private func computeVisibleBoundaryLabels(
        items: [TimeMachineCardItem],
        tiers: [TimeMachineHaptics.CrossingTier],
        positions: [CGFloat],
        trackTopY: CGFloat,
        loupeCenterY: CGFloat
    ) -> [BoundaryLabel] {
        guard items.count > 1 else { return [] }
        var candidates: [(index: Int, tier: TimeMachineHaptics.CrossingTier, text: String, y: CGFloat)] = []

        for i in 0..<items.count {
            let tier = tiers[i]
            let isEndpoint = (i == 0 || i == items.count - 1)
            guard tier >= .dayBoundary || isEndpoint else { continue }

            let y = trackTopY + positions[i]
            let label = (i == 0)
                ? TimeMachineWindowCardView.cleanRelativeDay(L10n.string("checkpoints.dot_checkpoints.latest", table: .checkpoints))
                : Self.railBoundaryDateLabel(for: items[i].manifest.createdAt, tier: tier)
            candidates.append((i, tier, label, y))
        }

        candidates.sort {
            if $0.tier != $1.tier { return $0.tier.rawValue > $1.tier.rawValue }
            return $0.index < $1.index
        }

        var accepted: [BoundaryLabel] = []
        let minimumSeparation: CGFloat = 28
        let currentYear = Calendar.current.component(.year, from: Date())

        for cand in candidates {
            if abs(cand.y - loupeCenterY) < 30 { continue }
            if accepted.contains(where: { abs($0.y - cand.y) < minimumSeparation }) { continue }
            // Avoid repeating "Today" / "Yesterday" or identical day labels close together on clustered captures.
            if accepted.contains(where: { $0.text == cand.text && abs($0.y - cand.y) < 120 }) { continue }
            let formattedText: String
            if cand.tier == .yearOrMilestone && Calendar.current.component(.year, from: items[cand.index].manifest.createdAt) == currentYear {
                formattedText = Self.railBoundaryDateLabel(for: items[cand.index].manifest.createdAt, tier: .dayBoundary)
            } else {
                formattedText = cand.text
            }
            accepted.append(BoundaryLabel(id: cand.index, text: formattedText, y: cand.y, tier: cand.tier))
        }

        return accepted.sorted { $0.id < $1.id }
    }

    private func compactLoupeDate(for date: Date) -> String {
        let locale = AppLocalePreferences.shared.formattingLocale
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        }
        return date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
    }

    private static func railBoundaryDateLabel(
        for date: Date,
        tier: TimeMachineHaptics.CrossingTier
    ) -> String {
        let locale = AppLocalePreferences.shared.formattingLocale
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return TimeMachineWindowCardView.cleanRelativeDay(L10n.string("checkpoints.dot_checkpoints.today", table: .checkpoints))
        }
        if cal.isDateInYesterday(date) {
            return TimeMachineWindowCardView.cleanRelativeDay(L10n.string("checkpoints.dot_checkpoints.yesterday", table: .checkpoints))
        }
        switch tier {
        case .yearOrMilestone:
            return date.formatted(.dateTime.year().month(.abbreviated).locale(locale))
        case .monthBoundary, .dayBoundary, .standard:
            return date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
        }
    }

    private var accessibilitySummary: String {
        guard items.indices.contains(navigation.selectedIndex) else { return "" }
        let item = items[navigation.selectedIndex]
        return "\(item.dotName), v\(item.manifest.version), \(compactLoupeDate(for: item.manifest.createdAt))"
    }
}
