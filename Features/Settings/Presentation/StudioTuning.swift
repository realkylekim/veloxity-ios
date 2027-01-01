import SwiftUI
import CoreHaptics

func tuningLabel(_ key: String) -> String {
    L10n.string("settings.studio_tuning." + key, table: .settings)
}

struct StudioTuning: View {
    let model: LocalModel
    @State private var tuning: RuntimeTuning
    @State private var saved: RuntimeTuning
    @State private var editing = false
    @State private var labOpen = false
    @State private var snapshot = MemoryGovernor.shared.snapshot()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size

    init(model: LocalModel) {
        self.model = model
        let initial = RuntimeTuning.load(model)
        _tuning = State(initialValue: initial)
        _saved = State(initialValue: initial)
    }

    private func save() {
        guard tuning != saved else { return }
        tuning.save(model)
        saved = tuning
    }

    private func binding<T: Equatable>(_ key: WritableKeyPath<RuntimeTuning,T>) -> Binding<T> {
        Binding(get: { tuning[keyPath:key] }, set: { value in
            guard tuning[keyPath:key] != value else { return }
            tuning.strategy = .custom
            tuning[keyPath:key] = value
        })
    }

    private var strategy: Binding<RuntimeTuning.Strategy> {
        Binding(get: { tuning.strategy }, set: { value in
            guard tuning.strategy != value else { return }
            if value == .custom { tuning.strategy = value }
            else { tuning = .preset(value) }
            TouchFeedback.shared.play(.traitSnap)
        })
    }

