import Charts
import SwiftUI

/// One model digest per lab. All measurements belong to completed runs, never to the live draft.
struct StudioLab: View {
    let model: LocalModel
    let running: Bool
    let sample: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chosen: Date?
    @State private var reference: Date?
    @State private var metric = Metric.generation

    private enum Metric: String, CaseIterable {
        case generation, prefill, first, elapsed, peak, context

        var title: String { L10n.string("common.lab." + rawValue, table: .common) }

        func value(_ run: LocalRun) -> Double? {
            switch self {
            case .generation: return run.speed
            case .prefill: return run.prefillSpeed
            case .first: return run.seconds
            case .elapsed: return run.elapsed
            case .peak: return run.peakBytes.map { Double($0) / 1_048_576 }
            case .context:
                guard let prompt = run.promptTokens, run.context > 0 else { return nil }
                return (Double(prompt) + Double(run.tokens)) / Double(run.context)
            }
        }

        func format(_ value: Double) -> String {
            switch self {
            case .generation, .prefill:
                return StudioLab.decimal(value) + " " + L10n.string("common.lab.rate", table: .common)
            case .first, .elapsed:
                return L10n.measurement(value < 1 ? value * 1000 : value,
                    unit: value < 1 ? UnitDuration.milliseconds : .seconds, style: .narrow)
            case .peak: return StudioLab.decimal(value) + " MiB"
            case .context: return value.formatted(.percent.precision(.fractionLength(0...2))
                .locale(AppLocalePreferences.shared.formattingLocale))
            }
        }

        func display(_ run: LocalRun) -> String {
            guard let number = value(run), number.isFinite else { return "—" }
            return format(number)
        }
    }

