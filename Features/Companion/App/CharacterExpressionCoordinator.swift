import Foundation
import simd
import Metal

/// The shader receives posed joint frames, not bind-to-world skinning matrices.
/// The eye line is shared with the camera and the painted cheek material.
struct EffectAnchors {
    let head: simd_float4x4
    let chest: simd_float4x4
    let root: simd_float4x4

    struct Binding {
        let head, spine, pelvis: Int
        let chestPoint, rootPoint: SIMD4<Float>

        init(rig: YunaRig, head: Int) {
            self.head = head
            func index(_ name: String) -> Int? {
                rig.names.firstIndex(of: "CC_Base_" + name) ?? rig.names.firstIndex(of: name)
            }
            spine = index("Spine02") ?? head
            pelvis = index("Hip") ?? spine
            rootPoint = SIMD4(rig.rest[pelvis], 1)
            let shoulder = index("L_Clavicle") ?? spine
            chestPoint = SIMD4(0, rig.rest[shoulder].y - 0.042, 0.043, 1)
        }

        func pose(_ bones: [simd_float4x4], eyeLine: SIMD4<Float>) -> EffectAnchors {
            func anchored(_ i: Int, at position: SIMD4<Float>) -> simd_float4x4 {
                var matrix = bones[i]
                matrix.columns.3 = position
                return matrix
            }
            return EffectAnchors(head: anchored(head, at: eyeLine),
                                 chest: anchored(spine, at: bones[spine] * chestPoint),
                                 root: anchored(pelvis, at: bones[pelvis] * rootPoint))
        }
    }
}

/// Face and motion express the state even when the effect policy returns noEffect.
/// Keep the short-lived semantic events separate from reusable graphics settings.
@MainActor final class CharacterExpressionCoordinator {
    // Only a small, in-memory, per-character history survives a new view
    // or outfit. Never persist the user's text, touch location, or audio.
    private static var recent: [CompanionCharacter: (time: TimeInterval, policy: EmotionEffectPolicy)] = [:]
    private var performer: CompanionCharacter?
    private var rememberedID: Int?
    private var director = EmotionEffectDirector()
    private var face = PerformanceFace()
    private var lastHaptic: Int?
    private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private let binding: EffectAnchors.Binding
    private let renderer: ParticleRenderer?
    private var emitters: [EffectEmitter] = []
    private var light: Float = 0
    var hasEffects: Bool { renderer != nil && !emitters.isEmpty }
    var material: SIMD4<Float> { SIMD4(face.color.x, face.color.y, face.color.z, light) }

    #if DEBUG
    private var loggedReport: EmotionEffectDirector.Report?
    private var previewID: UUID?
    private var launchPreview: CompanionEffectPreview?
    private var previewDelay: Float = 0.45
    private let loopPreview = ProcessInfo.processInfo.arguments.contains("-companion-effect-loop")
    var readyForTrace: Bool { launchPreview == nil || (hasEffects && previewDelay < 2.82) }
    #endif

    init(device: MTLDevice, root: URL, asset: YunaAsset) {
        binding = .init(rig: asset.rig, head: asset.headJoint)
        do {
            renderer = try ParticleRenderer(device: device, root: root)
        } catch {
            // A missing optional pipeline must not stop the base skeleton or physics.
            renderer = nil
            #if DEBUG
            print("Companion particles unavailable", error)
            #endif
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-companion-effect-preview"), arguments.indices.contains(i+1) {
            let parts = arguments[i+1].split(separator: ",")
            if let first = parts.first, let emotion = CompanionEmotion(rawValue: String(first)) {
                let next = parts.dropFirst().first.flatMap { CompanionEmotion(rawValue: String($0)) }
                launchPreview = CompanionEffectPreview(emotion: emotion, intensity: 0.94, transitionTo: next)
            }
        }
        #endif
    }

    func samplePower(_ resources: CompanionResources) {
        lowPower = resources.lowPower || resources.constrained
    }