    private func heading(_ key: String) -> some View {
        Text(tuningLabel(key))
            .font(.face(.title3,.semibold))
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 8)
    }

    var body: some View {
        let plan = tuning.estimate(model, snapshot: snapshot)
        VStack(alignment: .leading, spacing: 20) {
            Text(tuningLabel("title"))
                .font(.face(.title3,.semibold))
                .accessibilityAddTraits(.isHeader)
            if !model.adapter && LocalModel.installed.contains(where: { $0.digest == model.digest }) {
                Button {
                    save()
                    TouchFeedback.shared.play(.expand)
                    labOpen = true
                } label: {
                    Label(L10n.string("intelligence.lab.title", table: .intelligence), icon: "flask")
                        .frame(minHeight: 30)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("studio.tuning.lab")
                .sheet(isPresented: $labOpen, onDismiss: {
                    saved = RuntimeTuning.load(model)
                    tuning = saved
                    snapshot = MemoryGovernor.shared.snapshot()
                }) { TuningLab(model: model) }
            }
            LabeledContent(tuningLabel("strategy")) {
                Choice(tuningLabel("strategy"), selection: strategy) {
                    ForEach(RuntimeTuning.Strategy.allCases, id: \.self) { item in
                        Text(tuningLabel(item.rawValue)).tag(item)
                    }
                }
                .accessibilityIdentifier("studio.strategy")
                .frame(minHeight: 44)
            }
            if model.verified {
                InferenceSettingsLink(model:model)
                Toggle(L10n.string("inference.lookup",table:.settings),isOn:Binding(
                    get: { tuning.lookupEnabled == true },
                    set: { binding(\.lookupEnabled).wrappedValue = $0 }
                ))
                Picker(L10n.string("inference.sampling",table:.settings),selection:binding(\.backendSampling)) {
                    Text(L10n.string("Automatic",table:.common)).tag(Optional<Bool>.none)
                    Text(L10n.string("On",table:.common)).tag(Optional(true))
                    Text(L10n.string("Off",table:.common)).tag(Optional(false))
                }
            }
            ExtendedMemoryLink()
            let installed = LocalModel.installed.contains { $0.digest == model.digest }
            let memory = model.memoryPlan(installed: installed, profile: DeviceProfile(snapshot: snapshot), context: tuning.context)
            let layered = memory.route == .assisted
            if memory.route == .native {
                compatibility(plan)
            } else {
                MemoryRouteSummary(plan: memory, installed: installed && model.verified)
            }
            Divider()
            heading("compute")
            integer("context", \.context, 1...32, unit: 512,
                    effective: layered ? (memory.context > 0 ? memory.context : nil) : plan.context)
            if !layered {
                integer("gpu", \.gpuLayers, 0...128, effective: plan.gpuLayers)
                integer("threads", \.threads, 1...max(1, ProcessInfo.processInfo.activeProcessorCount), effective: plan.threads)
            }
            StudioDial(label: tuningLabel("batch"), key: "batch", value: binding(\.batch),
                       points: [32,64,128,256,512], effective: layered ? min(tuning.batch, 64) : plan.batch, editing: $editing)
            if !layered {
                Picker("n_ubatch",selection:binding(\.microbatch)) {
                    Text(L10n.string("Automatic",table:.common)).tag(Optional<Int>.none)
                    ForEach([32,64,128,256,512].filter { $0 <= tuning.batch },id:\.self) { size in
                        Text(String(size)).tag(Optional(size))
                    }
                }
            }
            if layered {
                LabeledContent(memoryLabel("precision"), value: ExtendedMemorySettings.current.precision.rawValue.uppercased())
            } else {
                Toggle(tuningLabel("keys"), isOn: Binding(
                    get: { plan.quantizeKeys },
                    set: { binding(\.quantizeKeys).wrappedValue = $0 }
                ))
                .disabled(!RuntimeTuning.supportsQuantizedKeys(model))
                .accessibilityIdentifier("studio.keys")
            }
            Divider()
            heading("sampling")
            decimal("temperature", \.temperature, 0...200)
            decimal("topP", \.topP, 1...100)
            decimal("minP", \.minP, 0...100)
            integer("topK", \.topK, 1...200)
            decimal("repetition", \.repetition, 100...200)
            integer("output", \.maxOutput, 1...256, unit: 32, effective: layered ? nil : plan.maxOutput)
            seed
            Divider()
            Button(tuningLabel("reset"), icon: "arrow.counterclockwise") {
                tuning = .preset(.automatic)
                TouchFeedback.shared.play(.confirm)
            }
            .disabled(tuning == .preset(.automatic))
            .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: tuning) { _,_ in if !editing { save() } }
        .onChange(of: editing) { _, active in
            if active { snapshot = MemoryGovernor.shared.snapshot() }
            else { save() }
        }
        .onDisappear { save() }
        .onChange(of: model.digest) { _,_ in
            saved = RuntimeTuning.load(model)
            tuning = saved
            snapshot = MemoryGovernor.shared.snapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: ExtendedMemorySettings.changed)) { _ in
            snapshot = MemoryGovernor.shared.snapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: .memoryGovernorPressureDidChange)) { _ in
            snapshot = MemoryGovernor.shared.snapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            snapshot = MemoryGovernor.shared.snapshot()
        }
    }

    private var seed: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(tuningLabel("random"), isOn: Binding(
                get: { tuning.seed < 0 },
                set: { binding(\.seed).wrappedValue = $0 ? -1 : 42 }
            ))
            if tuning.seed >= 0 {
                LabeledContent(tuningLabel("seed")) {
                    TextField(tuningLabel("seed"), value: Binding(
                        get: { tuning.seed },
                        set: { binding(\.seed).wrappedValue = min(Int(Int32.max), max(0, $0)) }
                    ), format: .number.grouping(.never))
                    .monospacedDigit()
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("studio.seed")
                    .frame(minHeight: 44)
                }
            }
        }
    }

    private func compatibility(_ plan: RuntimeEstimate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tuningLabel(plan.fits ? "fits" : "limited"),
                  icon: plan.fits ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(plan.fits ? Color.primary : Color.orange)
            Text(tuningLabel("memory")).font(.caption).foregroundStyle(.secondary)
            Text(DeviceProfile.size(plan.totalBytes))
                .font(.face(.largeTitle,.medium).monospacedDigit())
                .contentTransition(reduceMotion ? .identity : .numericText())
            ProgressView(value: min(1, Double(plan.totalBytes) / Double(max(1, plan.availableBytes - plan.reserveBytes))))
                .tint(plan.fits ? Color.hubAccent : Color.orange)
                .accessibilityLabel(tuningLabel("memory"))
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
            layout {
                metric("available", DeviceProfile.size(plan.availableBytes))
                metric("cache", DeviceProfile.size(plan.kvBytes))
                metric("reserve", DeviceProfile.size(plan.reserveBytes))
            }
        }
    }

    private func metric(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tuningLabel(key)).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit().font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func integer(_ key: String, _ path: WritableKeyPath<RuntimeTuning,Int>,
                         _ range: ClosedRange<Int>, unit: Int = 1, effective: Int? = nil) -> some View {
        StudioDial(label: tuningLabel(key), key: key, value: binding(path),
                   points: range.map { $0 * unit }, effective: effective, editing: $editing)
    }

    private func decimal(_ key: String, _ path: WritableKeyPath<RuntimeTuning,Double>,
                         _ range: ClosedRange<Int>) -> some View {
        StudioDial(label: tuningLabel(key), key: key, value: binding(path),
                   points: range.map { Double($0) / 100 }, editing: $editing)
    }
}