    nonisolated private static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).locale(AppLocalePreferences.shared.formattingLocale))
    }

    var body: some View {
        let runs = model.benchmarkHistory
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: L10n.string("common.lab.title", table: .common))
                .font(.face(.title,.semibold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
            if running {
                output
            }
            if let latest = runs.first {
                let selected = runs.first(where: { $0.date == chosen }) ?? latest
                let others = runs.filter { $0.date != selected.date }
                let baseline = others.first(where: { $0.date == reference }) ?? others.first
                runSelectors(runs, selected, others, baseline)
                history(runs, selected, baseline)
                measurements(selected, baseline)
                settings(selected, baseline)
            } else if !running {
                Text(verbatim: L10n.string("common.lab.empty", table: .common))
                    .font(.body).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: runs.first?.date) { _, _ in
            chosen = nil
            reference = nil
        }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: L10n.string(sample.isEmpty ? "common.local.testing" : "Model output", table: .common))
                .font(.face(.subheadline,.semibold))
            if !sample.isEmpty {
                Text(verbatim: sample)
                    .font(.body).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
        }
    }

    private func runSelectors(_ runs: [LocalRun], _ primary: LocalRun, _ others: [LocalRun], _ other: LocalRun?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            selector("A", runs, primary) { chosen = $0 }
            if let other {
                selector("B", others, other) { reference = $0 }
            }
        }
    }

    private func selector(_ letter: String, _ runs: [LocalRun], _ run: LocalRun, select: @escaping (Date) -> Void) -> some View {
            HStack(spacing: 12) {
                Text(verbatim: letter).font(.face(.headline,design:.monospaced)).foregroundStyle(letter == "A" ? Color.hubAccent : .primary)
                Text(verbatim: L10n.date(run.date, timeStyle: .standard)).font(.subheadline.monospacedDigit())
                Spacer()
                if runs.count > 1 { ChoiceMark(count: runs.count, at: runs.firstIndex { $0.date == run.date }) }
            }
            .frame(minHeight: 44)
            .unfolds(letter, selection: Binding(get: { run.date }, set: select)) {
                ForEach(runs, id: \.date) { Text(verbatim: L10n.date($0.date, timeStyle: .standard)).tag($0.date) }
            }
        .disabled(runs.count == 1)
        .accessibilityIdentifier("studio.lab.run." + letter)
    }

    private struct Point: Identifiable {
        let id: Int
        let date: Date
        let value: Double
        let segment: Int
    }

    private func points(_ runs: [LocalRun]) -> [Point] {
        var segment = 0
        return runs.reversed().enumerated().compactMap { index, run in
            guard let number = metric.value(run), number.isFinite else {
                segment += 1
                return nil
            }
            return Point(id: index + 1, date: run.date, value: number, segment: segment)
        }
    }

    private func history(_ runs: [LocalRun], _ primary: LocalRun, _ other: LocalRun?) -> some View {
        let data = points(runs)
        return VStack(alignment: .leading, spacing: 8) {
            Choice(L10n.string("History", table: .common), selection: $metric) {
                ForEach(Metric.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            .accessibilityIdentifier("studio.lab.metric")
            Text(verbatim: metric.display(primary))
                .font(.face(.largeTitle,.semibold)).monospacedDigit().tracking(-0.8)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: primary.date)
            if data.count > 1 {
                Chart(data) { point in
                    let x = PlottableValue.value(L10n.string("History", table: .common), point.id)
                    let y = PlottableValue.value(metric.title, point.value)
                    LineMark(x: x, y: y, series: .value("segment", point.segment))
                        .lineStyle(.init(lineWidth: 1.5))
                        .foregroundStyle(Color.hubAccent)
                        .accessibilityHidden(true)
                    PointMark(x: x, y: y)
                        .symbolSize(point.date == primary.date || point.date == other?.date ? 78 : 16)
                        .foregroundStyle(point.date == other?.date ? Color.primary : .hubAccent)
                        .accessibilityLabel(Text(verbatim: L10n.date(point.date, timeStyle: .standard)))
                        .accessibilityValue(Text(verbatim: metric.format(point.value)))
                }
                .chartXScale(domain: 1...runs.count, range: .plotDimension(startPadding: 8, endPadding: 8))
                .chartXAxis {
                    AxisMarks(values: [1, runs.count]) {
                        AxisTick()
                        AxisValueLabel()
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { tick in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        if let number = tick.as(Double.self) {
                            AxisValueLabel {
                                Text(verbatim: axisLabel(number))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: typeSize.isAccessibilitySize ? 226 : 156)
                .accessibilityLabel(Text(verbatim: metric.title))
            }
        }
    }

    private func axisLabel(_ number: Double) -> String {
        switch metric {
        case .context, .first, .elapsed: return metric.format(number)
        default: return Self.decimal(number)
        }
    }

    private func measurements(_ run: LocalRun, _ other: LocalRun?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            section(L10n.string(other == nil ? "History" : "Compare", table: .common), comparing: other != nil)
            ForEach(Metric.allCases, id: \.self) { item in
                row(item.title, run, other) { item.display($0) }
            }
            if run.storageMetrics != nil || other?.storageMetrics != nil {
                row(memoryLabel("title"), run, other) { $0.storageMetrics.map { memoryLabel($0.route.rawValue) } ?? "—" }
                row(memoryLabel("read"), run, other) { $0.storageMetrics.map { DeviceProfile.size($0.readBytes) } ?? "—" }
                row(memoryLabel("write"), run, other) { $0.storageMetrics.map { DeviceProfile.size($0.writtenBytes) } ?? "—" }
                row(memoryLabel("readTime"), run, other) {
                    guard let seconds = $0.storageMetrics?.readSeconds, seconds.isFinite, seconds > 0 else { return "—" }
                    return L10n.measurement(seconds * 1000, unit: UnitDuration.milliseconds, style: .narrow)
                }
                row(memoryLabel("diskUsage"), run, other) { $0.storageMetrics.map { DeviceProfile.size($0.activeDiskBytes) } ?? "—" }
                row(memoryLabel("hitRate"), run, other) { $0.storageMetrics?.hitRate.map(L10n.percent) ?? "—" }
                row(memoryLabel("tokens"), run, other) { $0.storageMetrics.map { L10n.number($0.prefixTokens) } ?? "—" }
            }
            row(L10n.string("common.lab.thermal", table: .common), run, other) { item in
                let end = thermal(item.thermal)
                guard let start = item.thermalStart, start != item.thermal else { return end }
                return thermal(start) + (direction == .rightToLeft ? " ← " : " → ") + end
            }
            row(L10n.string("common.lab.battery", table: .common), run, other) { item in
                item.batteryDelta.map { L10n.percent(Double($0)) } ?? "—"
            }
            Text(verbatim: L10n.string("common.lab.energy", table: .common))
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 12)
        }
    }

    private func thermal(_ state: String) -> String {
        switch state {
        case "Nominal": return L10n.string("Normal", table: .common)
        case "Fair": return L10n.string("common.lab.fair", table: .common)
        case "Serious": return L10n.string("common.lab.serious", table: .common)
        case "Critical": return L10n.string("common.lab.critical", table: .common)
        default: return "—"
        }
    }

    private func settings(_ run: LocalRun, _ other: LocalRun?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            section(L10n.string("common.lab.config", table: .common), comparing: other != nil)
            row(L10n.string("This device", table: .common), run, other) { $0.machine ?? "—" }
            row(L10n.string("settings.studio_tuning.strategy", table: .settings), run, other) { item in
                item.tuning.map { L10n.string("settings.studio_tuning." + $0.strategy.rawValue, table: .settings) } ?? "—"
            }
            row(L10n.string("common.lab.gpu", table: .common), run, other) { item in
                let layers = item.tuning.map { " · " + L10n.number($0.gpuLayers) } ?? ""
                return (item.engine ?? "—") + layers
            }
            row(L10n.string("Model context", table: .common), run, other) { L10n.number($0.context) }
            row(L10n.string("common.lab.tokens", table: .common), run, other) { item in
                (item.promptTokens.map(L10n.number) ?? "—") + " / " + L10n.number(item.tokens)
            }
            row(L10n.string("common.lab.threads", table: .common), run, other) { item in
                item.tuning.map { L10n.number($0.threads) + " / " + L10n.number($0.batch) } ?? "—"
            }
            if run.storageMetrics?.route != .assisted || (other != nil && other?.storageMetrics?.route != .assisted) {
                row(L10n.string("settings.studio_tuning.keys", table: .settings), run, other) { item in
                    guard item.storageMetrics?.route != .assisted else { return "—" }
                    return item.tuning.map { L10n.string($0.quantizeKeys ? "On" : "Off", table: .common) } ?? "—"
                }
            }
            if run.tuning != nil || other?.tuning != nil {
                sampling(run, other)
            }
        }
    }

    private func sampling(_ run: LocalRun, _ other: LocalRun?) -> some View {
        DisclosureGroup(L10n.string("settings.studio_tuning.sampling", table: .settings)) {
            row(L10n.string("common.lab.temperature", table: .common), run, other) { item in
                item.tuning.map { Self.decimal($0.temperature) + " / " + Self.decimal($0.topP) } ?? "—"
            }
            row(L10n.string("settings.studio_tuning.topK", table: .settings), run, other) { item in
                item.tuning.map { L10n.number($0.topK) } ?? "—"
            }
            row(L10n.string("settings.studio_tuning.minP", table: .settings), run, other) { item in
                item.tuning.map { Self.decimal($0.minP) } ?? "—"
            }
            row(L10n.string("settings.studio_tuning.repetition", table: .settings), run, other) { item in
                item.tuning.map { Self.decimal($0.repetition) } ?? "—"
            }
            row(L10n.string("settings.studio_tuning.output", table: .settings), run, other) { item in
                item.tuning.map { L10n.number($0.maxOutput) } ?? "—"
            }
            row(L10n.string("settings.studio_tuning.seed", table: .settings), run, other) { item in
                guard let tuning = item.tuning, tuning.seed >= 0, tuning.temperature > 0 else { return "—" }
                return String(tuning.seed)
            }
        }
        .padding(.vertical, 12)
    }

    private func section(_ heading: String, comparing: Bool) -> some View {
        HStack {
            Text(verbatim: heading).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            if comparing {
                Text(verbatim: "A").foregroundStyle(Color.hubAccent).frame(minWidth: 74)
                Text(verbatim: "B").frame(minWidth: 74)
            }
        }
        .font(.face(.headline,design:.monospaced))
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().frame(height: 1) }
    }

    private func row(_ title: String, _ a: LocalRun, _ b: LocalRun?, value: (LocalRun) -> String) -> some View {
        let left = value(a)
        let right = b.map(value)
        let caption = Text(verbatim: title).font(.subheadline).foregroundStyle(.secondary)
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    caption.fixedSize()
                    Spacer(minLength: 6)
                    Text(verbatim: left).frame(minWidth: 74)
                    if let right { Text(verbatim: right).frame(minWidth: 74) }
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    caption
                    Text(verbatim: (right == nil ? "" : "A  ") + left)
                    if let right { Text(verbatim: "B  " + right) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.face(.subheadline,.medium)).monospacedDigit()
            .padding(.vertical, 11)
            Divider()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: right.map { "A  " + left + ", B  " + $0 } ?? left))
    }
}
