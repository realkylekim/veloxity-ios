import Combine
import CoreGraphics
import Darwin
import Foundation
import Metal
import os

enum CompanionQuality: String, Codable, CaseIterable {
    case automatic, low, medium, high, ultra, cinematic, custom
}

enum CompanionEmotionStyle: String, CaseIterable, Codable, Sendable {
    case off, subtle, balanced, expressive, cinematic
}

/// Multipliers apply to the selected effect style independently of scene quality.
struct CompanionEffectsSettings: Codable, Equatable, Sendable {
    static let limits = 0.0...1.5
    var style: CompanionEmotionStyle = .balanced
    var density = 1.0
    var comicSymbols = true
    var glow = 1.0
    var motionAmplitude = 1.0

    mutating func validate() {
        for key in [\Self.density, \.glow, \.motionAmplitude] {
            let value = self[keyPath: key]
            self[keyPath: key] = value.isFinite
                ? min(Self.limits.upperBound, max(Self.limits.lowerBound, value)) : 1
        }
    }
}

#if DEBUG
struct CompanionEffectPreview: Equatable, Sendable {
    let id = UUID()
    let emotion: CompanionEmotion
    let intensity: Float
    var transitionTo: CompanionEmotion? = nil
}
#endif

struct CompanionOptions: Codable, Equatable {
    static let resolutionCaps = [0, 1080, 1440, 2160]
    static let simulationRates = [30, 60, 90, 120]
    static let iterationRange = 2...8
    /// Controls the footprint of background lights in companionWindowLight.
    /// Increasing the rendering budget should not soften the composition.
    static let defocusRange = 0...1
    var resolution = 0
    var fps = 60
    var aa = 1
    var textures = 2
    var anisotropy = 4
    var shadow = 1536
    var gi = 2
    var ao = 2
    var volume = 2
    var reflections = 2
    var dof = 1
    var hair = 2
    var skin = 2
    var scale = 0.85
    var rayTracing = false
    var hairPhysics = 2
    var softBody = 2
    var cloth = 2
    var collisions = 2
    var iterations = 4
    var simHz = 60
    var animation = 2
    var facial = 2

    static func preset(_ quality: CompanionQuality) -> Self {
        switch quality {
        case .low:
            return Self(resolution: 1080, fps: 30, aa: 0, textures: 0, anisotropy: 1, shadow: 512,
                        gi: 1, ao: 0, volume: 0, reflections: 0, dof: 0, hair: 1, skin: 1, scale: 0.8,
                        hairPhysics: 1, softBody: 1, cloth: 1, collisions: 1, iterations: 2, simHz: 30,
                        animation: 1, facial: 1)
        case .medium:
            return Self(resolution: 1440, fps: 30, textures: 1, anisotropy: 2, shadow: 1024,
                        gi: 1, ao: 1, volume: 1, reflections: 1, dof: 1, hair: 1, skin: 1, scale: 0.9,
                        hairPhysics: 2, softBody: 1, cloth: 1, collisions: 1, iterations: 3)
        case .ultra:
            return Self(aa: 2, anisotropy: 8, shadow: 2048, gi: 3, ao: 3, volume: 2,
                        reflections: 3, hair: 3, skin: 3, scale: 1,
                        hairPhysics: 3, softBody: 3, cloth: 3, collisions: 3, iterations: 6, simHz: 90,
                        animation: 3, facial: 3)
        case .cinematic:
            return Self(fps: 30, aa: 3, anisotropy: 16, shadow: 3072, gi: 3, ao: 3, volume: 3,
                        reflections: 3, hair: 3, skin: 3, scale: 1.15, rayTracing: true,
                        hairPhysics: 3, softBody: 3, cloth: 3, collisions: 3, iterations: 8, simHz: 120,
                        animation: 3, facial: 3)
        case .high, .automatic, .custom: return Self()
        }
    }

    /// A changing recommendation in Automatic must respect the two independent switches.
    /// In particular, changing presets can change the long-edge cap as well as scale.
    func following(_ quality: CompanionQuality, dynamic: Bool, adaptive: Bool) -> Self {
        let preset = Self.preset(quality)
        var next = adaptive ? preset : self
        next.resolution = dynamic ? preset.resolution : resolution
        next.scale = dynamic ? preset.scale : scale
        return next
    }