/// The system Slider owns touch tracking, glass rendering and directionality.
/// The inverse curve keeps the ruler and thumb registered after a preset change.
private struct StudioDial<Value: Comparable>: View {
    let label: String
    let key: String
    @Binding var value: Value
    let points: [Value]
    var effective: Value?
    @Binding var editing: Bool
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var size
    @State private var magnet: Int?
    @State private var lastTick = 0.0

    private var last: Int { points.count - 1 }
    private var index: Int { points.firstIndex(where: { $0 >= value }) ?? last }
    private var anchors: [Int] {
        (0...4).map { Int((Double(last * $0) / 4).rounded()) }
    }
    private func position(_ i: Int) -> Double {
        pow(Double(i) / Double(max(1,last)), 1 / 1.55)
    }
    private func display(_ v: Value) -> String {
        if let number = v as? Double { return number.formatted(.number.precision(.fractionLength(2))) }
        if let n = v as? Int {
            if key == "gpu" && n == 128 { return tuningLabel("all") }
            return n.formatted()
        }
        return String(describing: v)
    }
    private var readout: String {
        if let effective, effective != value {
            return display(value) + " · " + tuningLabel("effective") + " " + display(effective)
        }
        return display(value)
    }
    private func adjust(_ next: Int, snap: Bool) {
        guard points.indices.contains(next), value != points[next] else { return }
        value = points[next]
        let now = CACurrentMediaTime()
        let speed = min(1, 0.018 / max(0.001,now-lastTick))
        lastTick = now
        let level = Float(position(next))
        let strength: Float = snap ? 0.48 : 0.14 + Float(speed)*0.08
        TouchFeedback.shared.playDynamicPattern(priority: snap ? 2 : 1, minimumInterval: snap ? 0.012 : 0.032) {
            let tick = CHHapticEvent(eventType: .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: strength),
                .init(parameterID: .hapticSharpness, value: 0.36 + level*0.5)
            ], relativeTime: 0)
            var events = [tick]
            if snap {
                events.append(CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: 0.21),
                    .init(parameterID: .hapticSharpness, value: 0.24)
                ], relativeTime: 0.026))
            }
            return try CHHapticPattern(events: events, parameters: [])
        }
    }
    private var fraction: Binding<Double> {
        Binding(get: { position(index) }, set: { raw in
            if let magnet, abs(raw-position(magnet)) < 0.019 { return }
            magnet = anchors.first { abs(raw-position($0)) < 0.011 }
            let nearest = Int((pow(raw, 1.55) * Double(last)).rounded())
            adjust(magnet ?? nearest, snap: magnet != nil || anchors.contains(nearest))
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text(label).frame(maxWidth: .infinity, alignment: .leading)
                Text(readout).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: fraction, in: 0...1, onEditingChanged: { active in
                editing = active
                magnet = nil
                if active { TouchFeedback.shared.prewarmEngine() }
                else { TouchFeedback.shared.play(.traitRelease) }
            })
            .frame(minHeight: 44)
            .disabled(last == 0)
            .accessibilityLabel(label)
            .accessibilityValue(readout)
            .accessibilityIdentifier("studio." + key)
            .accessibilityAdjustableAction { action in
                switch action {
                case .increment: adjust(index+1, snap: anchors.contains(index+1))
                case .decrement: adjust(index-1, snap: anchors.contains(index-1))
                @unknown default: break
                }
            }
            Canvas { context, bounds in
                let anchors = Set(self.anchors)
                let stride = max(1, (last + 47) / 48)
                for i in 0...last where i % stride == 0 || anchors.contains(i) {
                    let major = anchors.contains(i)
                    let x = (direction == .rightToLeft ? 1-position(i) : position(i))*bounds.width
                    let rect = CGRect(x: x, y: 0, width: 1, height: major ? 8 : 4)
                    context.fill(Path(rect), with: .color(major || opaque ? .secondary : .secondary.opacity(0.4)))
                }
            }
            .frame(height: 8)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
        }
    }
}

