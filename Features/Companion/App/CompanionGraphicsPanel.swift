import CoreHaptics
import SwiftUI
import UIKit

/// Remains reachable above the inspector when voice capture or playback is active.
struct CompanionVoiceStop: View {
    let status: String
    let stop: () -> Void

    var body: some View {
        Button(action: stop) {
            HStack { CompanionGlyph(.stop).frame(width: 18, height: 18); Text(status) }
                .font(.face(.subheadline,.medium))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(CompanionGlass.surface(bright: false), in: .capsule)
        .accessibilityLabel(companionText("companion.stop"))
        .accessibilityValue(status)
        .accessibilityIdentifier("companion.graphics.stop")
    }
}

// The existing Metal view stays on stage. This is only the control surface.
struct CompanionGraphicsPanel: View {
    @ObservedObject var graphics: CompanionGraphics
    let listening: Bool
    @Binding var showPerformance: Bool
    let back: () -> Void
    let dismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page: Page = .scene
    @State private var showsHelp = false
    @State private var adjustingLights = false
    #if DEBUG
    @State private var showingPreview = false
    @State private var previewEmotion = CompanionEmotion.fondness
    @State private var transitionTarget: CompanionEmotion?
    @State private var intensity = 0.8
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navigation

    private enum Page: String, CaseIterable {
        case scene, display, lighting, simulation, effects, live

        var symbol: CompanionGlyph.Kind {
            switch self {
            case .scene: .settings
            case .display: .display
            case .lighting: .sun
            case .simulation: .motion
            case .effects: .character
            case .live: .stats
            }
        }
    }

    private let levels = ["off", "low", "medium", "high"]
    private let secondaryInk = Color.white.opacity(0.85)
    private let accent = Color(red: 0.75, green: 0.91, blue: 0.90)

    var body: some View {
        // The stage provides the bounds in both bottom and side arrangements.
        // Keep chrome anchored when pages, explanations or live values change.
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    switch page {
                    case .scene: sceneSettings
                    case .display: imageSettings
                    case .lighting: lightSettings
                    case .simulation: simulationSettings
                    case .effects: effectSettings
                    case .live: performance
                    }
                    if page != .scene && page != .live && page != .effects && graphics.settings.quality != .custom {
                        note("manual")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            }
            .id(page)
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.035),
                                       .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            pagePicker
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.graphics.panel")
        .onAppear { graphics.wantsBackgrounds = true; feedback(.open) }
        .onDisappear { graphics.wantsBackgrounds = false }
        .onChange(of: page) { _, next in graphics.wantsBackgrounds = next == .scene; feedback(.tab) }
    }

