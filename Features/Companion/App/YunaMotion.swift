import simd
import Foundation

/// CC5 controls in bind space (metres, +Y up, +Z toward the viewer).
/// Output matrices go directly from a bind-space vertex to its posed position.
@MainActor final class YunaMotion {
    private typealias Vector = SIMD3<Float>
    private typealias Rotation = simd_quatf
    private static let degrees = Float.pi / 180
    private static let identity = Rotation(real: 1, imag: .zero)

    private let armDrop: Float
    private let parents: [Int]
    private let rest: [Vector]
    private let index: [String: Int]
    private var locals: [simd_float4x4]
    private var director: MotionDirector
    private let bricks: CompanionBricks?
    var predictions: Int { bricks?.predictions ?? 0 }
    var inferenceMS: Double { bricks?.inferenceMS ?? 0 }
    var contribution: Float { bricks?.contribution ?? 0 }
    private(set) var stability: CompanionStability
    private var inferring = false
    private var committed: [simd_float4x4]?
    private var currentMorphs = [String:Float]()
    let layer = CompanionMotionLayer.selected
    #if DEBUG
    var trace: CompanionPoseTrace?
    var inspect: ((CompanionPoseTrace.Stage, [simd_float4x4]) -> Void)?
    private func mark(_ stage: CompanionPoseTrace.Stage, _ pose: [simd_float4x4]) {
        trace?.mark(stage, pose)
        inspect?(stage, pose)
    }
    var motionDecisions: MotionDecisionDiagnostics { director.diagnostics }
    private(set) var playback = MotionPlaybackWindow()