    mutating func validate() {
        if !Self.resolutionCaps.contains(resolution) { resolution = 0 }
        if ![24, 30, 60, 120].contains(fps) { fps = 60 }
        if ![1, 2, 4, 8, 16].contains(anisotropy) { anisotropy = 4 }
        if ![512, 1024, 1536, 2048, 3072].contains(shadow) { shadow = 1536 }
        scale = scale.isFinite ? min(1.25, max(0.5, scale)) : 0.85
        aa = min(3, max(0, aa))
        textures = min(2, max(0, textures))
        dof = min(Self.defocusRange.upperBound, max(Self.defocusRange.lowerBound, dof))
        for key in [\Self.gi, \.ao, \.volume, \.reflections, \.hair, \.skin] {
            self[keyPath: key] = min(3, max(0, self[keyPath: key]))
        }
        if !Self.simulationRates.contains(simHz) { simHz = 60 }
        iterations = min(Self.iterationRange.upperBound, max(Self.iterationRange.lowerBound, iterations))
        for key in [\Self.hairPhysics, \.softBody, \.cloth, \.collisions, \.animation, \.facial] {
            self[keyPath: key] = min(3, max(1, self[keyPath: key]))
        }
    }

    func targetSize(_ size: CGSize) -> (width: Int, height: Int) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return (32, 32) }
        let edge = max(1, max(size.width, size.height))
        let cap = resolution == 0 ? edge : min(edge, Double(resolution))
        let factor = min(cap * scale, 5120) / edge
        return (max(32, Int((size.width * factor).rounded())), max(32, Int((size.height * factor).rounded())))
    }
}

extension CompanionOptions {
    // Pre-simulation profiles share the same store. Fill only missing values,
    // preserving the user's render settings and any newer individual overrides.
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        resolution = try values.decodeIfPresent(Int.self, forKey: .resolution) ?? resolution
        fps = try values.decodeIfPresent(Int.self, forKey: .fps) ?? fps
        aa = try values.decodeIfPresent(Int.self, forKey: .aa) ?? aa
        textures = try values.decodeIfPresent(Int.self, forKey: .textures) ?? textures
        anisotropy = try values.decodeIfPresent(Int.self, forKey: .anisotropy) ?? anisotropy
        shadow = try values.decodeIfPresent(Int.self, forKey: .shadow) ?? shadow
        gi = try values.decodeIfPresent(Int.self, forKey: .gi) ?? gi
        ao = try values.decodeIfPresent(Int.self, forKey: .ao) ?? ao
        volume = try values.decodeIfPresent(Int.self, forKey: .volume) ?? volume
        reflections = try values.decodeIfPresent(Int.self, forKey: .reflections) ?? reflections
        dof = try values.decodeIfPresent(Int.self, forKey: .dof) ?? dof
        hair = try values.decodeIfPresent(Int.self, forKey: .hair) ?? hair
        skin = try values.decodeIfPresent(Int.self, forKey: .skin) ?? skin
        scale = try values.decodeIfPresent(Double.self, forKey: .scale) ?? scale
        rayTracing = try values.decodeIfPresent(Bool.self, forKey: .rayTracing) ?? rayTracing
        hairPhysics = try values.decodeIfPresent(Int.self, forKey: .hairPhysics) ?? hairPhysics
        softBody = try values.decodeIfPresent(Int.self, forKey: .softBody) ?? softBody
        cloth = try values.decodeIfPresent(Int.self, forKey: .cloth) ?? cloth
        collisions = try values.decodeIfPresent(Int.self, forKey: .collisions) ?? collisions
        iterations = try values.decodeIfPresent(Int.self, forKey: .iterations) ?? iterations
        simHz = try values.decodeIfPresent(Int.self, forKey: .simHz) ?? simHz
        animation = try values.decodeIfPresent(Int.self, forKey: .animation) ?? animation
        facial = try values.decodeIfPresent(Int.self, forKey: .facial) ?? facial
    }
}

/// Independent of resolution presets and the thermal budget. The diagnostic
/// pass is deliberately transient so the next launch always presents the scene.
struct CompanionLighting: Codable, Equatable {
    var azimuth: Float = 42
    var fill: Float = 0.16
    var ambient: Float = 0.14
    var rim: Float = 0.72
    var softness: Float = 1.35
    var exposure: Float = -0.12
    var kelvin: Float = 5600
    var shoulder: Float = 0.65

