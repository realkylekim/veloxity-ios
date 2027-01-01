import SwiftUI

/// A point-in-time cold start forecast. Capacity, context and KV figures all
/// come from the same sample and the same persisted tuning as the runtime.
struct StudioCompatibility: View {
    let model: LocalModel
    let installed: Bool
    @State private var sample: Sample?
    @Environment(\.scenePhase) private var scenePhase

    private struct Sample {
        let device: DeviceProfile
        let estimate: RuntimeEstimate
        let memory: ExtendedMemory.Assessment

        init(model: LocalModel, installed: Bool) {
            let profile = DeviceProfile()
            device = profile
            memory = model.memoryPlan(installed: installed, profile: profile)
            estimate = RuntimeTuning.load(model).estimate(model, snapshot: profile.snapshot)
        }

        var budget: Int64 { max(0, estimate.availableBytes - estimate.reserveBytes) }
        var remaining: Int64 { budget - estimate.totalBytes }
        var overheated: Bool { device.thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text(L10n.string("intelligence.compatibility.title", table: .intelligence))
                    .font(.face(.title3,.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: refresh) {
                    Image(icon: "arrow.clockwise")
                        .font(.face(.body,.medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("intelligence.compatibility.refresh", table: .intelligence))
            }
            if let sample {
                if !model.adapter, model.size > 0, model.issue == nil, !(installed && model.invalid) {
                    ExtendedMemoryLink()
                    if sample.memory.route != .native || (sample.estimate.fits && !sample.overheated) {
                        MemoryRouteSummary(plan: sample.memory, installed: installed && model.verified)
                    }
                    if sample.memory.route == .native {
                        verdict(for: sample)
                        allocation(sample)
                        Divider()
                        context(sample)
                    } else if sample.overheated || (!installed && sample.device.storage - 256_000_000 <= model.size) {
                        verdict(for: sample)
                    }
                    if let run = model.benchmarkHistory.first(where: { $0.machine == sample.device.hardware && $0.tokens > 0 }) {
                        Divider()
                        MemoryRunSummary(run: run)
                    }
                    Divider()
                } else {
                    verdict(for: sample)
                }
                resources(sample)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model, initial: true) { refresh() }
        .onChange(of: installed) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: ExtendedMemorySettings.changed)) { _ in refresh() }
        .onChange(of: scenePhase) { if scenePhase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: RuntimeTuning.changed)) { event in
            if event.object as? String == model.digest { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .memoryGovernorPressureDidChange)) { _ in
            refresh()
        }
    }

    private func refresh() {
        sample = Sample(model: model, installed: installed)
    }

    private func verdict(for sample: Sample) -> some View {
        let symbol: String
        let message: String
        if model.issue != nil || model.size <= 0 {
            symbol = "exclamationmark.triangle"
            message = L10n.string("intelligence.compatibility.unsupported", table: .intelligence)
        } else if installed && model.invalid {
            symbol = "exclamationmark.triangle"
            message = L10n.string("intelligence.compatibility.corrupt", table: .intelligence)
        } else if !installed && sample.device.storage - 256_000_000 <= model.size {
            // ModelTransfers requires the file size plus 256 MB of working space.
            symbol = "internaldrive"
            message = L10n.string("intelligence.compatibility.storage", table: .intelligence)
        } else if model.adapter {
            symbol = "eye"
            message = L10n.string("intelligence.compatibility.adapter", table: .intelligence)
        } else if sample.overheated {
            symbol = "thermometer.high"
            message = L10n.string("intelligence.compatibility.hot", table: .intelligence)
        } else if !sample.estimate.fits {
            symbol = "memorychip"
            message = L10n.string("intelligence.compatibility.limited", table: .intelligence)
        } else if sample.device.available <= 0 {
            symbol = "info.circle"
            message = L10n.string("intelligence.compatibility.unknown", table: .intelligence)
        } else {
            symbol = "checkmark.circle.fill"
            message = L10n.string("intelligence.compatibility.fits", table: .intelligence)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(icon: symbol)
                .foregroundStyle(symbol == "checkmark.circle.fill" ? Color.hubAccent : Color.primary)
                .accessibilityHidden(true)
            Text(message)
                .font(.face(.subheadline,.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func allocation(_ sample: Sample) -> some View {
        let estimate = sample.estimate
        let overhead = max(0, estimate.totalBytes - model.size - estimate.kvBytes)
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    demand(estimate).fixedSize()
                    Spacer(minLength: 0)
                    limit(sample, alignment: .trailing).fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    demand(estimate)
                    limit(sample, alignment: .leading)
                }
            }
            AllocationRuler(weights: model.size, cache: estimate.kvBytes,
                            total: estimate.totalBytes, budget: sample.budget)
                .frame(height: 44)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                metric(L10n.string("intelligence.compatibility.file", table: .intelligence),
                       bytes(model.size), swatch: .weights)
                metric(estimate.context > 0
                       ? L10n.string("intelligence.compatibility.kv", table: .intelligence)
                       : L10n.format("intelligence.compatibility.minimum_kv", table: .intelligence, 512.formatted()),
                       bytes(estimate.kvBytes), swatch: .cache)
                metric(L10n.string("intelligence.compatibility.runtime", table: .intelligence),
                       bytes(overhead), swatch: .overhead)
            }
            metric(sample.remaining < 0
                   ? L10n.string("intelligence.compatibility.shortfall", table: .intelligence)
                   : L10n.string("intelligence.compatibility.remaining", table: .intelligence),
                   bytes(abs(sample.remaining)), emphasized: true)
        }
    }