    // Let tests shut down the ORT session before XCTest tears down the
    // process-wide environment. Never wait for a forecast on the draw path.
    func finishInference() async throws {
        guard let bricks else { return }
        bricks.reset()
        while bricks.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    #endif
    private let footwork: CompanionFootwork
    private let gestures: CompanionGestureIK
    private let performance: CompanionExpression
    private var neural: OpenANIRetarget
    func initialArms(_ world: [simd_float4x4]) -> [Int: simd_quatf] { neural.armHistory(world) }
    var ownsGeneratedBody: Bool { neural.ownsBody }
    var ownsGeneratedFace: Bool { neural.ownsFace }
    var garment = OpenANIGarment() {
        didSet {
            gestures.garment = garment
            bricks?.garment = garment
        }
    }
    private(set) var strokes: [MotionStroke] = []
    var contact: SIMD2<Float> { footwork.contact }
    var reachError: Float { footwork.reachError }
    var neuralReady: Bool { bricks?.isReady == true }
    var acceptsResidual: Bool { !ownsGeneratedBody && bricks == nil && director.modelRequested }
    var acceptsSpeechMotion: Bool { !ownsGeneratedBody && director.audioWeight > 0 }

    private var composition = MotionComposition()
    private var hold = MotionHold()
    /// How settled the kept pose is, for whatever is drawn at her fingertips.
    var held: Float { hold.heart }
    private var presence = MotionPresence()
    private var support = Spring()

    private var breath = Breath()
    private var localBreath: Float = 0

    // Offset only the skin weighted to the abdomen and rib cage after FK.
    // The neck, shoulder girdle, hands and support chain inherit no displacement.
    private func expandChest(_ bones: inout [simd_float4x4]) {
        guard localBreath != 0 else { return }
        if let i = index["Spine01"] {
            bones[i].columns.3 += bones[i].columns.2 * (0.0011 * localBreath)
        }
        if let i = index["Spine02"] {
            let rise = bones[i].columns.1 * (0.00055 * localBreath)
            let depth = bones[i].columns.2 * (0.0017 * localBreath)
            bones[i].columns.3 += rise + depth
        }
    }
    private var attention = Attention()
    private var gesture = Gesture()
    private var stance = Spring()
    private var posture = Spring()
    private var expression = Expression()
    private var previousPhase = ""
    private var stanceTarget: Vector = .zero
    private var shiftIn: Float = 0
    private var gain: Float = 0
    private var smileGain: Float = 1
    private var articulation: [String: Float] = [:]

    init(names: [String], parents: [Int], rest: [SIMD3<Float>],
         morphs: [String] = [], seed: UInt64 = .random(in: 1 ... .max)) {
        director = MotionDirector(seed: seed)
        precondition(names.count == parents.count && names.count == rest.count)
        self.parents = parents
        self.rest = rest
        var ids: [String: Int] = [:]
        for (i, name) in names.enumerated() {
            // The asset is stored parent-first so the palette needs one forward pass.
            precondition(parents[i] < i)
            ids[name.hasPrefix("CC_Base_") ? String(name.dropFirst(8)) : name] = i
        }
        // Match the shoulder rotation to each authored A-pose.
        if let arm = ids["L_Upperarm"], let elbow = ids["L_Forearm"], ids["BoneRoot"] == nil {
            let axis = rest[elbow] - rest[arm]
            armDrop = min(55, max(15, 74 - atan2(-axis.y, abs(axis.x)) / Self.degrees))
        } else { armDrop = 42.5 }
        index = ids
        neural = OpenANIRetarget(index: ids, parents: parents, rest: rest, morphs: morphs)
        stability = CompanionStability(index: ids, rest: rest)
        bricks = CompanionBricks(index: ids, rest: rest, parents: parents)
        footwork = CompanionFootwork(index: ids, rest: rest, parents: parents)
        gestures = CompanionGestureIK(index: ids, rest: rest, parents: parents)
        performance = CompanionExpression(index: ids, rest: rest, parents: parents)
        locals = Array(repeating: matrix_identity_float4x4, count: rest.count)
    }

    func update(dt: Float, phase: String, emotion: String, visemes: [String: Float], energy: Float,
                animation: Int, facial: Int, reduced: Bool, intensity: Float = 1,
                generated: CompanionPoseSample? = nil, context: MotionContext? = nil,
                audioPose: EMAGEPose? = nil, openANI: OpenANIPose? = nil,
                generate: ((MotionAction?) -> OpenANIPose?)? = nil)
    -> (bones: [simd_float4x4], morphs: [String: Float]) {
        let step = dt.isFinite ? min(0.1, max(dt, 0)) : 0
        // A repeated display timestamp must neither schedule a new gesture
        // nor insert an identical observation into the inference history.
        if step == 0, context != nil, var held = committed {
            for i in parents.indices where parents[i] >= 0 { held[i] = held[parents[i]] * held[i] }
            expandChest(&held)
            return (held, currentMorphs)
        }
        let change = phase != previousPhase
        let speaking = phase == "speaking"
        let beat = speaking ? context?.beat : nil
        var directed = context != nil
        #if DEBUG
        if context?.audition == true { directed = false }
        #endif
        let level = energy.isFinite ? saturate(energy) : 0
        let strength = intensity.isFinite ? saturate(intensity) : 0
        let scale: Float = reduced ? 0.1 : animation >= 3 ? 1 : animation == 2 ? 0.84 : 0.68
        gain += (scale - gain) * (previousPhase.isEmpty ? 1 : response(6, step))
        previousPhase = phase
        #if DEBUG
        trace?.begin(step)
        #endif
        // Build in the parent bind frame from scratch. No local, additive or
        // inverse-kinematics delta is ever reused as the next base pose.
        locals.withUnsafeMutableBufferPointer { $0.update(repeating: matrix_identity_float4x4) }
        if let context, layer >= .motion {
            strokes = director.advance(dt: step, phase: phase, emotion: emotion, strength: strength,
                                        level: level, context: context, reduced: reduced)
        } else { strokes.removeAll(keepingCapacity: true) }
        let kept = context == nil ? [] : hold.advance(step, pose: context?.hold, reduced: reduced)
        // Admission, generation and compositing share this presentation tick.
        // A repeated timestamp returns above without advancing any of them.
        let sample = generate?(director.flowCommand) ?? openANI
        neural.advance(sample, dt: step, driveBody: layer >= .motion && !reduced,
                       driveFace: speaking && layer >= .face && sample?.face.contains(where: { $0 > 0 }) == true)
        composition.advance(step, phase: phase, strokes: strokes, voiced: ownsGeneratedFace,
                            level: level, beat: beat)
        if directed, let context {
            presence.advance(step, phase: phase, context: context, strokes: strokes, reduced: reduced)
        }
        if layer >= .idle {
            if directed { balance(step) }
            else { shiftWeight(step, phase: phase, change: change) }
        }
        let breathing = layer >= .breath ? breath.advance(step, speaking: speaking, level: level, beat: beat) : 0
        let volume = breathing * gain * (directed ? presence.breathScale : 1)
        let air = directed ? volume * composition.performance : volume
        localBreath = volume - air
        if layer >= .gaze {
            attention.advance(step, phase:phase, change:change, detail:facial, gain:gain,
                              presence: directed ? presence : nil)
        }
        if layer >= .face { expression.blend(toward: emotion, intensity: strength, dt: step) }
        // Standalone previews without a director have a legacy gesture driver.
        // A directed rig has only one owner for arm gestures and head accents.
        if layer >= .motion && !directed {
            gesture.advance(step, phase: phase, change: change, level: level, vigor: expression.vigor, gain: gain, beat: beat)
        }
        let torso = poseTorso(air: air)
        poseArm("L_", sign: 1, air: air, movement: directed ? .zero : gesture.left.value, detail: animation)
        poseArm("R_", sign: -1, air: air, movement: directed ? .zero : gesture.right.value, detail: animation)
        #if DEBUG
        mark(.base,locals)
        #endif
        let eyes = poseHead(torso: torso, air: air, nod: directed ? 0 : gesture.nod.value.x)
        #if DEBUG
        mark(.head,locals)
        #endif
        var morphs = layer >= .face ? face(step, speaking: speaking, visemes: visemes, eyes: eyes, detail: facial,
                                                presence: directed ? presence : nil) : [:]
        if ownsGeneratedFace {
            neural.applyFace(dt: step, morphs: &morphs, eyes: eyes, gazeLocked: context?.gaze != nil,
                             locals: &locals, index: index, rest: rest)
        }
        var bones = locals
        #if DEBUG
        mark(.face,bones)
        #endif
        let shouldInfer = !ownsGeneratedBody && context?.inference == true && !reduced && layer >= .motion
        if inferring && !shouldInfer { bricks?.reset() }
        inferring = shouldInfer
        // Optional legacy residuals and SOMA cannot claim the same bones.
        if let generated, !ownsGeneratedBody, !reduced, layer >= .motion, (!directed || acceptsResidual), !(shouldInfer && bricks != nil) {
            for (name, rotation) in zip(CompanionPoseSample.joints, generated.rotations) {
                guard let i = index[name] else { continue }
                var delta = simd_float4x4(rotation)
                delta.columns.3 = SIMD4(rest[i] - rotation.act(rest[i]), 1)
                bones[i] *= delta
            }
        }
        #if DEBUG
        mark(.residual,bones)
        #endif
        if shouldInfer {
            if director.audioWeight > 0 {
                audioPose?.apply(index:index,rest:rest,weight:director.audioWeight,locals:&bones)
            }
            // Empty speech, eye or face cues cannot start a body forecast.
            // Still advance the clock to retire a previously accepted horizon.
            bricks?.advance(strokes,base:bones,dt:step,speaking:speaking,
                            revision:director.modelRevision,authorized:director.modelRequested)
        }
        #if DEBUG
        mark(.audio,bones)
        #endif
        footwork.prepare(strokes, dt:step, locals:&bones)
        #if DEBUG
        mark(.target,bones)
        #endif
        let planted = context?.inference == true && footwork.supportsLegs
        neural.compose(dt: step, authoredStride: footwork.hasAuthoredStride,
                       matchingEntry: context?.arrival != nil,
                       performance: context?.inference == true ? composition.performance : 1, planted: planted, locals: &bones)
        #if DEBUG
        mark(.retarget,bones)
        #endif
        let prediction = shouldInfer ? bricks?.fuse(strokes,dt:step,pose:&bones) : nil
        let transfer = strokes.first { $0.action == .handsHips }
        let bias = transfer.map { $0.side * $0.weight } ?? 0
        support.follow([bias, 0, 0], rate: 19, dt: step)
        if context != nil && layer >= .motion {
            Self.applySupport(ownsGeneratedBody && speaking ? nil : context?.arrival,
                              contact: ownsGeneratedBody ? 0 : support.value.x,
                              breath: ownsGeneratedBody ? air : 0, index: index, rest: rest, locals: &bones)
        }
        #if DEBUG
        mark(.neural,bones)
        #endif
        if let context, layer >= .gaze {
            performance.apply(strokes + kept,dt:step,gaze:reduced ? nil : context.gaze,speaking:speaking,
                              deferFixation:true,arrival:context.arrival,locals:&bones,morphs:&morphs)
        }
        #if DEBUG
        mark(.expression,bones)
        #endif
        #if DEBUG
        if layer < .ik || context == nil { mark(.contact,bones) }
        #endif
        if layer >= .ik && context != nil {
            let reaches = composition.reaches(strokes, generated: ownsGeneratedBody) + kept.filter { $0.action.region == .hands }
            gestures.apply(reaches, dt: step, locals: &bones)
            #if DEBUG
            mark(.contact,bones)
            #endif
            gestures.resolveGarment(dt: step, locals: &bones)
        }
        #if DEBUG
        mark(.hands,bones)
        #endif
        // Unified stability pass after all upper-body/spine/arm/hand writers
        // and before final foot IK so no gesture or garment correction can
        // inject an unfiltered velocity spike, while planted soles remain exact.
        let generatedLegs = neural.ownsLegs && !footwork.hasAuthoredStride
        if context != nil { stability.advance(&bones, dt: step, generatedLegs: generatedLegs) }
        #if DEBUG
        mark(.limits,bones)
        #endif
        if layer >= .ik {
            if planted {
                // Foot trajectories are authorized by the director, never by
                // voice activity, an arm gesture or an inference discontinuity.
                footwork.resolve(prediction, generated: generatedLegs, root: neural.stanceProposal,
                                 performance: composition.performance, locals: &bones)
            } else if generatedLegs {
                footwork.resolveGenerated(dt: step, standing: composition.performance == 0, locals: &bones)
            } else {
                footwork.resolve(prediction, locals: &bones)
            }
        }
        #if DEBUG
        mark(.legs,bones)
        #endif
        if layer >= .gaze && context != nil { performance.finishGaze(locals:&bones,morphs:&morphs) }
        #if DEBUG
        mark(.gaze,bones)
        #endif
        // Commit exactly one checked local pose, then a single parent-first
        // FK traversal. Stale or corrupt proposals never reach skinning.
        let accepted = stability.accepts(bones)
        #if DEBUG
        if let context, !context.audition, layer >= .motion {
            playback.observe(step, strokes: strokes, accepted: accepted)
        }
        #endif
        if !accepted {
            if shouldInfer { bricks?.reset() }
            bones = committed ?? Array(repeating: matrix_identity_float4x4, count: rest.count)
        }
        committed = bones
        currentMorphs = morphs
        #if DEBUG
        mark(.submit,bones)
        trace?.end(bricks?.diagnostics)
        #endif
        for i in parents.indices where parents[i] >= 0 { bones[i] = bones[parents[i]] * bones[i] }
        if shouldInfer { bricks?.observe(bones,dt:step) }
        if context != nil { director.feedback.observe(bones, index:index, rest:rest, feet:contact) }
        expandChest(&bones)
        return (bones, morphs)
    }

    // MARK: - Performance timing

    /// Analytic critically damped response. A change of intent preserves velocity
    /// even when interrupted halfway through a gesture.
    private struct Spring {
        var value: Vector = .zero
        private var velocity: Vector = .zero

        mutating func follow(_ target: Vector, rate: Float, dt: Float) {
            let drift = value - target
            let impulse = (velocity + drift * rate) * dt
            let decay = exp(-rate * dt)
            value = target + (drift + impulse) * decay
            velocity = (velocity - impulse * rate) * decay
        }
    }

    private struct Breath {
        private var elapsed: Float = 0
        private var inhale: Float = .random(in: 1.25...1.8)
        private var exhale: Float = .random(in: 2.0...2.55)
        private var pause: Float = .random(in: 0.12...0.5)
        private var depth: Float = .random(in: 0.72...1)
        private var flow: Float = 1

        private var volume: Float = 0
        private var output: Float = 0
        private var voicedBreath: Float = 0

        mutating func advance(_ dt: Float, speaking: Bool, level: Float, beat: SpeechBeat?) -> Float {
            // Keep the respiratory cycle running under long voiced segments,
            // packet gaps and interruption. A measured pause draws extra air.
            let draw = beat.map { saturate($0.breath) } ?? 0
            let rate: Float = draw > voicedBreath ? 4.1 : 0.5 + level
            voicedBreath += (draw - voicedBreath) * response(rate, dt)
            // Let the outgoing breath last through a phrase. New draws are
            // shallow and quick during speech, with a variable rest at silence.
            let holdingPhrase = speaking && level > 0.15 && elapsed >= inhale
            flow += ((holdingPhrase ? 0.73 : 1) - flow) * response(4, dt)
            elapsed += dt * flow
            if elapsed >= inhale + exhale + pause {
                elapsed -= inhale + exhale + pause
                inhale = speaking ? .random(in: 0.58...1.05) : .random(in: 1.2...1.85)
                exhale = .random(in: 1.8...2.75)
                pause = speaking ? 0 : .random(in: 0.12...0.62)
                depth = speaking ? .random(in: 0.54...0.78) : .random(in: 0.72...1)
            }
            volume = (elapsed < inhale ? ease(elapsed / inhale) : 1 - ease((elapsed - inhale) / exhale)) * depth
            let target = speaking ? 0.46 * volume + 0.61 * voicedBreath : volume
            output += (target - output) * response(9, dt)
            return output
        }
    }

    private struct Attention {
        private var nextLook: Float = .random(in: 1.1...2.0)
        private var nextBlink: Float = .random(in: 1.55...3.7)
        private var blinkAge: Float = 1
        private var blinkSpeed: Float = 1
        private var target: Vector = .zero
        private var micro: Vector = .zero
        private var nextMicro: Float = 0
        private var lookingAway = false
        var eyes = Spring()
        var head = Spring()
        var blink: Float = 0

        mutating func advance(_ dt: Float, phase: String, change: Bool, detail: Int, gain: Float, presence: MotionPresence?) {
            nextLook -= dt
            nextMicro -= dt
            nextBlink -= dt
            blinkAge += dt * blinkSpeed
            if let presence {
                target = presence.eyes
                lookingAway = false
                if presence.blinkOpportunity && blinkAge > 1.6 {
                    nextBlink = min(nextBlink, .random(in: 0.06...0.19))
                }
            } else if change || nextLook <= 0 {
                let thinking = phase == "thinking" || phase == "reconnecting"
                let previouslyAway = lookingAway
                lookingAway = change ? thinking : !lookingAway && (thinking || phase == "idle" || Bool.random())
                let side: Float = Bool.random() ? 1 : -1
                if lookingAway {
                    let yaw: Float = thinking ? .random(in: 12...18) : .random(in: 5...11)
                    let pitch: Float = thinking ? .random(in: -9 ... -4) : .random(in: -2...6)
                    target = [pitch, yaw * side, .random(in: -3...3)]
                    nextLook = thinking ? .random(in: 1.05...2.75) : .random(in: 0.32...0.88)
                } else {
                    target = [.random(in: -0.9...0.9), .random(in: -1.1...1.1), .random(in: -2...2)]
                    nextLook = phase == "listening" ? .random(in: 3...6) : .random(in: 1.4...3.6)
                }
                if previouslyAway && !lookingAway && blinkAge > 1.4 {
                    nextBlink = min(nextBlink, .random(in: 0.05...0.25))
                }
            }
            if nextMicro <= 0 {
                nextMicro = .random(in: 0.38...1.22)
                micro = Vector(.random(in: -0.34...0.34), .random(in: -0.52...0.52), 0)
            }
            if nextBlink <= 0 && presence?.ownsLids != true {
                blinkAge = 0
                blinkSpeed = .random(in: 0.88...1.14)
                nextBlink = .random(in: 2.25...5.65)
            }
            blink = ease(blinkAge / 0.072) * (1 - ease((blinkAge - 0.098) / 0.135))
            // Small fixational saccades remain active while following a fingertip.
            let room = presence.map { max(0.32, $0.freeEyes) } ?? (detail >= 3 ? 1 : 0)
            eyes.follow((target + micro * room) * gain, rate: 58, dt: dt)
            let aim = presence?.neck ?? target * Vector(0.46, 0.53, 1)
            head.follow(aim * gain, rate: 7.8, dt: dt)
        }
    }

    private struct Gesture {
        // Each hand controls elbow lift, forearm rotation and finger extension.
        var left = Spring()
        var right = Spring()
        var nod = Spring()
        private var stroke: Vector = .zero
        private var leftLead = Bool.random()
        private var hold: Float = 0
        private var cooldown: Float = 0
        private var nodIn: Float = 0
        private var stress: Float = 0
        private var envelope: Float = 0

        mutating func advance(_ dt: Float, phase: String, change: Bool, level: Float, vigor: Float, gain: Float, beat: SpeechBeat?) {
            let speech = phase == "speaking"
            hold -= dt
            cooldown -= dt
            nodIn -= dt
            stress -= dt
            let onset = beat.map { $0.emphasis > 0.33 } ?? (level > envelope + 0.13)
            envelope += (level - envelope) * response(4, dt)
            if change {
                hold = 0
                cooldown = 0
                nodIn = phase == "listening" ? .random(in: 0.5...1.3) : 0
                stress = 0
            }
            if speech && level > 0.12 && cooldown <= 0 && (onset || (beat == nil && (change || cooldown < -0.8))) {
                if Bool.random() { leftLead.toggle() }
                let lift = min(1, 0.56 + 0.22 * level + 0.18 * vigor + Float.random(in: -0.05...0.08))
                stroke = [lift, .random(in: 0.25...0.98), .random(in: 0.62...1)]
                hold = .random(in: 0.45...0.87)
                cooldown = hold + .random(in: 0.65...2.1)
            }
            if nodIn <= 0 {
                if speech && (onset || (beat == nil && change && level > 0.3)) {
                    stress = beat.map { 0.09 + 0.11 * $0.emphasis } ?? .random(in: 0.1...0.21)
                    nodIn = .random(in: 0.4...0.85)
                } else if phase == "listening" && (level > 0.1 || nodIn < -1.2) {
                    stress = .random(in: 0.2...0.36)
                    nodIn = .random(in: 3...6)
                }
            }
            let accent: Float = stress > 0 ? (speech ? 2.2 + 2.8 * level : 5.4) : 0
            nod.follow([accent * gain, 0, 0], rate: 14, dt: dt)
            let idle: Vector = phase == "thinking" ? [0.14, 0.07, -0.22] : .zero
            let lead = hold > 0 ? stroke : idle
            let support = hold > 0 ? stroke * (0.15 + vigor * 0.31) : idle * 0.28
            let rate: Float = hold > 0 ? 9.5 : 6.2
            left.follow((leftLead ? lead : support) * gain, rate: rate, dt: dt)
            right.follow((leftLead ? support : lead) * gain, rate: rate, dt: dt)
        }
    }

    /// Corrections of a few millimetres around the support leg. Larger
    /// transfers are authored in foot space and keep both soles planted.
    private func balance(_ dt: Float) {
        // A small change of support becomes the next resting pose. Keep it
        // through quiet holds instead of scheduling a second random sway.
        if let adjustment = strokes.first(where: { $0.settleSupport && $0.weight > 0 }) {
            let load = adjustment.action == .alternate ? -adjustment.side : adjustment.side
            let t = CompanionArrival.ease(adjustment.progress / 0.68)
            let target = Vector(load * 0.48, -0.1, -load * 0.24)
            stanceTarget += (target - stanceTarget) * (1 - exp(-dt * 5 * t))
        }
        // Carry a spoken reach through the supporting hip and sternum,
        // without restarting a leg clip or sliding either foot. The pelvis
        // takes longer to settle than the wrist after the accented word.
        var transfer = Vector.zero
        var incline = presence.lean
        for stroke in strokes {
            switch stroke.action {
            case .explain, .point, .palmsUp, .thumbsUp:
                let reach = stroke.weight
                let side = stroke.action == .palmsUp ? 0 : stroke.side
                transfer += Vector(0.59 * side, 0.7, -0.30 * side) * reach
                incline += Vector(2.2, -2 * side, 0.6 * side) * reach
            default: break
            }
        }
        stance.follow((stanceTarget + transfer) * gain, rate: 3.8, dt: dt)
        posture.follow(incline * gain, rate: 5.6, dt: dt)
    }

    private func shiftWeight(_ dt: Float, phase: String, change: Bool) {
        shiftIn -= dt
        if shiftIn <= 0 || change {
            shiftIn = .random(in: 3.5...8.2)
            let sign: Float = stanceTarget.x == 0 ? (Bool.random() ? 1 : -1) : (stanceTarget.x < 0 ? 1 : -1)
            stanceTarget = [sign * .random(in: 0.48...1), .random(in: -0.7...0.7), .random(in: -1...1)]
        }
        stance.follow(stanceTarget * gain, rate: 2.6, dt: dt)
        var lean = expression.tilt
        if phase == "listening" { lean += [2.4, 1.2, 2.5] }
        if phase == "thinking" { lean += [-1, 0, -3] }
        if phase == "connecting" { lean += [0.8, 0.8, 1.7] }
        if phase == "reconnecting" { lean += [-0.5, 1.6, -1.8] }
        if phase == "muted" { lean += [-1.4, -1, 1.2] }
        posture.follow(lean * gain, rate: 6, dt: dt)
    }

    // MARK: - Bind-space kinematics

    private func turn(_ pitch: Float, _ yaw: Float = 0, _ roll: Float = 0) -> Rotation {
        Rotation(angle: yaw * Self.degrees, axis: [0, 1, 0])
            * Rotation(angle: pitch * Self.degrees, axis: [1, 0, 0])
            * Rotation(angle: roll * Self.degrees, axis: [0, 0, 1])
    }

    /// Rotate around a joint at its bind position before composing with its parent.
    private func set(_ name: String, _ rotation: Rotation, _ offset: Vector = .zero) {
        guard let i = index[name] else { return }
        var matrix = simd_float4x4(rotation)
        matrix.columns.3 = SIMD4(rest[i] - rotation.act(rest[i]) + offset, 1)
        locals[i] = matrix
    }

    private func poseTorso(air: Float) -> Rotation {
        let shift = stance.value
        let tilt = posture.value
        let hips = turn(0, -2.2 * shift.x, 0.95 * shift.x)
        // A small bend leaves room for the supporting leg to straighten.
        set("Hip", hips, [0.022 * shift.x, -0.0045, 0.007 * shift.y])
        if !footwork.supportsLegs && layer >= .ik {
            plant("L_", sign: 1, hips: hips)
            plant("R_", sign: -1, hips: hips)
        }

        let waist = turn(0.6 * shift.y, 1.7 * shift.x, -0.72 * shift.x)
        let middle = turn(tilt.x * 0.38, tilt.y * 0.34, 0.48 * shift.x)
        let upper = turn(tilt.x * 0.24 - 0.55 * air, 0.85 * shift.z, -0.45 * shift.x)
        set("Waist", waist)
        set("Spine01", middle, [0, 0.0008 * air, 0.0006 * air])
        set("Spine02", upper, [0, 0.0014 * air, 0.0015 * air])
        return hips * waist * middle * upper
    }

    /// Analytic two-link IK. Both ankle position and sole orientation are
    /// constrained, with a forward and slightly outward knee pole.
    private func plant(_ side: String, sign: Float, hips: Rotation) {
        guard let pelvis = index["Hip"], let upper = index[side + "Thigh"],
              let lower = index[side + "Calf"], let ankle = index[side + "Foot"] else { return }
        let p = locals[pelvis] * SIMD4(rest[upper], 1)
        let start = Vector(p.x, p.y, p.z)
        let thigh = rest[lower] - rest[upper]
        let shin = rest[ankle] - rest[lower]
        let reach = rest[ankle] - start
        let distance = length(reach)
        let a = length(thigh)
        let b = length(shin)
        guard distance > 0.001, a > 0.001, b > 0.001 else { return }
        let axis = reach / distance
        let forward = Vector(0.12 * sign, 0, 1)
        let pole = normalize(forward - dot(forward, axis) * axis)
        let along = (a * a - b * b + distance * distance) / (2 * distance)
        let knee = axis * along + pole * sqrt(max(0, a * a - along * along))
        let femur = Rotation(from: thigh / a, to: normalize(knee))
        let tibia = Rotation(from: shin / b, to: normalize(reach - knee))
        set(side + "Thigh", hips.inverse * femur)
        set(side + "Calf", femur.inverse * tibia)
        set(side + "KneeShareBone", simd_slerp(Self.identity, tibia.inverse * femur, 0.5))
        set(side + "Foot", tibia.inverse)
    }

    private func poseArm(_ side: String, sign: Float, air: Float, movement: Vector, detail: Int) {
        let lift = movement.x
        let spread = movement.y
        let openness = movement.z
        let sway = stance.value.z * sign
        let shrug = 1.35 * air + 2.3 * lift - 0.75 * sway
        set(side + "RibsTwist", Self.identity, Vector(sign * 0.0019, 0.0034, 0.0038) * air)
        set(side + "Clavicle", turn(0, -sign * (4 + 3.5 * lift), sign * shrug))

        // CC5 exports the upper arm at ~31° below horizontal with the thumb forward.
        // Flexion is around world X once the arm has been lowered to the side.
        let down = armDrop - 4 * lift - 0.9 * sway
        let shoulder = turn(4.5 - 9 * lift, -sign * (3 + 11 * lift), -sign * down)
        let bend = turn(-18 - 76 * lift - 2.2 * sway)
        let flexion = shoulder.inverse * bend * shoulder
        let axis = normalize(Vector(sign * 0.87, -0.5, 0))
        let twist = Rotation(angle: -sign * (4 + 49 * spread) * Self.degrees, axis: axis)
        set(side + "Upperarm", shoulder)
        set(side + "Forearm", flexion * twist)
        set(side + "ElbowShareBone", twist.inverse * simd_slerp(Self.identity, flexion.inverse, 0.5))
        set(side + "ForearmTwist01", simd_slerp(Self.identity, twist.inverse, 0.74))
        set(side + "ForearmTwist02", simd_slerp(Self.identity, twist, 0.42))
        let wrist = turn(3.5 * lift, 0, -sign * (6.5 - 10 * spread))
        set(side + "Hand", wrist)

        let flex = 1 - 0.88 * openness + (detail == 3 ? 0.06 * sway + 0.04 * air : 0)
        let curl = Vector(12, 17, 8) * flex
        for (name, weight) in [("Index", 0.82 as Float), ("Mid", 1), ("Ring", 1.18), ("Pinky", 1.34)] {
            for joint in 0..<3 {
                let angle = -sign * curl[joint] * weight * Self.degrees
                set(side + name + String(joint + 1), Rotation(angle: angle, axis: [0, 0, 1]))
            }
        }
        let opposition = Rotation(angle: sign * (15 + 12 * flex) * Self.degrees, axis: axis)
        set(side + "Thumb1", opposition)
        set(side + "Thumb2", turn(0, sign * 11 * flex))
        set(side + "Thumb3", turn(0, sign * 8 * flex))
    }

    private func poseHead(torso: Rotation, air: Float, nod: Float) -> Vector {
        let tilt = posture.value
        let head = attention.head.value
        let pitch = head.x + nod + tilt.x * 0.64 + air * 0.31
        let yaw = head.y + tilt.y + stance.value.z * 1.45
        let roll = head.z + tilt.z - stance.value.x * 1.2
        let target = turn(pitch, yaw, roll)
        let neck = torso.inverse * target
        let lower = simd_slerp(Self.identity, neck, 0.26)
        let upper = simd_slerp(Self.identity, neck, 0.28)
        set("NeckTwist01", lower)
        set("NeckTwist02", upper)
        set("Head", (lower * upper).inverse * neck)

        // Keep a fixation stable while the head catches up to the saccade.
        let world = attention.eyes.value
        let direction = target.inverse.act(turn(world.x, world.y).act([0, 0, 1]))
        let x = -asin(max(-1, min(1, direction.y))) / Self.degrees
        let y = atan2(direction.x, direction.z) / Self.degrees
        let eyes = Vector(max(-15, min(18, x)), max(-21, min(21, y)), 0)
        set("L_Eye", turn(eyes.x, eyes.y - 1.1))
        set("R_Eye", turn(eyes.x, eyes.y + 1.1))
        return eyes
    }

    // MARK: - Expression and articulation

    private struct Expression {
        // left/right smile and sadness, inner/outer brow raise and contraction,
        // cheek lift, eye widening and gesture vigor.
        var mouth: Vector = .zero
        var brow: Vector = .zero
        var eyes: Vector = .zero
        var tilt: Vector = .zero
        var vigor: Float { eyes.z }

        mutating func blend(toward emotion: String, intensity: Float, dt: Float) {
            let pose: Expression
            switch emotion {
            case "warm":
                pose = Expression(mouth: [0.43, 0.39, 0], brow: [0.11, 0.08, 0],
                                  eyes: [0.21, 0, 0.45], tilt: [1.4, -2, 3.4])
            case "curious":
                pose = Expression(mouth: [0.16, 0.07, 0], brow: [0.25, 0.36, 0],
                                  eyes: [0.04, 0.12, 0.55], tilt: [-1.5, 3.6, -5])
            case "concerned":
                pose = Expression(mouth: [0, 0, 0.15], brow: [0.39, 0, 0.21],
                                  eyes: [0.05, 0, 0.12], tilt: [2.8, 1.5, 2])
            case "amused":
                pose = Expression(mouth: [0.58, 0.51, 0], brow: [0.09, 0.21, 0],
                                  eyes: [0.35, 0, 0.76], tilt: [-2.4, -2.7, -3.5])
            case "surprised":
                pose = Expression(mouth: [0, 0, 0], brow: [0.45, 0.52, 0],
                                  eyes: [0, 0.37, 0.86], tilt: [-4.1, 0.4, 0])
            case "sad":
                pose = Expression(mouth: [0, 0, 0.33], brow: [0.47, 0, 0.11],
                                  eyes: [0.08, 0, 0.04], tilt: [5.1, -3.2, 2.4])
            case "excited":
                pose = Expression(mouth: [0.55, 0.52, 0], brow: [0.21, 0.38, 0],
                                  eyes: [0.19, 0.22, 1], tilt: [-2.2, 2.7, 3.1])
            default:
                pose = Expression(mouth: [0.075, 0.069, 0], brow: [0.04, 0.02, 0],
                                  eyes: [0.035, 0, 0.24], tilt: .zero)
            }
            mouth += (pose.mouth * intensity - mouth) * response(6.4, dt)
            brow += (pose.brow * intensity - brow) * response(9.1, dt)
            eyes += (pose.eyes * intensity - eyes) * response(7.6, dt)
            tilt = pose.tilt * intensity
        }
    }

    private static let visemeNames = [
        "V_Open", "V_Explosive", "V_Dental_Lip", "V_Tight_O", "V_Tight", "V_Wide", "V_Affricate",
        "V_Lip_Open", "V_Tongue_up", "V_Tongue_Raise", "V_Tongue_Out", "V_Tongue_Narrow", "V_Tongue_Lower"
    ]

    private func face(_ dt: Float, speaking: Bool, visemes: [String: Float], eyes: Vector, detail: Int,
                      presence: MotionPresence?) -> [String: Float] {
        // Preserve the closure on /p b m/ even if two neighboring phones overlap.
        let closure = speaking ? saturate(visemes["V_Explosive"] ?? 0) : 0
        for key in Self.visemeNames {
            let weight = speaking ? saturate(visemes[key] ?? 0) : 0
            let target = key == "V_Explosive" ? weight : weight * (1 - closure)
            let old = articulation[key, default: 0]
            let next = old + (target - old) * response(closure > 0.5 ? 58 : 39, dt)
            articulation[key] = next < 0.0001 ? 0 : next
        }
        // CC5 V_Open includes a 16° jaw rotation in addition to its mesh delta.
        set("JawRoot", turn(16 * articulation["V_Open", default: 0]))
        var values = articulation
        let blink = attention.blink
        let brow = expression.brow + (presence?.brow ?? .zero)
        let targetSmile: Float = speaking ? 0.5 * (1 - closure) : 1
        smileGain += (targetSmile - smileGain) * response(closure > 0.5 ? 58 : 11, dt)
        let lift = expression.eyes.x + (presence?.cheek ?? 0)
        for side in ["L", "R"] {
            let left = side == "L"
            let smile = (left ? expression.mouth.x : expression.mouth.y) * smileGain
            let yaw = eyes.y + (left ? -1.1 : 1.1)
            values["Eye_Blink_" + side] = blink
            values["Eye_Widen_" + side] = (expression.eyes.y + (presence?.aperture ?? 0)) * (1 - blink)
            values["Eye_Cheek_Raise_" + side] = lift * (1 - blink * 0.55)
            values["Brow_Raise_In_" + side] = brow.x
            values["Brow_Raise_Outer_" + side] = brow.y * (left ? 1 : 0.82)
            values["Brow_Down_" + side] = brow.z
            values["Mouth_Corner_Pull_" + side] = smile
            values["Mouth_Corner_Depress_" + side] = expression.mouth.z * smileGain
            if detail >= 2 {
                values["Eye_Look_Up_" + side] = saturate(-eyes.x / 28) * (1 - blink)
                values["Eye_Look_Down_" + side] = saturate(eyes.x / 40) * (1 - blink)
                values["Eye_Look_Left_" + side] = saturate(yaw / 46) * (1 - blink)
                values["Eye_Look_Right_" + side] = saturate(-yaw / 46) * (1 - blink)
                values["Eye_Squint_Inner_" + side] = lift * 0.43 * (1 - blink)
            }
            if detail >= 3 {
                values["Mouth_Dimple_" + side] = smile * 0.22
                values["Eye_Relax_" + side] = expression.mouth.z * 0.6 * (1 - blink)
            }
        }
        // Claire's non-phonetic controls share the same sample as the jaw.
        // Blend its expression once and keep gaze and blinking authoritative.
        if speaking {
            for (name, amount) in visemes where !name.hasPrefix("V_") {
                let available = name.hasPrefix("Eye_") ? 1 - blink : 1
                let old = values[name] ?? 0
                values[name] = old + (1 - old) * saturate(amount) * available
            }
        }
        return values
    }
}

private func saturate(_ x: Float) -> Float { x.isFinite ? min(1, max(0, x)) : 0 }
private func response(_ rate: Float, _ dt: Float) -> Float { 1 - exp(-rate * dt) }

private func ease(_ progress: Float) -> Float {
    let t = saturate(progress)
    return t * t * (3 - 2 * t)
}

#if DEBUG
/// Observe the output of the pose safety check. An admitted stroke can be
/// interrupted before it ever reaches a visible frame. Count it just once,
/// on its first visible accepted sample. Keep no speech or skeletal data.
struct MotionPlaybackWindow {
    private var now: Float = 0
    private var active = [MotionAction: Float]()
    private(set) var events = [(time: Float, action: MotionAction)]()
    var observedSeconds: Float { min(60, now) }
    var perMinute: Float { now > 0 ? 60 * Float(events.count) / observedSeconds : 0 }

    mutating func observe(_ dt: Float, strokes: [MotionStroke], accepted: Bool) {
        guard dt.isFinite, dt > 0 else { return }
        now += dt
        if let first = events.first, now - first.time >= 60 { events.removeAll { now - $0.time >= 60 } }
        if !active.isEmpty {
            active = active.filter { action, progress in
                strokes.contains { $0.action == action && $0.progress >= progress }
            }
        }
        guard accepted else { return }
        for stroke in strokes where stroke.weight.isFinite && stroke.weight >= 0.05 {
            if active[stroke.action] == nil { events.append((now, stroke.action)) }
            active[stroke.action] = stroke.progress
        }
    }
}
#endif
