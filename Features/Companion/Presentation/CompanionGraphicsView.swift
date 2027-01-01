import SwiftUI
import UIKit

enum CompanionStrings {
    static func value(_ key: String) -> String {
        #if COMPANION_STANDALONE
        Bundle.main.localizedString(forKey: key, value: nil, table: "Companion")
        #else
        L10n.string(key, table: .companion)
        #endif
    }
}

private func label(_ key: String) -> String {
    CompanionStrings.value("companion.graphics." + key)
}

private func milliseconds(_ number: Double) -> String {
    Measurement(value: number, unit: UnitDuration.milliseconds)
        .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
}

private func percent(_ number: Double) -> String {
    number.formatted(.percent.precision(.fractionLength(0)))
}

/// Rendered separately so telemetry updates don't invalidate the conversation dock.
struct CompanionStageMeter: View {
    @ObservedObject var store: CompanionGraphicsStore

    var body: some View {
        if store.showStats && store.metrics.fps > 0 {
            HStack(spacing: 8) {
                Text("\(store.metrics.fps.formatted(.number.precision(.fractionLength(0)))) FPS")
                Text(milliseconds(store.metrics.frameMS))
                if let load = store.metrics.gpuLoad {
                    Text("GPU ≈\(percent(load))")
                }
            }
            .font(.face(.caption2,.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 52)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("companion.graphics.meter")
        }
    }
}

/// The stage stays mounted behind this inspector. All controls set the live store.
/// Only explicit gestures produce haptics, never the adaptive quality loop.
struct CompanionGraphicsView: View {
    @ObservedObject var store: CompanionGraphicsStore
    let listening: Bool
    let close: () -> Void
    @State private var showingMetrics = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(label("title")).font(.headline).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(icon: "xmark").font(.face(.body,.semibold)).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label("done"))
                .accessibilityIdentifier("companion.graphics.close")
            }
            .padding(.leading, 22).padding(.trailing, 6).padding(.top, 5)
            Form {
                general
                performance
                imageQuality
                lighting
                character
            }
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 6, for: .scrollContent)
            .listSectionSpacing(.compact)
            .tint(.mint)
        }
        .glassEffect(.regular.tint(.black.opacity(0.32)), in: .rect(cornerRadius: 32))
        .accessibilityAction(.escape, close)
        .accessibilityAddTraits(.isModal)
        .onAppear { feedback(.open) }
    }

    private var general: some View {
        Section {
            Choice(label("scene"), selection: live($store.scene, .scene), named: true) {
                ForEach(CompanionScene.allCases, id: \.self) { scene in
                    switch scene {
                    case .library: Label(label("library"), icon: "books.vertical").tag(scene)
                    case .conservatory: Label(label("conservatory"), icon: "leaf").tag(scene)
                    case .loft: Label(label("loft"), icon: "building.2").tag(scene)
                    }
                }
            }
            .accessibilityIdentifier("companion.graphics.scene")
            Choice(label("quality"), selection: live($store.mode, .preset), named: true) {
                ForEach(CompanionQuality.allCases, id: \.self) { mode in
                    Text(label(mode.rawValue)).tag(mode)
                }
            }
            .accessibilityIdentifier("companion.graphics.mode")
            DisclosureGroup(isExpanded: $showingMetrics) {
                Toggle(label("hud"), isOn: live($store.showStats))
                telemetry
            } label: {
                LabeledContent(label("stats")) {
                    if store.metrics.fps > 0 {
                        Text("\(store.metrics.fps.formatted(.number.precision(.fractionLength(0)))) FPS")
                            .monospacedDigit()
                    }
                }
            }
            .accessibilityIdentifier("companion.graphics.stats")
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(label("recommended"), value: label(store.recommendation.rawValue))
                    .font(.face(.footnote,.semibold))
                Text(label("qualityHelp"))
            }
        }
    }

    @ViewBuilder private var telemetry: some View {
        let m = store.metrics
        if m.width > 0 && m.height > 0 {
            LabeledContent(label("actual")) {
                Text(verbatim: "\(m.width) × \(m.height)").monospacedDigit()
            }
        }
        if m.frameMS > 0 {
            LabeledContent(label("time"), value: milliseconds(m.frameMS))
        }
        if let time = m.gpuMS {
            LabeledContent(label("gpuTime"), value: milliseconds(time))
        }
        if let load = m.gpuLoad {
            LabeledContent(label("gpu"), value: percent(load))
        }
        if let memory = m.memoryMB {
            LabeledContent(label("memory"), value: bytes(memory))
        }
        if let available = m.availableMB {
            LabeledContent(label("available"), value: bytes(available))
        }
        if store.supportsRays && store.options.rayTracing {
            LabeledContent(label("rays"), value: label(m.effective.rayTracing ? "on" : "off"))
        }
        Text(label("statsHelp")).font(.footnote).foregroundStyle(.secondary)
    }

    private func bytes(_ megabytes: Int) -> String {
        (Int64(megabytes) * 1_048_576).formatted(.byteCount(style: .memory, allowedUnits: [.mb, .gb]))
    }

    private var performance: some View {
        Section {
            choice("fps", \.fps, [24,30,60,120].filter { $0 <= store.maxFPS }) { "\($0) FPS" }
            Toggle(label("dynamic"), isOn: live($store.dynamicResolution))
                .accessibilityIdentifier("companion.graphics.dynamic")
            Toggle(label("adaptive"), isOn: live($store.adaptiveQuality))
                .accessibilityIdentifier("companion.graphics.adaptive")
        } header: {
            Text(label("performance"))
        } footer: {
            Text(label("performanceHelp"))
        }
    }

    private var imageQuality: some View {
        Section {
            choice("resolution", \.resolution, [0,720,1080,1440]) {
                $0 == 0 ? label("native") : "\($0) px"
            }
            VStack(alignment: .leading, spacing: 0) {
                LabeledContent(label("scale"), value: percent(store.options.scale)).monospacedDigit()
                Slider(value: edit(\.scale, .tick), in: 0.5...1.25, step: 0.05)
                    .accessibilityLabel(label("scale"))
                    .accessibilityValue(percent(store.options.scale))
                    .accessibilityIdentifier("companion.graphics.scale")
            }
            Toggle(label("fxaa"), isOn: edit(\.antialiasing))
                .accessibilityIdentifier("companion.graphics.fxaa")
            choice("textures", \.textures, [1,2,3], level)
            choice("anisotropy", \.anisotropy, [1,2,4,8,16]) { "\($0)×" }
        } header: {
            Text(label("image"))
        } footer: {
            Text(label("imageHelp"))
        }
    }

    private var lighting: some View {
        Section {
            choice("shadows", \.shadows, [512,1024,1536,2048,3072]) { "\($0) px" }
            choice("gi", \.gi, [0,1,2,3], level)
            choice("ao", \.ao, [0,1,2,3], level)
            choice("volumetrics", \.volumetrics, [0,1,2,3], level)
            choice("reflections", \.reflections, [0,1,2,3], level)
            choice("dof", \.dof, [0,1,2,3], level)
            if store.supportsRays {
                Toggle(label("rays"), isOn: edit(\.rayTracing))
                    .accessibilityIdentifier("companion.graphics.rays")
            }
        } header: {
            Text(label("light"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(label("lightHelp"))
                Text(label(store.supportsRays ? "raysHelp" : "noRays"))
            }
        }
    }

    private var character: some View {
        Section {
            choice("hair", \.hair, [1,2,3], level)
            choice("skin", \.skin, [0,1,2,3], level)
        } header: {
            Text(label("character"))
        } footer: {
            Text(label("characterHelp"))
        }
    }

    private func level(_ value: Int) -> String {
        switch value {
        case 1: label("low")
        case 2: label("medium")
        case 3: label("high")
        default: label("off")
        }
    }

    private func choice(_ key: String, _ path: WritableKeyPath<CompanionOptions, Int>,
                        _ values: [Int], _ display: @escaping (Int) -> String) -> some View {
        let m = store.metrics
        let actual = m.effective[keyPath: path]
        return VStack(alignment: .leading, spacing: 2) {
            Choice(label(key), selection: edit(path), named: true) {
                ForEach(values, id: \.self) { value in Text(display(value)).tag(value) }
            }
            .accessibilityIdentifier("companion.graphics." + key)
            if m.reduced && actual != store.options[keyPath: path] {
                LabeledContent(label("active"), value: display(actual))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func edit<Value: Equatable>(_ path: WritableKeyPath<CompanionOptions, Value>,
                                        _ touch: Touch = .change) -> Binding<Value> {
        live(Binding(get: { store.options[keyPath: path] }, set: { store.edit(path, $0) }), touch)
    }

    private func live<Value: Equatable>(_ binding: Binding<Value>, _ touch: Touch = .change) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: { newValue in
            guard binding.wrappedValue != newValue else { return }
            binding.wrappedValue = newValue
            feedback(touch)
        })
    }

    private enum Touch { case open, scene, preset, change, tick }
    private func feedback(_ touch: Touch) {
        guard !listening else { return }
        #if COMPANION_STANDALONE
        if touch == .tick { UISelectionFeedbackGenerator().selectionChanged() }
        else { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: touch == .scene ? 0.78 : 0.48) }
        #else
        switch touch {
        case .open: TouchFeedback.shared.play(.expand)
        case .scene: TouchFeedback.shared.play(.placeSelected, distance: 80)
        case .preset: TouchFeedback.shared.play(.traitSnap, distance: 60)
        case .change: TouchFeedback.shared.play(.detent, distance: 30)
        case .tick: TouchFeedback.shared.play(.traitTick, distance: 8)
        }
        #endif
    }
}