    private func demand(_ estimate: RuntimeEstimate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.string("intelligence.compatibility.estimate", table: .intelligence))
                .font(.caption).foregroundStyle(.secondary)
            Text(bytes(estimate.totalBytes))
                .font(.face(.title2,.semibold)).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func limit(_ sample: Sample, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(L10n.string("intelligence.compatibility.budget", table: .intelligence))
                .font(.caption).foregroundStyle(.secondary)
            Text(bytes(sample.budget))
                .font(.face(.title2,.medium)).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func context(_ sample: Sample) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("intelligence.compatibility.context", table: .intelligence))
                .font(.face(.subheadline,.semibold))
                .accessibilityAddTraits(.isHeader)
            metric(L10n.string("intelligence.compatibility.configured", table: .intelligence),
                   sample.estimate.context > 0 ? sample.estimate.context.formatted() : "—", emphasized: true)
            metric(L10n.string("intelligence.compatibility.maximum", table: .intelligence),
                   model.context.flatMap { $0 > 0 ? $0.formatted() : nil } ?? "—")
        }
    }

    private func resources(_ sample: Sample) -> some View {
        VStack(spacing: 8) {
            if model.adapter || sample.memory.route != .native {
                metric(L10n.string("intelligence.compatibility.file", table: .intelligence), bytes(model.size))
            }
            metric(L10n.string("intelligence.compatibility.ram", table: .intelligence), bytes(sample.device.physical))
            metric(L10n.string("intelligence.compatibility.available", table: .intelligence),
                   sample.device.available > 0 ? bytes(sample.device.available) : "—")
            if !model.adapter && sample.memory.route == .native {
                metric(L10n.string("intelligence.compatibility.reserve", table: .intelligence),
                       bytes(sample.estimate.reserveBytes))
            }
            metric(L10n.string("intelligence.compatibility.disk", table: .intelligence),
                   sample.device.storage > 0 ? bytes(sample.device.storage) : "—")
            if !installed && model.size > 0 && sample.device.storage >= model.size {
                metric(L10n.string("intelligence.compatibility.after", table: .intelligence),
                       bytes(sample.device.storage - model.size))
            }
        }
    }

    private func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file, spellsOutZero: false))
    }

    private func metric(_ label: String, _ value: String, swatch: AllocationRuler.Segment? = nil,
                        emphasized: Bool = false) -> some View {
        let key = HStack(spacing: 8) {
            if let swatch {
                AllocationRuler.sample(swatch).frame(width: 10, height: 10).accessibilityHidden(true)
            }
            Text(label).foregroundStyle(emphasized ? Color.primary : .secondary)
        }
        let number = Text(value).monospacedDigit().fontWeight(emphasized ? .semibold : .medium)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                key.fixedSize()
                Spacer(minLength: 0)
                number.fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                key
                number
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// A single linear scale. Both endpoints share the same byte denominator, so
/// excess demand stays visible past the budget marker even when it cannot fit.
private struct AllocationRuler: View {
    enum Segment { case weights, cache, overhead }
    let weights: Int64
    let cache: Int64
    let total: Int64
    let budget: Int64

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let scale = width / CGFloat(max(1, total, budget))
            let cap = min(width - 1, max(1, CGFloat(budget) * scale))
            let track = CGRect(x: 0, y: 10, width: width, height: 20)
            context.fill(Path(track), with: .color(.secondary.opacity(0.10)))
            var x: CGFloat = 0
            for (part, count) in [(Segment.weights, weights), (.cache, cache), (.overhead, max(0, total - weights - cache))] {
                let length = CGFloat(count) * scale
                Self.paint(part, in: CGRect(x: x, y: track.minY, width: length, height: track.height), context: context)
                x += length
            }
            for i in 0...40 {
                let x = CGFloat(i) / 40 * (width - 1)
                let tick = CGRect(x: x, y: 34, width: 1, height: i.isMultiple(of: 5) ? 8 : 4)
                context.fill(Path(tick), with: .color(.secondary.opacity(0.65)))
            }
            // The last tick already marks a full budget. Only an interior
            // limit needs a separate indicator, clipped to the track.
            if total > budget {
                let limit = CGRect(x: cap - 1, y: track.minY, width: 2, height: track.height)
                context.fill(Path(limit.intersection(track)), with: .color(.orange))
            }
        }
        .flipsForRightToLeftLayoutDirection(true)
    }

    static func sample(_ part: Segment) -> some View {
        Canvas { context, size in
            paint(part, in: CGRect(origin: .zero, size: size), context: context)
        }
    }

    private static func paint(_ part: Segment, in rect: CGRect, context: GraphicsContext) {
        guard rect.width > 0 else { return }
        var layer = context
        switch part {
        case .weights:
            layer.fill(Path(rect), with: .color(.primary))
        case .cache:
            layer.fill(Path(rect), with: .color(.hubAccent))
        case .overhead:
            layer.clip(to: Path(rect))
            var lines = Path()
            for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: 4) {
                lines.move(to: CGPoint(x: x, y: rect.maxY))
                lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            }
            layer.stroke(lines, with: .color(.secondary), lineWidth: 1.5)
        }
    }
}