    enum Control: String, CaseIterable {
        case azimuth, fill, ambient, rim, softness, exposure, kelvin, shoulder
        var field: WritableKeyPath<CompanionLighting, Float> {
            switch self {
            case .azimuth: \.azimuth
            case .fill: \.fill
            case .ambient: \.ambient
            case .rim: \.rim
            case .softness: \.softness
            case .exposure: \.exposure
            case .kelvin: \.kelvin
            case .shoulder: \.shoulder
            }
        }
        var limits: ClosedRange<Float> {
            switch self {
            case .azimuth: -75...75
            case .fill, .ambient, .shoulder: 0...1
            case .rim: 0...2
            case .softness: 0.25...4
            case .exposure: -2...2
            case .kelvin: 2800...8500
            }
        }
        var step: Float { self == .kelvin ? 100 : self == .azimuth ? 1 : 0.01 }
    }

    mutating func validate() {
        for control in Control.allCases {
            let x = self[keyPath: control.field]
            self[keyPath: control.field] = x.isFinite
                ? max(control.limits.lowerBound, min(x, control.limits.upperBound))
                : Self()[keyPath: control.field]
        }
    }
}

/// These values are shared with the Metal shaders and capture launch arguments.
enum CompanionPass: Int, CaseIterable {
    case final = 0, baseColor, normals, direct, indirect, visibility, roughness, materials
    case monochrome = 8 // Older capture scripts select monochrome as a view.
    case depth = 9, rim, outline, bands, ramp, flow
    static let animeViews = allCases.filter { $0 != .monochrome }
    var key: String { "pass." + String(describing: self) }
}

struct CompanionPreferences: Codable, Equatable {
    private var lightingProfile: CompanionLighting?
    var lighting: CompanionLighting {
        get { lightingProfile ?? .init() }
        set { lightingProfile = newValue }
    }
    static let candlelight = 2
    var scene = Self.candlelight
    var quality = CompanionQuality.automatic
    var dynamicResolution = true
    var adaptiveQuality = true
    var custom = CompanionOptions()

    mutating func validate() {
        if !CompanionStage.backgrounds.indices.contains(scene) { scene = Self.candlelight }
        custom.validate()
        lightingProfile?.validate()
    }
}

struct CompanionTelemetry {
    var fps = 0.0
    var frameMS = 0.0
    var gpuMS: Double?
    /// Time occupied by this stage's command buffers, not whole-device utilization.
    var gpuBusy: Double?
    var memoryMB: Double?
    var width = 0
    var height = 0
    var adapted = false
    var rayActive = false
    /// The app's remaining process allowance, distinct from free system RAM.
    var availableMB: Int?
    #if DEBUG
    var decisions: MotionDecisionDiagnostics?
    var playback: MotionPlaybackWindow?
    #endif
}

struct CompanionResources {
    var headroomMB = 0
    var footprintMB: Double?
    var thermal = ProcessInfo.ThermalState.nominal
    var lowPower = false
    var warning = false
    var elevated = false

    /// A zero allowance in an iOS app can mean it already exceeds the process
    /// limit. Simulator and host tools can return zero without having a limit.
    private static func exhausted(_ megabytes: Int) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        return megabytes == 0
        #else
        return false
        #endif
    }

    static func sample() -> Self {
        #if COMPANION_STANDALONE
        let process = ProcessInfo.processInfo
        var stats = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = result == KERN_SUCCESS ? Double(stats.phys_footprint) / 1_048_576 : nil
        #if os(macOS)
        let headroom = 0  // The macOS offscreen renderer has no os_proc_available_memory.
        #else
        let headroom = Int(os_proc_available_memory() / 1_048_576)
        #endif
        return Self(headroomMB: headroom, footprintMB: footprint,
                    thermal: process.thermalState, lowPower: process.isLowPowerModeEnabled,
                    warning: exhausted(headroom))
        #else
        let snap = MemoryGovernor.shared.snapshot()
        let footprint = snap.physicalFootprintBytes
        let headroom = Int(snap.availableHeadroomBytes / 1_048_576)
        let pressure = snap.tier
        return Self(headroomMB: headroom,
                    footprintMB: footprint > 0 ? Double(footprint) / 1_048_576 : nil,
                    thermal: snap.thermalState, lowPower: snap.lowPowerMode,
                    warning: pressure >= .warning || exhausted(headroom), elevated: pressure >= .elevated)
        #endif
    }

    var heatLimited: Bool {
        #if COMPANION_STANDALONE
        return thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        #else
        return WorkloadHeat.limits(thermal)
        #endif
    }

    var constrained: Bool {
        warning || (headroomMB > 0 && headroomMB < 320) || thermal.rawValue >= ProcessInfo.ThermalState.critical.rawValue
    }

    var limited: Bool { elevated || (headroomMB > 0 && headroomMB < 800) }

    func recommended(family: Int, physicalGB: Int, reserveMB: Int = 0) -> CompanionQuality {
        if constrained || physicalGB < 4 || (headroomMB > 0 && headroomMB < 320 + reserveMB) { return .low }
        if lowPower || heatLimited || elevated || (headroomMB > 0 && headroomMB < 800 + reserveMB) { return .medium }
        if family >= 9 && physicalGB >= 8 && headroomMB >= 1800 + reserveMB { return .ultra }
        return family >= 7 && physicalGB >= 5 ? .high : .medium
    }
}