    func advance(_ dt: Float, companion: CompanionExperience, graphics: CompanionGraphics,
                 perception: CompanionTouchPerceptionEngine, context: inout MotionContext, emotion: String,
                 intensity: Float, articulation: Float, reduced: Bool, resumed: Bool) {
        let identity = companion.character.identity
        if performer != identity {
            let now = ProcessInfo.processInfo.systemUptime
            Self.recent = Self.recent.filter { now - $0.value.time < 48 }
            director = EmotionEffectDirector()
            if let memory = Self.recent[identity] {
                director.resume(memory.policy, elapsed: Float(now - memory.time), style: context.style)
            }
            performer = identity
            rememberedID = nil
        }
        if resumed {
            director.reset()
            lastHaptic = nil
            light = 0
            face = PerformanceFace()
        }
        var preview: CompanionEmotion?, transition: CompanionEmotion?
        var strength: Float = 1
        #if DEBUG
        if graphics.effectPreview == nil {
            renderer?.debugTiming = nil
        } else if renderer?.debugTiming == nil {
            renderer?.debugTiming = { [weak graphics] milliseconds, particles in
                graphics?.recordEffectSample(milliseconds: milliseconds, particles: particles)
            }
        }
        previewDelay -= dt
        if let request = graphics.effectPreview ?? (previewDelay <= 0 ? launchPreview : nil),
           request.id != previewID {
            preview = request.emotion
            strength = request.intensity
            transition = request.transitionTo
            previewID = request.id
            if loopPreview, let replay = launchPreview, request.id == replay.id {
                previewDelay = 3.2
                launchPreview = CompanionEffectPreview(emotion: replay.emotion, intensity: replay.intensity,
                                                       transitionTo: replay.transitionTo)
            } else {
                launchPreview = nil
            }
        }
        #endif
        let settings = graphics.effects
        let timelines = director.advance(dt: dt, phase: companion.phase.rawValue, emotion: emotion,
                                        intensity: intensity, context: context, settings: settings,
                                        reduced: reduced, selecting: context.selecting, intent: companion.nextPerformanceIntent(),
                                        preview: preview, previewIntensity: strength, transitionTo: transition,
                                        articulation: articulation)
        if let live = timelines.last, !live.isPreview, live.id != rememberedID {
            rememberedID = live.id
            Self.recent[identity] = (ProcessInfo.processInfo.systemUptime, director.policy)
        }
        context.affect = director.state
        context.performing = director.expression
        context.performanceStrength = director.expressionStrength
        face.advance(dt, emotion: director.expression, strength: director.expressionStrength)
        if let direct = timelines.last(where: { $0.direct && !$0.isPreview }),
           direct.id != lastHaptic, direct.age < 0.15, !reduced, settings.style != .off {
            lastHaptic = direct.id
            perception.playEmotionHaptic(direct.emotion, intensity: direct.intensity)
        }
        if timelines.isEmpty || renderer == nil || settings.style == .off || settings.density == 0 {
            emitters.removeAll(keepingCapacity: true)
        } else {
            emitters = EffectLibrary.emitters(for: timelines, character: companion.character)
        }
        #if DEBUG
        // Write only stage changes. Even a long held vowel produces at most
        // one waiting entry followed by its final admission or rejection.
        if director.report != loggedReport {
            loggedReport = director.report
            if let report = loggedReport {
                let source = report.id < 0 ? "listener" : report.silent ? "caption" : report.direct ? "touch" : "speech"
                print("Companion effect", report.id, source, report.emotion?.rawValue ?? "none",
                      "visual", report.visual?.rawValue ?? "none", "outcome", report.outcome,
                      "confidence", report.confidence, "salience", report.salience,
                      "renderer", renderer != nil, "activeEmitters", emitters.count)
            }
        }
        #endif
        let illumination = hasEffects ? timelines.reduce(Float.zero) { peak, t in
            let pulse = min(1, t.age * 9) * max(0, 1 - t.age / max(0.01, t.duration))
            switch t.emotion {
            case .fondness, .heartbeat, .joy, .shy, .excitement, .anger:
                return max(peak, pulse * t.intensity * t.opacity)
            default: return peak
            }
        } : 0
        light += (illumination * Float(settings.glow) - light) * (1 - exp(-dt * 12))
    }

    func blend(_ morphs: inout [String: Float], speaking: Bool) {
        face.apply(&morphs, speaking: speaking)
    }

    func encode(_ command: MTLCommandBuffer, frame: NativePortraitRenderer.Frame, bones: [simd_float4x4],
                color: MTLTexture, depth: MTLTexture, background: MTLTexture, settings: CompanionEffectsSettings,
                quality: Int, reduced: Bool) {
        guard hasEffects else { return }
        renderer?.encode(command, emitters: emitters, frame: frame, anchors: binding.pose(bones, eyeLine: frame.head),
                         color: color, depth: depth, background: background, settings: settings,
                         quality: max(0, min(3, quality)), lowPower: lowPower, reduced: reduced)
    }
}

/// Muscle targets are signed where opposing muscles share a channel. During
/// speech the jaw and phoneme shapes retain exclusive control of articulation.
struct PerformanceFace {
    private var brow = SIMD3<Float>.zero // inner lift, outer lift, knit
    private var eyes = SIMD3<Float>.zero // aperture, cheek lift, lateral asymmetry
    private var mouth = SIMD3<Float>.zero // smile / depress, puff, pucker
    private(set) var color = SIMD3<Float>.zero // cheek warmth, waterline, pupil response