/// The native allocation ruler assumes resident weights. Never put a streamed
/// file's full length on that RAM axis or present a remote prediction as proof.
struct MemoryRouteSummary: View {
    let plan: ExtendedMemory.Assessment
    let installed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch plan.route {
            case .native:
                Label(memoryLabel("native"), icon: "memorychip")
            case .unsupported:
                Label(memoryLabel("unsupported"), icon: "exclamationmark.triangle")
            case .assisted:
                Label(memoryLabel(installed ? "assisted" : "candidate"), icon: "internaldrive")
                if installed && plan.context > 0 {
                    LabeledContent(L10n.string("intelligence.compatibility.estimate", table: .intelligence),
                                   value: DeviceProfile.size(plan.ramBytes))
                    LabeledContent(memoryLabel("estimate"), value: DeviceProfile.size(plan.diskBytes))
                    LabeledContent(L10n.string("intelligence.compatibility.context", table: .intelligence),
                                   value: L10n.number(plan.context))
                } else {
                    LabeledContent(L10n.string("intelligence.compatibility.budget", table: .intelligence),
                                   value: DeviceProfile.size(plan.ramBytes))
                }
                Text(memoryLabel("slower")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .font(.face(.subheadline,.medium)).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("models.memory.route")
    }
}

/// Historical measurements, independent of the configuration now being edited.
struct MemoryRunSummary: View {
    let run: LocalRun

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.date(run.date, timeStyle: .standard))
                .font(.caption).foregroundStyle(.secondary)
            if let speed = run.speed, speed.isFinite, speed > 0 {
                let rate = speed.formatted(.number.precision(.fractionLength(1)).locale(AppLocalePreferences.shared.formattingLocale))
                LabeledContent(L10n.string("common.lab.generation", table: .common),
                               value: rate + " " + L10n.string("common.lab.rate", table: .common))
            }
            if run.seconds.isFinite, run.seconds > 0 {
                LabeledContent(L10n.string("common.lab.first", table: .common),
                               value: L10n.measurement(run.seconds, unit: UnitDuration.seconds, style: .narrow))
            }
            if let peak = run.peakBytes, peak > 0 {
                LabeledContent(L10n.string("common.lab.peak", table: .common), value: DeviceProfile.size(peak))
            }
            if let metrics = run.storageMetrics {
                Text(memoryLabel(metrics.route.rawValue)).foregroundStyle(.secondary)
                LabeledContent(memoryLabel("read"), value: DeviceProfile.size(metrics.readBytes))
                LabeledContent(memoryLabel("write"), value: DeviceProfile.size(metrics.writtenBytes))
                if metrics.activeDiskBytes > 0 {
                    LabeledContent(memoryLabel("diskUsage"), value: DeviceProfile.size(metrics.activeDiskBytes))
                }
                if metrics.readSeconds > 0 && metrics.readSeconds.isFinite {
                    LabeledContent(memoryLabel("readTime"),
                                   value: L10n.measurement(metrics.readSeconds * 1000, unit: UnitDuration.milliseconds, style: .narrow))
                }
            }
        }
        .font(.subheadline).monospacedDigit()
    }
}