/// Give back memory immediately. Before promoting one tier, require a stable reserve
/// for the old and new render targets to coexist until in-flight command buffers finish.
struct CompanionRecommendation {
    private static let tiers: [CompanionQuality] = [.low, .medium, .high, .ultra]
    private var tier: Int?
    private var promotionStart: Double?

    mutating func sample(at now: Double, resources: CompanionResources, family: Int, physicalGB: Int) -> CompanionQuality {
        let next = resources.recommended(family: family, physicalGB: physicalGB)
        let target = Self.tiers.firstIndex(of: next) ?? 0
        guard let current = tier, target > current else {
            tier = target
            promotionStart = nil
            return next
        }
        let buffered = resources.recommended(family: family, physicalGB: physicalGB, reserveMB: 128)
        guard let candidate = Self.tiers.firstIndex(of: buffered), candidate > current else {
            promotionStart = nil
            return Self.tiers[current]
        }
        let start = promotionStart ?? now
        guard now - start >= 4 else {
            promotionStart = start
            return Self.tiers[current]
        }
        tier = current + 1
        promotionStart = now
        return Self.tiers[current + 1]
    }
}

/// One step per sampling interval, with a longer quiet interval before restoring detail.
/// Changes only the transient frame request. It never writes the user's preferences.
struct CompanionBudget {
    private static let fpsCaps = [120, 60, 30, 30, 24]
    private(set) var load = 0
    private var heatLimited = false
    private var lastPressure = -Double.infinity
    private var lastStep = -Double.infinity
    private var slowWindows = 0

    mutating func sample(at now: Double, resources: CompanionResources, speech: Bool, inference: Bool,
                         gpuSeconds: Double?, frameSeconds: Double?, fps: Int, requestedFPS: Int? = nil) {
        heatLimited = resources.heatLimited
        let frameCost = max(0, frameSeconds ?? 0) * Double(fps)
        let gpuCost = max(0, gpuSeconds ?? 0) * Double(fps)
        // A 24 Hz request may run at 20 Hz on a 60 Hz display.
        let over = gpuCost > 0.94 || frameCost > (fps == 24 ? 1.32 : 1.22)
        slowWindows = over ? min(3, slowWindows + 1) : 0
        let floor: Int
        if resources.constrained { floor = 4 }
        else if resources.heatLimited || resources.limited || resources.lowPower || inference { floor = 2 }
        else if speech { floor = 1 }
        else { floor = 0 }
        if floor > load {
            load = floor
            lastStep = now
            slowWindows = 0
        } else if slowWindows >= 2 && now - lastStep >= 1 {
            load = min(4, load + 1)
            lastStep = now
            slowWindows = 0
        }
        // Spare GPU time at 30 Hz alone does not mean the same scene can run at
        // 60 Hz. Account for the next cap before promoting to avoid oscillation.
        let nextFPS = min(requestedFPS ?? fps, Self.fpsCaps[max(0, load - 1)])
        let projectedGPU = max(0, gpuSeconds ?? 0) * Double(max(fps, nextFPS))
        if over || projectedGPU > 0.80 || frameCost > (fps == 24 ? 1.25 : 1.10) || load <= floor {
            lastPressure = now
        } else if now - lastPressure >= 3, now - lastStep >= 2 {
            load = max(floor, load - 1)
            lastStep = now
        }
    }