/// The policy is shared by every local model. Edit a draft so scrolling through
/// capacity choices never evicts a live model or clears a saved conversation.
struct ExtendedMemoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ExtendedMemorySettings.current

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tuningLabel("strategy"), selection: $draft.mode) {
                        ForEach(ExtendedMemorySettings.Mode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("memory.mode")
                } footer: {
                    Text(memoryLabel("scope"))
                }
                Section {
                    capacity("ram", value: $draft.ramMiB, step: 256, zero: "Automatic")
                    capacity("disk", value: $draft.diskMiB, step: 128, zero: "Off")
                } footer: {
                    Text(memoryLabel("limits"))
                }
                Section {
                    Choice(memoryLabel("precision"), selection: $draft.precision, named: true) {
                        ForEach(ExtendedMemorySettings.Precision.allCases, id: \.self) { precision in
                            Text(verbatim: precision.rawValue.uppercased()).tag(precision)
                        }
                    }
                    .accessibilityIdentifier("memory.precision")
                    Choice(memoryLabel("streaming"), selection: $draft.streaming, named: true) {
                        ForEach(ExtendedMemorySettings.Streaming.allCases, id: \.self) { strategy in
                            Text(strategy == .automatic ? tuningLabel("automatic") : memoryLabel(strategy.rawValue)).tag(strategy)
                        }
                    }
                    .disabled(draft.mode == .performance)
                    .accessibilityIdentifier("memory.streaming")
                } footer: {
                    Text(memoryLabel("tradeoff"))
                }
                Section {
                    Toggle(memoryLabel("prefix"), isOn: $draft.persistentPrefix)
                        .disabled(draft.diskMiB == 0)
                        .accessibilityIdentifier("memory.prefix")
                } footer: {
                    Text(memoryLabel("privacy"))
                }
                Button(tuningLabel("reset"), icon: "arrow.counterclockwise") {
                    draft = ExtendedMemorySettings()
                }
                .disabled(draft == ExtendedMemorySettings())
            }
            .onChange(of: draft.diskMiB) { _, limit in
                if limit == 0 { draft.persistentPrefix = false }
            }
            .navigationTitle(memoryLabel("title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("Cancel", table: .common)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("Done", table: .common)) {
                        if ExtendedMemorySettings.current != draft { ExtendedMemorySettings.current = draft }
                        dismiss()
                    }
                    .accessibilityIdentifier("memory.apply")
                }
            }
        }
    }

    private func capacity(_ key: String, value: Binding<Int>, step: Int, zero: String) -> some View {
        let amount = value.wrappedValue
        let display = amount == 0 ? L10n.string(zero, table: .common) : L10n.number(amount) + " MiB"
        return VStack(alignment: .leading, spacing: 8) {
            Text(memoryLabel(key)).font(.face(.subheadline,.medium))
            Stepper(value: value, in: 0...32_768, step: step) {
                let sizes = [0] + [128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768].filter { $0 >= step }
                HStack(spacing: 9) { Text(display).monospacedDigit(); ChoiceMark(count: sizes.count, at: sizes.lastIndex { $0 <= amount }) }.frame(minHeight: 44).unfolds(memoryLabel(key), selection: value) {
                    ForEach(sizes, id: \.self) { size in Text(size == 0 ? L10n.string(zero, table: .common) : L10n.number(size) + " MiB").tag(size) }
                }
                .accessibilityIdentifier("memory." + key + ".presets")
            }
            .accessibilityLabel(memoryLabel(key))
            .accessibilityValue(display)
            .accessibilityIdentifier("memory." + key)
        }
    }
}

extension ExtendedMemorySettings.Mode {
    var title: String { self == .performance ? tuningLabel("performance") : memoryLabel(rawValue) }
}

func memoryLabel(_ key: String) -> String {
    L10n.string("intelligence.extended." + key, table: .intelligence)
}

struct ExtendedMemoryLink: View {
    @State private var presenting = false
    @State private var mode = ExtendedMemorySettings.current.mode

    var body: some View {
        Button { presenting = true } label: {
            HStack(spacing: 10) {
                Label(memoryLabel("title"), icon: "memorychip")
                Spacer(minLength: 0)
                Text(mode.title).foregroundStyle(.secondary)
                Image(icon: "chevron.forward").font(.face(.footnote,.medium)).foregroundStyle(.tertiary)
            }
            .font(.face(.subheadline,.medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("models.extendedMemory")
        .sheet(isPresented: $presenting) { ExtendedMemoryEditor() }
        .onReceive(NotificationCenter.default.publisher(for: ExtendedMemorySettings.changed)) { _ in
            mode = ExtendedMemorySettings.current.mode
        }
    }
}