    private var pagePicker: some View {
        ViewThatFits(in: .horizontal) {
            tabs(captions: true)
            tabs(captions: false)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion.graphics.pages")
    }

    private func tabs(captions: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Page.allCases, id: \.self) { item in
                let selected = page == item
                Button {
                    guard !selected else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { page = item }
                } label: {
                    VStack(spacing: 3) {
                        CompanionGlyph(item.symbol, active: selected && item != .scene)
                            .frame(width: 21, height: 21)
                        if captions {
                            Text(graphicsText("tab." + item.rawValue))
                                .font(.face(.caption2,.semibold))
                                .fixedSize()
                        }
                    }
                    .foregroundStyle(selected ? accent : secondaryInk)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: captions ? 50 : 44)
                    .overlay(alignment: .top) {
                        if selected {
                            Rectangle().fill(accent).frame(width: 24, height: 2)
                                .matchedGeometryEffect(id: "page", in: navigation)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(graphicsText(item == .scene ? "title" : item.rawValue))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("companion.graphics.page." + item.rawValue)
            }
        }
    }

    private var header: some View {
        let title = graphicsText(page == .scene ? "title" : page.rawValue)
        return HStack(spacing: 0) {
            Button(action: back) {
                CompanionGlyph(.back).frame(width: 21, height: 21).frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel(companionText("companion.back"))
            .accessibilityIdentifier("companion.page.back")
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    Text(title).fixedSize()
                    Text(graphicsText("tab." + page.rawValue))
                }
                .font(.headline)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
                if page != .scene && !typeSize.isAccessibilitySize, graphics.telemetry.fps > 0 {
                    let sample = graphics.telemetry
                    HStack(spacing: 4) {
                        if sample.adapted {
                            CompanionGlyph(.leaf).frame(width: 13, height: 13).accessibilityHidden(false).accessibilityLabel(graphicsText("adapted"))
                        }
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: fpsText(sample.fps) + " · " + dimensions(sample)).fixedSize()
                            Text(verbatim: fpsText(sample.fps))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(secondaryInk)
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 6)
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { showsHelp.toggle() }
                feedback(.adjust)
            } label: {
                CompanionGlyph(.info, active: showsHelp).frame(width: 22, height: 22)
                    .foregroundStyle(showsHelp ? accent : secondaryInk)
                    .frame(width: 44, height: 44).contentShape(.circle)
            }
            .accessibilityLabel(graphicsText("help"))
            .accessibilityAddTraits(showsHelp ? .isSelected : [])
            .accessibilityIdentifier("companion.graphics.help")
            Button(action: dismiss) {
                CompanionGlyph(.check).frame(width: 22, height: 22)
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44).contentShape(.circle)
            }
            .accessibilityLabel(graphicsText("done"))
            .accessibilityIdentifier("companion.graphics.done")
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.top, 6)
    }

    private var sceneSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            detail(graphicsText("scene"), value: graphicsText(CompanionStage.backgrounds[graphics.settings.scene]))
                .font(.face(.subheadline,.medium))
                .padding(.bottom, 9)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(CompanionStage.backgrounds.indices, id: \.self) { index in
                    sceneCard(index)
                }
            }
            .accessibilityIdentifier("companion.graphics.scene")
            .padding(.bottom, 10)
            Divider()
            presets
            note("adaptiveHelp")
        }
    }

    private func sceneCard(_ index: Int) -> some View {
        let name = graphicsText(CompanionStage.backgrounds[index])
        let selected = graphics.settings.scene == index
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Button {
            guard !selected else { return }
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                preference(\.scene, feedback: .scene).wrappedValue = index
            }
        } label: {
            shape.fill(.white.opacity(0.09))
                .frame(height: 50)
                .overlay {
                    if let still = graphics.backgroundStills[index] {
                        Image(decorative: still, scale: 1).resizable().scaledToFill()
                    } else {
                        Text(name).font(.caption2).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                    }
                }
                .clipShape(shape)
                .overlay {
                    if selected {
                        shape.strokeBorder(.white, lineWidth: 2)
                            .matchedGeometryEffect(id: "background", in: navigation)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if selected {
                        CompanionGlyph(.check).frame(width: 13, height: 13)
                            .foregroundStyle(.black).padding(2).background(.white, in: .circle).padding(5)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("companion.graphics.background." + CompanionStage.backgrounds[index])
    }

    private var adaptation: some View {
        VStack(spacing: 0) {
            Toggle(graphicsText("dynamic"), isOn: preference(\.dynamicResolution))
                .accessibilityIdentifier("companion.graphics.dynamic")
                .frame(minHeight: 44)
            Toggle(graphicsText("adaptive"), isOn: preference(\.adaptiveQuality))
                .accessibilityIdentifier("companion.graphics.adaptive")
                .frame(minHeight: 44)
            note("adaptiveHelp")
        }
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 2) {
            menu("quality", value: preference(\.quality, feedback: .preset),
                 choices: Array(CompanionQuality.allCases), label: qualityText)
            Button {
                preference(\.quality, feedback: .preset).wrappedValue = .automatic
            } label: {
                HStack(spacing: 7) {
                    CompanionGlyph(.leaf).frame(width: 16, height: 16)
                    Text(graphicsText("recommended") + " · " + qualityText(graphics.recommendation))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if graphics.settings.quality == .automatic {
                        CompanionGlyph(.check).frame(width: 16, height: 16)
                    } else {
                        Text(qualityText(.automatic)).fontWeight(.semibold).foregroundStyle(accent)
                    }
                }
                .font(.footnote).foregroundStyle(secondaryInk)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(qualityText(.automatic))
            .accessibilityValue(qualityText(graphics.recommendation))
            .accessibilityAddTraits(graphics.settings.quality == .automatic ? .isSelected : [])
            .accessibilityIdentifier("companion.graphics.auto")
        }
    }

    private var imageSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            adaptation
            Divider().padding(.vertical, 5)
            if graphics.resolutionChoices.count == 1 {
                detail(graphicsText("resolution"), value: graphicsText("native"))
            } else {
                menu("resolution", value: option(\.resolution), choices: graphics.resolutionChoices) {
                    $0 == 0 ? graphicsText("native") : "\($0) px"
                }
            }
            let scale = option(\.scale, feedback: .scale)
            detail(graphicsText("scale"), value: scale.wrappedValue.formatted(.percent))
                .monospacedDigit()
            Slider(value: scale, in: 0.5...1.25, step: 0.05) { Text(graphicsText("scale")) }
                .accessibilityValue(scale.wrappedValue.formatted(.percent))
                .accessibilityIdentifier("companion.graphics.scale")
            note("resolutionHelp")
            menu("fps", value: option(\.fps), choices: frameRates) { "\($0) fps" }
            note("cost")
            menu("aa", value: option(\.aa), choices: [0, 1, 2, 3]) {
                switch $0 {
                case 1: graphicsText("fxaa")
                case 2: graphicsText("fxaa") + " · " + graphicsText("high")
                case 3: graphicsText("taa")
                default: graphicsText("off")
                }
            }
            menu("textures", value: option(\.textures), choices: [0, 1, 2]) { graphicsText(levels[$0 + 1]) }
            menu("anisotropy", value: option(\.anisotropy), choices: [1, 2, 4, 8, 16]) { "\($0)×" }
            note("samplingHelp")
        }
        .padding(.bottom, 10)
    }

    private var lightSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            menu("renderPass", value: $graphics.pass, choices: CompanionPass.animeViews) { graphicsText($0.key) }
            DisclosureGroup(isExpanded: $adjustingLights) {
                ForEach(CompanionLighting.Control.allCases, id: \.self) { control in
                    lightControl(control)
                }
                Button(graphicsText("resetLights")) {
                    graphics.settings.lighting = CompanionLighting()
                    graphics.pass = .final
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("companion.graphics.resetLights")
            } label: {
                Text(graphicsText("adjustLights"))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
            .accessibilityIdentifier("companion.graphics.adjustLights")
            Divider()
            let aperture = option(\.dof)
            Toggle(graphicsText("dof"), isOn: Binding(
                get: { aperture.wrappedValue > 0 },
                set: { aperture.wrappedValue = $0 ? CompanionOptions.defocusRange.upperBound : 0 }
            ))
            .frame(minHeight: 44)
            .accessibilityIdentifier("companion.graphics.dof")
            level("hair", \.hair)
            level("skin", \.skin)
            note("characterHelp")
            Divider()
            menu("shadow", value: option(\.shadow), choices: [512, 1024, 1536, 2048, 3072]) { "\($0) px" }
            level("gi", \.gi)
            level("ao", \.ao)
            note("indirectHelp")
            level("volume", \.volume)
            level("reflections", \.reflections)
            note("atmosphereHelp")
            Toggle(graphicsText("ray"), isOn: graphics.rayAvailable ? option(\.rayTracing) : .constant(false))
                .disabled(!graphics.rayAvailable)
                .frame(minHeight: 44)
                .accessibilityIdentifier("companion.graphics.ray")
            if graphics.rayAvailable {
                note("rayHelp")
            } else {
                Text(graphicsText("unavailable")).font(.footnote).foregroundStyle(secondaryInk)
            }
        }
        .padding(.bottom, 10)
    }

    private func lightControl(_ control: CompanionLighting.Control) -> some View {
        let parameter = Binding<Float>(
            get: { graphics.settings.lighting[keyPath: control.field] },
            set: { graphics.settings.lighting[keyPath: control.field] = $0 })
        let title = graphicsText("light." + control.rawValue)
        let value = parameter.wrappedValue.formatted(.number.precision(.fractionLength(control.step >= 1 ? 0 : 2)))
        let suffix = control == .kelvin ? " K" : control == .azimuth ? "°" : control == .exposure ? " EV" : ""
        return VStack(spacing: 0) {
            detail(title, value: value + suffix)
                .font(.subheadline.monospacedDigit()).accessibilityHidden(true)
            Slider(value: parameter, in: control.limits, step: control.step)
                .frame(minHeight: 44).accessibilityLabel(title).accessibilityValue(value + suffix)
                .accessibilityIdentifier("companion.graphics.light." + control.rawValue)
        }
    }

    private var simulationSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            simulationLevel("animation", \.animation)
            simulationLevel("facial", \.facial)
            Divider().padding(.vertical, 4)
            simulationLevel("hairPhysics", \.hairPhysics)
            simulationLevel("softBody", \.softBody)
            simulationLevel("cloth", \.cloth)
            simulationLevel("collisions", \.collisions)
            menu("simHz", value: option(\.simHz), choices: CompanionOptions.simulationRates) { hz in
                Measurement(value: Double(hz), unit: UnitFrequency.hertz)
                    .formatted(.measurement(width: .abbreviated, usage: .asProvided))
            }
            menu("iterations", value: option(\.iterations), choices: Array(CompanionOptions.iterationRange)) {
                $0.formatted()
            }
            note("simulationHelp")
        }
        .padding(.bottom, 10)
    }

    private func simulationLevel(_ name: String, _ field: WritableKeyPath<CompanionOptions, Int>) -> some View {
        menu(name, value: option(field), choices: [1, 2, 3]) { graphicsText(levels[$0]) }
    }

    private var effectSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            menu("effects.style", value: $graphics.effects.style, choices: CompanionEmotionStyle.allCases) {
                graphicsText($0.rawValue)
            }
            .onChange(of: graphics.effects.style) { _, _ in feedback(.preset) }
            note("effects.help")
            if graphics.effects.style != .off {
                effectSlider("density", value: $graphics.effects.density)
                effectSlider("glow", value: $graphics.effects.glow)
                effectSlider("motion", value: $graphics.effects.motionAmplitude)
                Toggle(graphicsText("effects.symbols"), isOn: $graphics.effects.comicSymbols)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("companion.graphics.effects.symbols")
                    .onChange(of: graphics.effects.comicSymbols) { _, _ in feedback(.adjust) }
                #if DEBUG
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { showingPreview.toggle() }
                } label: {
                    HStack {
                        Text(graphicsText("effects.preview"))
                        Spacer()
                        Image(icon: "chevron.forward").font(.face(.footnote,.semibold))
                            .foregroundStyle(secondaryInk)
                            .rotationEffect(.degrees(showingPreview ? 90 : 0))
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(showingPreview ? .isSelected : [])
                .accessibilityIdentifier("companion.graphics.effects.preview")
                if showingPreview { previewControls }
                #endif
            }
        }
        .padding(.bottom, 10)
        #if DEBUG
        .onDisappear { showingPreview = false; graphics.effectPreview = nil }
        .onChange(of: showingPreview) { _, open in
            if open { replay() } else { graphics.effectPreview = nil }
        }
        .onChange(of: graphics.effects.style) { _, style in
            if style == .off { showingPreview = false }
        }
        #endif
    }

    private func effectSlider(_ name: String, value: Binding<Double>,
                              limits: ClosedRange<Double> = CompanionEffectsSettings.limits,
                              onEnd: (() -> Void)? = nil) -> some View {
        let title = graphicsText("effects." + name)
        let amount = value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        let slider = Slider(value: value, in: limits, step: 0.05) { editing in
            if !editing { feedback(.scale); onEnd?() }
        }
        .frame(minWidth: 96, minHeight: 44)
        .accessibilityLabel(title).accessibilityValue(amount)
        .accessibilityIdentifier("companion.graphics.effects." + name)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(title).fixedSize().frame(minWidth: 84, alignment: .leading).accessibilityHidden(true)
                slider
                Text(amount).foregroundStyle(secondaryInk).fixedSize()
                    .frame(minWidth: 48, alignment: .trailing).accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                detail(title, value: amount).accessibilityHidden(true)
                slider
            }
        }
        .font(.subheadline.monospacedDigit())
    }

    #if DEBUG
    private var previewControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            menu("effects.emotion", value: $previewEmotion, choices: CompanionEmotion.allCases) {
                graphicsText("emotion." + $0.rawValue)
            }
            .onChange(of: previewEmotion) { _, emotion in
                if emotion == transitionTarget { transitionTarget = nil }
                else { replay() }
            }
            menu("effects.transition", value: $transitionTarget,
                 choices: [nil] + CompanionEmotion.allCases.filter { $0 != previewEmotion }.map(Optional.some)) {
                $0.map { graphicsText("emotion." + $0.rawValue) } ?? graphicsText("off")
            }
            .onChange(of: transitionTarget) { _, _ in replay() }
            effectSlider("intensity", value: $intensity, limits: 0...1, onEnd: replay)
            Button(action: replay) {
                Text(graphicsText("effects.replay")).fontWeight(.medium)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(accent)
            .accessibilityIdentifier("companion.graphics.effects.replay")
            Group {
                detail(graphicsText("effects.particles"), value: graphics.effectParticleCount.formatted())
                let milliseconds = graphics.effectGPUTime
                detail(graphicsText("effects.gpu"), value: milliseconds > 0
                       ? Measurement(value: milliseconds, unit: UnitDuration.milliseconds)
                        .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                                numberFormatStyle: .number.precision(.fractionLength(3)))) : "—")
                if let time = graphics.telemetry.gpuMS { detail(graphicsText("gpu"), value: msText(time)) }
            }
            .font(.footnote.monospacedDigit())
            .padding(.top, 4)
        }
    }

    private func replay() {
        guard showingPreview, graphics.effects.style != .off else { return }
        graphics.effectPreview = CompanionEffectPreview(emotion: previewEmotion, intensity: Float(intensity),
                                                        transitionTo: transitionTarget)
    }
    #endif

    private var performance: some View {
        let sample = graphics.telemetry
        return VStack(alignment: .leading, spacing: 12) {
            Toggle(graphicsText("hud"), isOn: $showPerformance)
                .frame(minHeight: 44)
                .accessibilityIdentifier("companion.graphics.hud")
                .onChange(of: showPerformance) { _, _ in feedback(.adjust) }
            if sample.fps > 0 { detail(graphicsText("frameRate"), value: fpsText(sample.fps)) }
            if sample.width > 0 && sample.height > 0 {
                detail(graphicsText("resolution"), value: dimensions(sample))
            }
            if sample.frameMS > 0 { detail(graphicsText("frame"), value: msText(sample.frameMS)) }
            if let time = sample.gpuMS {
                detail(graphicsText("gpu"), value: msText(time))
            } else if sample.fps > 0 {
                Text(graphicsText("gpuUnavailable")).foregroundStyle(secondaryInk)
            }
            if let share = sample.gpuBusy {
                detail(graphicsText("gpuShare"), value: share.formatted(.percent.precision(.fractionLength(1))))
            }
            note("gpuHelp")
            if let memory = sample.memoryMB {
                detail(graphicsText("memory"), value: memory.formatted(.number.precision(.fractionLength(0))) + " MiB")
            }
            if let available = sample.availableMB {
                detail(graphicsText("available"), value: available.formatted() + " MiB")
            }
            if graphics.rayAvailable {
                detail(graphicsText("ray"), value: graphicsText(sample.rayActive ? "active" : "off"))
            }
            #if DEBUG
            if let decisions = sample.decisions, let playback = sample.playback {
                DisclosureGroup(graphicsText("motion.trace")) {
                    VStack(alignment: .leading, spacing: 9) {
                        detail(graphicsText("motion.committed"),
                               value: String(format: "%d / %.1f s", playback.events.count, playback.observedSeconds))
                        if playback.observedSeconds >= 10 {
                            detail(graphicsText("motion.rate"),
                                   value: String(format: "%.1f / %.1f", decisions.scheduledPerMinute, playback.perMinute))
                        }
                        if !playback.events.isEmpty {
                            Text(verbatim: playback.events.suffix(6).map { $0.action.rawValue }.joined(separator: " · "))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Divider()
                        ForEach(Array(decisions.decisions.indices.suffix(12).reversed()), id: \.self) { index in
                            let event = decisions.decisions[index]
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: String(format: "%.2fs  %@ · %@", event.time, event.phase, event.action.rawValue))
                                    .fontWeight(event.scheduled ? .semibold : .regular)
                                Text(verbatim: String(format: "%.2f / %.2f  %@ · %@", event.score, event.threshold,
                                                      String(describing: event.tier), event.reason))
                                    .foregroundStyle(secondaryInk)
                            }.fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .padding(.vertical, 6)
                }
                .accessibilityIdentifier("companion.graphics.motion.trace")
            }
            #endif
            if sample.adapted { HStack { CompanionGlyph(.leaf).frame(width: 15, height: 15); Text(graphicsText("adapted")) }.foregroundStyle(accent) }
        }
        .font(.subheadline.monospacedDigit())
        .padding(.vertical, 8)
    }

    private var frameRates: [Int] {
        [24, 30, 60, 120].filter { $0 <= graphics.maximumFPS }
    }

    private func detail(_ title: String, value: String) -> some View {
        row(title) { Text(value).foregroundStyle(secondaryInk) }
            .accessibilityElement(children: .combine)
    }

    /// Stack the value below its label rather than compressing a long translation.
    private func row<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                Text(title).fixedSize()
                Spacer(minLength: 12)
                value().fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                value()
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func level(_ name: String, _ field: WritableKeyPath<CompanionOptions, Int>) -> some View {
        menu(name, value: option(field), choices: Array(levels.indices)) { graphicsText(levels[$0]) }
    }

    private func menu<Value: Hashable>(_ name: String, value: Binding<Value>, choices: [Value],
                                       label: @escaping (Value) -> String) -> some View {
        let title = graphicsText(name)
        return row(title) {
            Choice(title, selection: value) { ForEach(choices, id: \.self) { Text(label($0)).tag($0) } }
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("companion.graphics." + name)
    }

    @ViewBuilder private func note(_ name: String) -> some View {
        if showsHelp {
            Text(graphicsText(name))
                .font(.footnote).foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
        }
    }

    private func qualityText(_ quality: CompanionQuality) -> String {
        graphicsText(quality.rawValue.lowercased())
    }

    private func dimensions(_ sample: CompanionTelemetry) -> String {
        "\(sample.width) × \(sample.height)"
    }

    private func preference<Value: Equatable>(_ field: WritableKeyPath<CompanionPreferences, Value>,
                                             feedback pulse: GraphicsPulse = .adjust) -> Binding<Value> {
        Binding(get: { graphics.settings[keyPath: field] }, set: { next in
            guard graphics.settings[keyPath: field] != next else { return }
            graphics.settings[keyPath: field] = next
            feedback(pulse)
        })
    }

    // Copy the resolved preset and commit the field in one publication. The
    // renderer never sees the old custom values for an intermediate frame.
    private func option<Value: Equatable>(_ field: WritableKeyPath<CompanionOptions, Value>,
                                         feedback pulse: GraphicsPulse = .adjust) -> Binding<Value> {
        Binding(get: { graphics.options[keyPath: field] }, set: { next in
            // Preserve requested values that this display or GPU temporarily limits.
            var options = graphics.requestedOptions
            guard options[keyPath: field] != next else { return }
            options[keyPath: field] = next
            var settings = graphics.settings
            settings.custom = options
            settings.quality = .custom
            graphics.settings = settings
            feedback(pulse)
        })
    }

    private enum GraphicsPulse { case open, tab, scene, preset, scale, adjust }

    private func feedback(_ pulse: GraphicsPulse) {
        guard !listening else { return }
        #if COMPANION_STANDALONE
        UISelectionFeedbackGenerator().selectionChanged()
        #else
        switch pulse {
        case .open: TouchFeedback.shared.play(.drawer)
        case .tab: TouchFeedback.shared.play(.tab)
        case .scale: TouchFeedback.shared.play(.traitTick)
        case .adjust: TouchFeedback.shared.play(.detent)
        case .scene, .preset:
            let scene = pulse == .scene
            TouchFeedback.shared.playDynamicPattern(priority: 1, minimumInterval: 0.065) {
                let first = CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: scene ? 0.45 : 0.31),
                    .init(parameterID: .hapticSharpness, value: scene ? 0.24 : 0.68)
                ], relativeTime: 0)
                let second = CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: scene ? 0.23 : 0.18),
                    .init(parameterID: .hapticSharpness, value: scene ? 0.51 : 0.35)
                ], relativeTime: scene ? 0.066 : 0.034)
                return try CHHapticPattern(events: [first, second], parameters: [])
            }
        }
        #endif
    }
}