    func apply(to original: CompanionOptions, dynamic: Bool, adaptive: Bool) -> CompanionOptions {
        var o = original
        guard load > 0 else { return o }
        // Change scale in discrete steps, not every display tick. Limit the extra
        // reduction when the requested image is already capped to a small size.
        if dynamic {
            let step = o.resolution == 1080 ? 0.06 : 0.10
            // Drop secondary work first. A speaking turn alone must not
            // reallocate the subject's color, visibility and history buffers.
            let steps = adaptive ? [0, 0, 1, 2, 4][load] : load
            o.scale = min(o.scale, max(0.4, o.scale * (1 - Double(steps) * step)))
        }
        if heatLimited { o.fps = min(o.fps, Self.fpsCaps[load]) }
        guard adaptive else { return o }
        if load > 1 { o.rayTracing = false }
        let cap = [3, 3, 3, 2, 1][load]
        o.aa = min(o.aa, [3, 2, 1, 1, 0][load])
        o.textures = min(o.textures, max(0, 4 - load))
        o.volume = min(o.volume, [3, 1, 1, 0, 0][load])
        o.reflections = min(o.reflections, max(0, 3 - load))
        o.dof = min(o.dof, cap)
        o.ao = min(o.ao, cap)
        o.gi = min(o.gi, cap)
        o.skin = min(o.skin, cap)
        o.hair = min(o.hair, cap)
        o.hairPhysics = min(o.hairPhysics, cap)
        o.softBody = min(o.softBody, cap)
        o.cloth = min(o.cloth, cap)
        o.collisions = min(o.collisions, cap)
        o.animation = min(o.animation, cap)
        o.facial = min(o.facial, cap)
        o.iterations = min(o.iterations, [8, 6, 4, 3, 2][load])
        o.simHz = min(o.simHz, [120, 90, 60, 30, 30][load])
        o.shadow = min(o.shadow, [3072, 1536, 1024, 1024, 512][load])
        o.anisotropy = min(o.anisotropy, 16 >> load)
        o.fps = min(o.fps, Self.fpsCaps[load])
        return o
    }
}

@MainActor final class CompanionGraphics: ObservableObject {
    #if DEBUG
    var effectPreview: CompanionEffectPreview? {
        didSet {
            lastEffectSample = -.infinity
            effectGPUTime = 0
            effectParticleCount = 0
        }
    }
    @Published var effectGPUTime = 0.0
    @Published var effectParticleCount = 0
    private var lastEffectSample = -Double.infinity

    func recordEffectSample(milliseconds: Double, particles: Int) {
        guard effectPreview != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastEffectSample >= 0.25 else { return }
        lastEffectSample = now
        effectGPUTime = milliseconds.isFinite ? max(0, milliseconds) : 0
        effectParticleCount = max(0, particles)
    }