    mutating func advance(_ dt: Float, emotion: CompanionEmotion?, strength: Float) {
        typealias V = SIMD3<Float>
        let pose: (V, V, V, V)
        switch emotion {
        case .fondness:      pose = ([0.11,0.08,0], [-0.08,0.23,0], [0.36,0,0], [0.48,0.12,0.26])
        case .heartbeat:     pose = ([0.24,0.12,0], [0.27,0.15,0], [0.28,0,0.09], [0.77,0.23,0.64])
        case .shy:           pose = ([0.26,0,0.03], [-0.2,0.32,0.04], [0.34,0,0.05], [0.97,0.12,0.16])
        case .playful:       pose = ([0,0.17,0], [-0.12,0.19,0.31], [0.23,0.17,0.19], [0.45,0,0.27])
        case .joy:           pose = ([0.09,0.16,0], [-0.26,0.39,0], [0.55,0,0], [0.28,0.12,0.28])
        case .excitement:    pose = ([0.21,0.3,0], [0.21,0.23,0], [0.52,0,0], [0.35,0.23,0.47])
        case .pride:         pose = ([0,0.13,0.06], [-0.24,0.07,0.19], [0.4,0,0], [0.17,0,0])
        case .anger:         pose = ([0,0,0.83], [-0.37,0.07,0.05], [-0.5,0,0.07], [0.21,0,-0.83])
        case .displeasure:   pose = ([0.05,0,0.51], [-0.23,0.09,0.14], [-0.24,0.18,0.13], [0.11,0,-0.27])
        case .jealousy:      pose = ([0.05,0.07,0.32], [-0.22,0.08,0.27], [-0.17,0.32,0.21], [0.19,0,-0.1])
        case .hurt:          pose = ([0.54,0,0.17], [0.16,0.11,0], [-0.36,0.06,0.18], [0.24,0.9,0.24])
        case .sadness:       pose = ([0.44,0,0.21], [-0.12,0,0], [-0.39,0,0], [0.06,0.65,-0.06])
        case .surprise:      pose = ([0.45,0.49,0], [0.44,0,0], [0,0,0.19], [0.09,0.08,-0.62])
        case .confusion:     pose = ([0.16,0.15,0.21], [0.1,0,0.41], [-0.09,0,0.12], [0,0,0])
        case .embarrassment: pose = ([0.38,0,0], [-0.05,0.22,0.14], [0.09,0,0], [0.71,0.12,-0.16])
        case .nervousness:   pose = ([0.28,0.11,0.1], [0.18,0,0.07], [-0.13,0,0.08], [0.17,0.2,-0.31])
        case .fatigue:       pose = ([0.09,0,0], [-0.46,0,0], [-0.05,0,0], [0,0.23,0])
        case .resignation:   pose = ([0.26,0,0], [-0.27,0,0.13], [-0.13,0,0], [0,0,0])
        case .thinking:      pose = ([0,0.06,0.23], [-0.13,0,0.13], [0,0,0.06], [0,0,0])
        case .relaxation:    pose = ([0,0,0], [-0.14,0.09,0], [0.17,0,0], [0.06,0,0.06])
        case nil:            pose = (.zero, .zero, .zero, .zero)
        }
        let gain = strength.isFinite ? min(1, max(0, strength)) : 0
        let step = min(0.1, max(0, dt))
        brow += (pose.0 * gain - brow) * (1 - exp(-17 * step))
        eyes += (pose.1 * gain - eyes) * (1 - exp(-16 * step))
        mouth += (pose.2 * gain - mouth) * (1 - exp(-11 * step))
        color += (pose.3 * gain - color) * (1 - exp(-6 * step))
    }

    func apply(_ values: inout [String: Float], speaking: Bool) {
        guard length_squared(brow) + length_squared(eyes) + length_squared(mouth) > 1e-7 else { return }
        func mix(_ key: String, _ amount: Float, suppress: Float = 0) {
            let old = values[key, default: 0] * max(0, 1 - suppress)
            values[key] = min(1, max(0, old + (1 - old) * max(0, amount)))
        }
        for side in ["L", "R"] {
            let asymmetry: Float = side == "L" ? eyes.z : 0
            let open = 1 - values["Eye_Blink_" + side, default: 0]
            mix("Brow_Down_" + side, brow.z, suppress: brow.x)
            mix("Brow_Raise_In_" + side, brow.x, suppress: brow.z)
            mix("Brow_Raise_Outer_" + side, brow.y + asymmetry, suppress: brow.z)
            mix("Eye_Widen_" + side, eyes.x * open, suppress: max(0, -eyes.x))
            mix("Eye_Squint_Inner_" + side, -eyes.x * open, suppress: max(0, eyes.x))
            mix("Eye_Cheek_Raise_" + side, eyes.y * open)
            let pull = mouth.x * (speaking ? 0.35 : 1)
            mix("Mouth_Corner_Pull_" + side, pull, suppress: max(0, -mouth.x))
            mix("Mouth_Corner_Depress_" + side, -pull, suppress: max(0, mouth.x))
        }
        if !speaking {
            mix("Cheek_Puff", mouth.y)
            mix("Mouth_Pucker", mouth.z)
        }
    }
}