// Mounted only when the user opts in. Never sample the GPU from SwiftUI.
struct CompanionPerformanceMeter: View {
    @ObservedObject var graphics: CompanionGraphics

    var body: some View {
        let sample = graphics.telemetry
        if sample.fps > 0 {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: fpsText(sample.fps) + " · " + msText(sample.frameMS))
                Text(verbatim: fpsText(sample.fps))
            }
            .font(.face(.caption,.semibold).monospacedDigit())
            .lineLimit(1)
            .padding(.vertical, 8).padding(.horizontal, 12)
            .glassEffect(CompanionGlass.menu, in: .capsule)
            .allowsHitTesting(false)
            .accessibilityLabel(graphicsText("live"))
            .accessibilityValue(fpsText(sample.fps) + ", " + msText(sample.frameMS))
            .accessibilityIdentifier("companion.graphics.meter")
        }
    }
}

private func fpsText(_ fps: Double) -> String {
    fps.formatted(.number.precision(.fractionLength(1))) + " fps"
}

private func msText(_ ms: Double) -> String {
    Measurement(value: ms, unit: UnitDuration.milliseconds)
        .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
}

private func graphicsText(_ name: String) -> String {
    companionText("companion.graphics." + name)
}

func companionText(_ key: String) -> String {
    #if COMPANION_STANDALONE
    return Bundle.main.localizedString(forKey: key, value: nil, table: "Voice")
    #else
    return L10n.string(key, table: .voice)
    #endif
}