    var isolatedMaterial = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-companion-material"), i+1 < args.count else { return 0 }
        return Int(args[i+1]) ?? 0
    }()
    #endif
    // Global frame of the drawable, left and right controls, lens, composer.
    // Kept out of published state to avoid a SwiftUI layout feedback loop.
    var captionFrame = CGRect.zero
    var glassRegions = Array(repeating: CGRect.zero, count: 5)
    // A panel requests small stills once, never a second portrait renderer.
    var wantsBackgrounds = false
    @Published var backgroundStills: [Int: CGImage] = [:]
    @Published var headerInk = SIMD3<Int32>.zero
    @Published var composerIsBright = false
    @Published var pass: CompanionPass
    private static let key = "companion.graphics.v1"
    private static let effectsKey = "companion.effects.v1"
    private let defaults: UserDefaults
    private var family = 0
    private var physicalGB = 0
    private var selector = CompanionRecommendation()
    private var automatic = CompanionOptions.preset(.medium)
    private var availableMB: Int?
    @Published private var effectPreferences: CompanionEffectsSettings
    var effects: CompanionEffectsSettings {
        get { effectPreferences }
        set {
            var validated = newValue
            validated.validate()
            guard validated != effectPreferences else { return }
            effectPreferences = validated
            if let data = try? JSONEncoder().encode(validated) { defaults.set(data, forKey: Self.effectsKey) }
            #if DEBUG
            if validated.style == .off { effectPreview = nil }
            #endif
        }
    }
    @Published private var preferences: CompanionPreferences
    var settings: CompanionPreferences {
        get { preferences }
        set {
            var validated = newValue
            validated.validate()
            guard validated != preferences else { return }
            if validated.quality == .automatic {
                automatic = preferences.quality == .automatic
                    ? automatic.following(recommendation, dynamic: validated.dynamicResolution, adaptive: validated.adaptiveQuality)
                    : .preset(recommendation)
            }
            preferences = validated
            if let data = try? JSONEncoder().encode(validated) { defaults.set(data, forKey: Self.key) }
        }
    }
    @Published private(set) var telemetry = CompanionTelemetry()
    @Published private(set) var maximumFPS = 60
    @Published private(set) var nativeLongEdge = 0
    func updateDisplay(_ fps: Int, drawableSize: CGSize = .zero) {
        if fps > 0, fps != maximumFPS { maximumFPS = fps }
        guard drawableSize.width > 0, drawableSize.height > 0,
              let edge = Int(exactly: max(drawableSize.width, drawableSize.height).rounded()), edge > 0 else { return }
        if edge != nativeLongEdge { nativeLongEdge = edge }
    }

    /// Capping at or above the drawable would produce exactly the native image.
    var resolutionChoices: [Int] {
        CompanionOptions.resolutionCaps.filter { nativeLongEdge == 0 || $0 < nativeLongEdge }
    }
    @Published private(set) var rayAvailable = false
    @Published private(set) var recommendation = CompanionQuality.medium

    init(defaults: UserDefaults = .standard, arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.defaults = defaults
        var effects = defaults.data(forKey: Self.effectsKey).flatMap {
            try? JSONDecoder().decode(CompanionEffectsSettings.self, from: $0)
        } ?? CompanionEffectsSettings()
        effects.validate()
        effectPreferences = effects
        var selectedPass = CompanionPass.final
        #if DEBUG
        func argument(_ key: String) -> Int? {
            guard let i = arguments.firstIndex(of: key), i + 1 < arguments.count else { return nil }
            return Int(arguments[i + 1])
        }
        if let view = argument("-companion-pass").flatMap(CompanionPass.init(rawValue:)),
           CompanionPass.animeViews.contains(view) { selectedPass = view }
        #endif
        pass = selectedPass
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(CompanionPreferences.self, from: $0) }
        var saved = stored ?? CompanionPreferences()
        saved.validate()
        if let stored, saved != stored, let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.key)
        }
        #if DEBUG
        if let scene = argument("-companion-scene"), CompanionStage.backgrounds.indices.contains(scene) { saved.scene = scene }
        #endif
        preferences = saved
    }

    /// The editable request survives moving a window to another display or losing
    /// the optional ray pipeline. Only the frame request below is hardware limited.
    var requestedOptions: CompanionOptions {
        switch settings.quality {
        case .automatic: return automatic
        case .custom: return settings.custom
        default: return .preset(settings.quality)
        }
    }

    var options: CompanionOptions {
        var request = requestedOptions
        if nativeLongEdge > 0 && request.resolution >= nativeLongEdge { request.resolution = 0 }
        request.rayTracing = request.rayTracing && rayAvailable
        if request.fps > maximumFPS {
            request.fps = [60, 30, 24].first(where: { $0 <= maximumFPS }) ?? maximumFPS
        }
        return request
    }

    func configure(device: MTLDevice, rays: Bool) {
        let first = physicalGB == 0
        family = device.supportsFamily(.apple9) ? 9 : device.supportsFamily(.apple7) ? 7 : 0
        physicalGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000_000).rounded())
        if rayAvailable != rays { rayAvailable = rays }
        recommend(.sample())
        if first { automatic = .preset(recommendation) }
    }

    func recommend(_ resources: CompanionResources) {
        availableMB = resources.headroomMB > 0 ? resources.headroomMB : nil
        guard physicalGB > 0 else { return }
        let next = selector.sample(at: ProcessInfo.processInfo.systemUptime, resources: resources,
                                   family: family, physicalGB: physicalGB)
        guard recommendation != next else { return }
        automatic = automatic.following(next, dynamic: settings.dynamicResolution, adaptive: settings.adaptiveQuality)
        recommendation = next
    }

    func report(_ value: CompanionTelemetry) {
        var sample = value
        sample.availableMB = availableMB
        telemetry = sample
    }
}
