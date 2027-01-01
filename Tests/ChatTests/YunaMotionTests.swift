import simd
import XCTest
@testable import Veloxity

final class YunaMotionTests: XCTestCase {
    private typealias Point = SIMD3<Float>
    private typealias Frame = (bones: [simd_float4x4], morphs: [String: Float])

    // Subset of Yuna's CC5 bind pose, rounded to the nearest millimetre.
    private let joints: [(name: String, parent: Int, rest: Point)] = [
        ("BoneRoot", -1, .zero), ("Hip", 0, [0, 0.906, 0]), ("Pelvis", 1, [0, 0.906, 0]),
        ("Waist", 1, [0, 0.970, 0.017]), ("Spine01", 3, [0, 1.006, 0.027]),
        ("Spine02", 4, [0, 1.127, 0.016]), ("NeckTwist01", 5, [0, 1.378, -0.038]),
        ("NeckTwist02", 6, [0, 1.418, -0.032]), ("Head", 7, [0, 1.452, -0.025]),
        ("FacialBone", 8, [0, 1.452, -0.025]), ("JawRoot", 9, [0, 1.464, -0.002]),
        ("Teeth02", 10, [0, 1.454, 0.027]), ("L_Eye", 9, [0.029, 1.516, 0.044]),
        ("R_Eye", 9, [-0.029, 1.517, 0.043]), ("L_RibsTwist", 5, [0.097, 1.204, 0.107]),
        ("L_Thigh", 2, [0.090, 0.887, -0.006]), ("L_Calf", 15, [0.082, 0.484, -0.013]),
        ("L_Foot", 16, [0.076, 0.051, -0.018]), ("L_ToeBase", 17, [0.089, 0.015, 0.106]),
        ("R_Thigh", 2, [-0.090, 0.887, -0.006]), ("R_Calf", 19, [-0.082, 0.484, -0.013]),
        ("R_Foot", 20, [-0.076, 0.051, -0.018]), ("R_ToeBase", 21, [-0.089, 0.015, 0.106]),
        ("L_Clavicle", 5, [0.047, 1.319, -0.025]), ("L_Upperarm", 23, [0.145, 1.322, -0.048]),
        ("L_Forearm", 24, [0.363, 1.191, -0.050]), ("L_Hand", 25, [0.562, 1.079, -0.051]),
        ("L_Index1", 26, [0.633, 1.036, -0.024]), ("L_Index2", 27, [0.665, 1.017, -0.024]),
        ("R_Clavicle", 5, [-0.047, 1.319, -0.025]), ("R_Upperarm", 29, [-0.145, 1.322, -0.048]),
        ("R_Forearm", 30, [-0.364, 1.192, -0.050]), ("R_Hand", 31, [-0.562, 1.079, -0.051]),
        ("R_Index1", 32, [-0.633, 1.037, -0.024]), ("R_Index2", 33, [-0.666, 1.018, -0.024])
    ]

    @MainActor private func makeMotion() -> YunaMotion {
        YunaMotion(names: joints.map { "CC_Base_" + $0.name }, parents: joints.map(\.parent), rest: joints.map(\.rest))
    }

    @MainActor private func step(_ motion: YunaMotion, _ phase: String = "idle", _ emotion: String = "calm",
                                 phones: [String: Float] = [:], energy: Float = 0, reduced: Bool = false,
                                 intensity: Float = 1) -> Frame {
        motion.update(dt: 1 / 60, phase: phase, emotion: emotion, visemes: phones, energy: energy,
                      animation: 3, facial: 3, reduced: reduced, intensity: intensity)
    }

    private func position(_ frame: Frame, _ index: Int, relativeTo base: Int? = nil) -> Point {
        var p = frame.bones[index] * SIMD4<Float>(joints[index].rest, 1)
        if let base { p = frame.bones[base].inverse * p }
        return Point(p.x, p.y, p.z)
    }

    private func relativeAngle(_ frame: Frame, _ index: Int) -> Float {
        simd_quatf(frame.bones[joints[index].parent].inverse * frame.bones[index]).angle
    }

    func testPlaybackCountsOnlyVisibleAcceptedStrokesOnce() {
        var playback = MotionPlaybackWindow()
        func step(_ progress: Float, _ weight: Float, accepted: Bool = true) {
            playback.observe(0.1, strokes: [.init(action: .nod, progress: progress, weight: weight, side: 1)],
                             accepted: accepted)
        }
        step(0.01, 0.01)
        step(0.1, 0.1, accepted: false)
        XCTAssertTrue(playback.events.isEmpty)
        step(0.3, 0.6)
        step(0.5, 1)
        step(0.95, 0.01)
        XCTAssertEqual(playback.events.count, 1)
        step(0.11, 0.3)
        XCTAssertEqual(playback.events.count, 2)
        playback.observe(60, strokes: [], accepted: true)
        XCTAssertEqual(playback.perMinute, 0)
    }

    @MainActor func testQuietConversationCommitsDistinctReactionsWithNoEffect() {
        let motion = YunaMotion(names: joints.map { "CC_Base_" + $0.name },
                                parents: joints.map(\.parent), rest: joints.map(\.rest), seed: 7928)
        var input = MotionContext()
        input.confidence = 0.12
        input.inference = false
        input.tempo = 3
        let clauses: [MotionPhrase] = [.question, .agreement, .answer, .explanation, .denial, .joke, .question, .answer]
        for (i, phrase) in clauses.enumerated() {
            let listening = i < 2
            input.phrase = phrase
            input.phraseRevision += 1
            if listening {
                input.listenerIntent = i == 0 ? .question : .agreement
                input.listenerRevision += 1
            }
            for frame in 0..<90 {
                input.beat = SpeechBeat(level: frame < 78 ? 0.13 : 0, emphasis: frame == 12 ? 0.23 : 0,
                                        breath: frame >= 78 ? 0.8 : 0)
                _ = motion.update(dt: 1/30, phase: listening ? "listening" : "speaking",
                                  emotion: "calm", visemes: [:], energy: input.beat?.level ?? 0,
                                  animation: 3, facial: 3, reduced: false, intensity: 0.04, context: input)
            }
        }
        let log = motion.motionDecisions
        let plays = motion.playback.events
        XCTAssertTrue(plays.contains { $0.time < 6 }, "Listening must produce feedback before any spoken answer")
        XCTAssertGreaterThanOrEqual(Set(plays.filter { $0.time > 6 }.map(\.action)).count, 3)
        XCTAssertTrue(plays.allSatisfy { !$0.action.expansive })
        XCTAssertLessThanOrEqual(log.decisions.count, 48)
        XCTAssertTrue(log.decisions.contains { $0.scheduled })
        XCTAssertTrue(log.decisions.contains { !$0.scheduled && !$0.reason.isEmpty })
        XCTAssertTrue(log.decisions.allSatisfy { $0.score.isFinite && $0.threshold.isFinite })
        XCTAssertEqual(motion.stability.rejected, 0)
        print("CONVERSATION_COMMITTED", plays.map { String(format: "%.2f", $0.time) + " " + $0.action.rawValue },
              "score", log.decisions.suffix(6).map { ($0.action.rawValue, $0.score, $0.reason) })
    }

    @MainActor func testRepeatedAndInvalidDisplayTimesPreserveCommittedPose() {
        let motion = makeMotion()
        var input = MotionContext()
        input.audition = true
        input.inference = false
        input.cue([.wave, .nod, .shiftWeight])
        var commands = [MotionAction?]()
        func sample(_ dt: Float, _ phase: String) -> Frame {
            motion.update(dt: dt, phase: phase, emotion: "warm", visemes: [:], energy: 0.5,
                          animation: 3, facial: 3, reduced: false, context: input,
                          generate: { commands.append($0); return nil })
        }
        for _ in 0..<27 { _ = sample(1/60, "speaking") }
        let active = sample(1/60, "speaking")
        input.cue([.clap])
        for dt: Float in [0, -1, .nan, .infinity, 0] {
            let held = sample(dt, "idle")
            XCTAssertEqual(held.morphs, active.morphs)
            for i in active.bones.indices {
                for column in 0..<4 { XCTAssertEqual(held.bones[i][column], active.bones[i][column]) }
            }
        }
        XCTAssertEqual(commands.count, 28)
        XCTAssertEqual(commands.last ?? nil, .wave)
        let next = sample(1/60, "idle")
        XCTAssertEqual(commands.count, 29)
        XCTAssertNil(commands.last ?? nil)
        XCTAssertTrue(active.bones.indices.contains { next.bones[$0][0] != active.bones[$0][0] })
    }

    @MainActor func testRestrictedStrokesOnSyntheticRigAcrossHitches() {
        // A numeric fixture only. No installed character's eligibility changes.
        let motion = makeMotion()
        var context = MotionContext(rapport: 1, romance: true)
        context.audition = true
        context.inference = false
        let clock: [Float] = [1/120,1/60,1/30,1/24,1/60,1/15,1/60]
        var previous: [simd_float4x4]?
        for action in MotionAction.allCases where action.intimate {
            context.cue([action])
            var seen = false
            var elapsed: Float = 0
            var tick = 0
            while elapsed < action.seconds + 0.6 {
                let dt = clock[tick % clock.count]
                let sample = motion.update(dt: dt, phase: "idle", emotion: "warm", visemes: [:],
                                           energy: 0, animation: 3, facial: 3, reduced: false, context: context)
                seen = seen || motion.strokes.contains { $0.action == action && $0.weight > 0.5 }
                XCTAssertTrue(sample.morphs.values.allSatisfy { $0.isFinite })
                for i in joints.indices {
                    let bone = sample.bones[i]
                    XCTAssertEqual(bone.determinant, 1, accuracy:0.002)
                    guard let previous else { continue }
                    let p = joints[i].parent
                    let last = p < 0 ? previous[i] : previous[p].inverse * previous[i]
                    let now = p < 0 ? bone : sample.bones[p].inverse * bone
                    let d = simd_quatf(now) * simd_quatf(last).inverse
                    let angle = 2 * atan2(length(d.imag),abs(d.real))
                    XCTAssertLessThan(angle, 0.02 + 16 * dt, action.rawValue + " " + joints[i].name)
                }
                previous = sample.bones
                tick += 1
                elapsed += dt
            }
            XCTAssertTrue(seen, action.rawValue)
        }
        XCTAssertEqual(motion.stability.rejected, 0)
    }

    @MainActor func testPoseResidualPreservesHeadPivotAndFootPlantAndDoesNotAccumulate() throws {
        let m = makeMotion()
        var values = [SIMD4<Float>](repeating: [0,0,0,1], count: CompanionPoseSample.joints.count)
        XCTAssertNil(CompanionPoseSample([]))
        values[4].y = .nan
        XCTAssertNil(CompanionPoseSample(values))
        values[4] = simd_quatf(angle: 1.1, axis: [0,1,0]).vector
        let sample = try XCTUnwrap(CompanionPoseSample(values))
        func frame(_ input: CompanionPoseSample?) -> Frame {
            m.update(dt: 0, phase: "idle", emotion: "calm", visemes: [:], energy: 0,
                     animation: 3, facial: 3, reduced: false, generated: input)
        }
        let base = frame(nil)
        for _ in 0..<5 {
            let generated = frame(sample)
            for joint in [8, 17, 21] {
                XCTAssertLessThan(simd_distance(position(generated, joint), position(base, joint)), 0.00001)
            }
            let change = simd_quatf(base.bones[8].inverse * generated.bones[8]).angle
            XCTAssertEqual(change, 32 * Float.pi / 180, accuracy: 0.0001)
        }
        XCTAssertLessThan(simd_quatf(base.bones[8].inverse * frame(nil).bones[8]).angle, 0.0001)
    }

    @MainActor func testBreathingExpandsRibsAndReturnsWithoutRepeatingFixedIntervals() {
        let motion = makeMotion()
        var heights = [Float]()
        for _ in 0..<1440 { heights.append(position(step(motion), 14, relativeTo: 5).y) }
        XCTAssertGreaterThan(heights.max()! - heights.min()!, 0.0015)
        let peaks = (1..<(heights.count - 1)).filter {
            heights[$0 - 1] < heights[$0] && heights[$0] >= heights[$0 + 1] && heights[$0] > 1.205
        }
        XCTAssertGreaterThanOrEqual(peaks.count, 3)
        XCTAssertGreaterThan(Set(zip(peaks, peaks.dropFirst()).map { ($1 - $0) / 3 }).count, 1)
    }

    @MainActor func testHipShiftDoesNotSlideFeetOrStretchLegs() {
        let motion = makeMotion()
        var minX: Float = 1, maxX: Float = -1, error: Float = 0
        for i in 0..<720 {
            let frame = step(motion, i < 300 ? "thinking" : "speaking", "excited", energy: 0.8)
            let x = position(frame, 1).x
            minX = min(minX, x)
            maxX = max(maxX, x)
            for index in [17, 18, 21, 22] {
                error = max(error, distance(position(frame, index), joints[index].rest))
            }
            for index in [15, 16, 17, 19, 20, 21] {
                let p = position(frame, index, relativeTo: joints[index].parent)
                error = max(error, distance(p, joints[index].rest))
            }
        }
        XCTAssertLessThan(error, 0.0001)
        XCTAssertGreaterThan(maxX - minX, 0.008)
    }

    @MainActor func testBlinkClosesBothEyesBrieflyAndReopens() {
        let motion = makeMotion()
        var closures = 0, closedFrames = 0
        var wasClosed = false
        for _ in 0..<720 {
            let frame = step(motion)
            let closed = min(frame.morphs["Eye_Blink_L"] ?? 0, frame.morphs["Eye_Blink_R"] ?? 0) > 0.9
            if closed && !wasClosed { closures += 1 }
            if closed { closedFrames += 1 }
            wasClosed = closed
        }
        XCTAssertGreaterThanOrEqual(closures, 2)
        XCTAssertLessThan(closedFrames, 60)
    }

    @MainActor func testThinkingMovesEyesFirstThenHeadAndListeningRegainsEyeContact() {
        let motion = makeMotion()
        let initial = step(motion)
        for _ in 0..<4 { _ = step(motion, "thinking") }
        var frame = step(motion, "thinking")
        let eyeTurn = abs(frame.bones[12].columns.2.x - initial.bones[12].columns.2.x)
        let headTurn = abs(frame.bones[8].columns.2.x - initial.bones[8].columns.2.x)
        XCTAssertGreaterThan(eyeTurn, headTurn + 0.04)
        for _ in 0..<40 { frame = step(motion, "thinking") }
        XCTAssertGreaterThan(abs(frame.bones[8].columns.2.x), 0.04)
        for _ in 0..<36 { frame = step(motion, "listening") }
        XCTAssertLessThan(abs(frame.bones[12].columns.2.x), 0.07)
        XCTAssertLessThan(abs(frame.bones[13].columns.2.x), 0.07)
    }

    @MainActor func testSpeakingGesturesKeepArmsConnectedAndRelaxAfterSpeech() {
        let motion = makeMotion()
        let idle = step(motion)
        var handTravel: Float = 0, fingerChange: Float = 0, jump: Float = 0
        var frame = idle
        for i in 0..<300 {
            let last = frame
            frame = i < 160 ? step(motion, "speaking", "excited", energy: 0.85) : step(motion)
            for hand in [26, 32] {
                handTravel = max(handTravel, position(frame, hand).y - position(idle, hand).y)
                fingerChange = max(fingerChange, abs(relativeAngle(frame, hand + 1) - relativeAngle(idle, hand + 1)))
                jump = max(jump, distance(position(frame, hand), position(last, hand)))
                for joint in (hand - 2)...hand {
                    let p = position(frame, joint, relativeTo: joints[joint].parent)
                    XCTAssertLessThan(distance(p, joints[joint].rest), 0.0001)
                }
            }
        }
        for hand in [26, 32] {
            XCTAssertLessThan(position(idle, hand).y, 0.94)
            XCTAssertLessThan(position(frame, hand).y, 0.94)
            XCTAssertGreaterThan(abs(position(frame, hand).x), 0.17)
        }
        XCTAssertGreaterThan(handTravel, 0.13)
        XCTAssertGreaterThan(fingerChange, 0.07)
        XCTAssertLessThan(jump, 0.045)
    }

    @MainActor func testOpenJawMovesLowerTeethAndExplosiveConsonantOverridesOverlappingVowel() {
        let motion = makeMotion()
        var frame = step(motion)
        for _ in 0..<12 { frame = step(motion, "speaking", phones: ["V_Open": 1], energy: 0.6) }
        XCTAssertEqual(relativeAngle(frame, 10), 16 * .pi / 180, accuracy: 0.02)
        XCTAssertLessThan(position(frame, 11, relativeTo: 9).y, 1.448)
        for _ in 0..<8 { frame = step(motion, "speaking", phones: ["V_Explosive": 1, "V_Open": 0.7]) }
        XCTAssertLessThan(relativeAngle(frame, 10), 0.02)
        XCTAssertLessThan(frame.morphs["V_Open"] ?? 0, 0.05)
        XCTAssertGreaterThan(frame.morphs["V_Explosive"] ?? 0, 0.94)
        for _ in 0..<24 { frame = step(motion, "listening", phones: ["V_Open": 1], energy: 0.8) }
        XCTAssertLessThan(frame.morphs["V_Explosive"] ?? 0, 0.01)
        XCTAssertLessThan(relativeAngle(frame, 10), 0.01)
    }

    @MainActor func testEmotionBlendsOutAndIntensityLimitsSmile() {
        let motion = makeMotion()
        var frame = step(motion, "listening", "amused")
        for _ in 0..<60 { frame = step(motion, "listening", "amused") }
        let smile = frame.morphs["Mouth_Corner_Pull_L"] ?? 0
        XCTAssertGreaterThan(smile, 0.25)
        frame = step(motion, "listening", "sad")
        XCTAssertGreaterThan(frame.morphs["Mouth_Corner_Pull_L"] ?? 0, smile * 0.7)
        for _ in 0..<60 { frame = step(motion, "listening", "sad") }
        XCTAssertGreaterThan(frame.morphs["Mouth_Corner_Depress_L"] ?? 0, 0.12)
        for _ in 0..<60 { frame = step(motion, "listening", "amused", intensity: 0.2) }
        XCTAssertLessThan(frame.morphs["Mouth_Corner_Pull_L"] ?? 0, smile * 0.4)
    }

    @MainActor func testRelaxedHandsLeaveClearanceForSkirtDuringWeightShift() {
        let motion = makeMotion()
        var minimum: Float = 1
        for i in 0..<540 {
            let frame = i < 240 ? step(motion) : step(motion, "listening", "warm")
            for hand in [26, 32] {
                minimum = min(minimum, abs(position(frame, hand, relativeTo: 1).x))
            }
        }
        // At the hip the dress extends 176 mm either side of centre. The
        // wrist-to-curled-finger envelope needs another 48 mm plus ease.
        XCTAssertGreaterThan(minimum, 0.23)
    }

    @MainActor func testSpeechOnsetAndOffsetDoNotSnapTheSmile() {
        let motion = makeMotion()
        var frame = step(motion)
        for _ in 0..<60 { frame = step(motion, "thinking", "warm") }
        let smile = frame.morphs["Mouth_Corner_Pull_L"] ?? 0
        frame = step(motion, "speaking", "warm", phones: ["V_Open": 0.7])
        XCTAssertGreaterThan(frame.morphs["Mouth_Corner_Pull_L"] ?? 0, smile * 0.8)
        for _ in 0..<36 { frame = step(motion, "speaking", "warm", phones: ["V_Open": 0.7]) }
        let speaking = frame.morphs["Mouth_Corner_Pull_L"] ?? 0
        XCTAssertLessThan(speaking, smile * 0.75)
        frame = step(motion, "idle", "warm")
        XCTAssertLessThan(frame.morphs["Mouth_Corner_Pull_L"] ?? 0, speaking + smile * 0.2)
    }

    @MainActor func testReduceMotionDampsGesturesWhilePreservingArticulation() {
        let motion = makeMotion()
        let idle = step(motion, reduced: true)
        var frame = idle, travel: Float = 0
        for _ in 0..<150 {
            frame = step(motion, "speaking", "excited", phones: ["V_Tight_O": 0.82], energy: 1, reduced: true)
            for hand in [26, 32] { travel = max(travel, distance(position(frame, hand), position(idle, hand))) }
        }
        XCTAssertLessThan(travel, 0.045)
        XCTAssertEqual(frame.morphs["V_Tight_O"] ?? 0, 0.82, accuracy: 0.02)
    }
}

extension YunaMotionTests {
    // Synthetic features isolate the decoder, clock and avatar transforms
    // independently of the optional learned model package.
    private static func motionRow(_ yawRate: Float = 0) -> [Float] {
        [0.3,0,yawRate,1] + Array(repeating: [Float](arrayLiteral: 1,0,0,0.02,1,0), count: 61).flatMap { $0 }
    }

    @MainActor func testOpenANIClockRewindAndCorruptPrediction() throws {
        let source = OpenANIPoseBuffer()
        let row = Self.motionRow()
        let rest = Array(repeating: row, count: 4).flatMap { $0 }
        let channels = Array(OpenANIFace.channels.reversed())
        XCTAssertTrue(source.configure(offsets: Array(repeating: 0, count: 183), faceChannels: channels, rest: rest))
        var body = Array(repeating: row, count: 12).flatMap { $0 }
        let i = 370 + 4 + 8 * 6
        body.replaceSubrange(i..<(i+6), with: [0,1,0,-1,0,0]) // 90° around Z
        var face = [Float](repeating: 0, count: 12*52)
        for t in 0..<12 { face[52*t+34] = Float(t)/12 }
        XCTAssertTrue(source.append(startFrame: 0, body: body, face: face))
        XCTAssertEqual(source.root.x, 0.12, accuracy: 1e-6)
        let halfway = try XCTUnwrap(source.sample(time: 1/60))
        XCTAssertEqual(halfway.displacement.x, 0.015, accuracy: 1e-6)
        XCTAssertEqual(halfway.local[8].angle, .pi/4, accuracy: 1e-5)
        XCTAssertEqual(halfway.face[17], 1/24, accuracy: 1e-6)
        XCTAssertNil(source.sample(time: 0))
        source.rewind(afterFrame: 5)
        XCTAssertEqual(source.lastFrame, 5)
        XCTAssertEqual(source.root.x, 0.06, accuracy: 1e-6)
        let history = try XCTUnwrap(source.bodyHistory)
        XCTAssertEqual(history.count, 1480)
        XCTAssertEqual(history[0], 0.3, accuracy: 1e-5)
        XCTAssertEqual(history[7], 0, accuracy: 1e-6) // Gram-Schmidt removed cross component
        XCTAssertEqual(try XCTUnwrap(source.faceHistory)[34], 2/12, accuracy: 1e-6)
        var corrupt = body
        corrupt[4] = 0
        XCTAssertFalse(source.append(startFrame: 6, body: corrupt, face: face))
        corrupt[4] = .nan
        XCTAssertFalse(source.append(startFrame: 6, body: corrupt, face: face))
        XCTAssertFalse(source.append(startFrame: 5, body: body, face: face))
        XCTAssertEqual(source.root.x, 0.06, accuracy: 1e-6)
        XCTAssertTrue(source.append(startFrame: 6, body: body, face: face))
        XCTAssertEqual(source.root.x, 0.18, accuracy: 1e-6)
        XCTAssertNil(source.sample(time: 0.65))
        source.reset()
        XCTAssertNil(source.sample(time: 0))
        XCTAssertNil(source.bodyHistory)
        XCTAssertEqual(source.root, .zero)
    }

    @MainActor func testWindowJoinPreservesRawHistoryAndDoesNotReapplyOnRepeatedTimestamps() throws {
        let row = Self.motionRow()
        let rest = Array(repeating: row, count: 4).flatMap { $0 }
        let buffer = OpenANIPoseBuffer()
        XCTAssertTrue(buffer.configure(offsets: .init(repeating: 0, count: 183), faceChannels: OpenANIFace.channels, rest: rest))
        let face = [Float](repeating: 0, count: 624)
        let body = Array(repeating: row, count: 12).flatMap { $0 }
        XCTAssertTrue(buffer.append(startFrame: 0, body: body, face: face))
        var second = body
        let angle: Float = 0.12
        for i in 0..<12 {
            let j = 370*i + 4 + 10*6
            second.replaceSubrange(j..<(j+6), with: [cos(angle),sin(angle),0,-sin(angle),cos(angle),0])
        }
        let before = try XCTUnwrap(buffer.sample(time: 11/30))
        XCTAssertTrue(buffer.append(startFrame: 12, body: second, face: face, conditionedHistory: buffer.bodyHistory))
        let first = try XCTUnwrap(buffer.sample(time: 12/30))
        XCTAssertLessThan((first.local[10] * before.local[10].inverse).angle, 0.002)
        let again = try XCTUnwrap(buffer.sample(time: 12/30))
        XCTAssertEqual(first.local[10].vector, again.local[10].vector)
        XCTAssertNil(buffer.sample(time: 10/30))
        let settled = try XCTUnwrap(buffer.sample(time: 21/30))
        XCTAssertEqual(settled.local[10].angle, angle, accuracy: 1e-5)
        buffer.rewind(afterFrame: 12)
        XCTAssertEqual(try XCTUnwrap(buffer.bodyHistory)[3*370+4+10*6+1], sin(angle), accuracy: 1e-5)
        buffer.rewind(afterFrame: 1)
        let padded = try XCTUnwrap(buffer.bodyHistory)
        XCTAssertEqual(padded.count, 1480)
        XCTAssertEqual(padded[3*370], 0.3, accuracy: 1e-5)
        XCTAssertEqual(padded[0], 0, accuracy: 1e-6)
    }

    @MainActor func testGeneratedHipTurnsRemainContinuousWhenAWindowIsReplaced() {
        let actor = makeMotion()
        func draw(_ stream: UInt64, yaw: Float) -> simd_quatf {
            var local = Array(repeating: simd_quatf(real: 1, imag: .zero), count: 61)
            local[0] = simd_quatf(angle: yaw, axis: [0,1,0])
            let pose = OpenANIPose(stream: stream, local: local, displacement: .zero,
                                   face: Array(repeating: 0, count: 52))
            let frame = actor.update(dt: 1/60, phase: "listening", emotion: "calm", visemes: [:],
                                     energy: 0, animation: 3, facial: 3, reduced: false,
                                     context: MotionContext(), openANI: pose)
            return simd_quatf(frame.bones[1])
        }
        for _ in 0..<20 { _ = draw(1, yaw: 0) }
        var before = draw(1, yaw: 0)
        for _ in 0..<42 {
            let after = draw(2, yaw: 0.68)
            XCTAssertLessThan((after * before.inverse).angle, 0.11)
            before = after
        }
        XCTAssertEqual(before.angle, 0.68, accuracy: 0.004)
        XCTAssertEqual(actor.stability.rejected, 0)
    }

    @MainActor func testOpenANIPreviousHeadingAndFaceRelease() throws {
        let buffer = OpenANIPoseBuffer()
        let row = Self.motionRow(0.75)
        XCTAssertTrue(buffer.configure(offsets: Array(repeating: 0,count: 183), faceChannels: OpenANIFace.channels,
                                      rest: Array(repeating: row,count: 4).flatMap { $0 }))
        let body = Array(repeating: row,count: 12).flatMap { $0 }
        var face = [Float](repeating: 0,count: 624)
        for t in 0..<12 { face[t*52+17] = 0.68 }
        XCTAssertTrue(buffer.append(startFrame: 0, body: body, face: face))
        let second = try XCTUnwrap(buffer.sample(time: 1/30))
        XCTAssertEqual(second.displacement.x, 0.01 * (1 + cos(0.025)), accuracy: 1e-6)
        XCTAssertEqual(second.displacement.z, -0.01 * sin(0.025), accuracy: 1e-6)
        XCTAssertEqual(buffer.root.z, 0.3, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(buffer.bodyHistory)[2], 0.75, accuracy: 1e-5)
        let names = joints.map { "CC_Base_" + $0.name }
        let rig = YunaMotion(names: names, parents: joints.map(\.parent), rest: joints.map(\.rest),
                             morphs: ["V_Open","V_Explosive"])
        func tick(_ p: OpenANIPose?) -> Frame {
            rig.update(dt: 1/60, phase: "speaking", emotion: "calm", visemes: ["V_Open":0.15],
                       energy: 0.2, animation: 3, facial: 3, reduced: false, context: MotionContext(), openANI: p)
        }
        for _ in 0..<16 { _ = tick(second) }
        XCTAssertTrue(rig.ownsGeneratedBody)
        XCTAssertTrue(rig.ownsGeneratedFace)
        XCTAssertEqual(tick(second).morphs["V_Open"] ?? 0, 0.68, accuracy: 1e-5)
        let released = tick(nil)
        XCTAssertGreaterThan(released.morphs["V_Open"] ?? 0, 0.4)
        XCTAssertTrue(rig.ownsGeneratedBody)
        for _ in 0..<24 { _ = tick(nil) }
        XCTAssertFalse(rig.ownsGeneratedBody)
        XCTAssertFalse(rig.ownsGeneratedFace)
        XCTAssertEqual(tick(nil).morphs["V_Open"] ?? 0, 0.15, accuracy: 0.001)
        XCTAssertEqual(rig.stability.rejected, 0)
        let quiet = OpenANIPose(stream: 1, local: second.local, displacement: .zero,
                                face: Array(repeating: 0, count: 52))
        _ = tick(quiet)
        XCTAssertTrue(rig.ownsGeneratedBody)
        XCTAssertFalse(rig.ownsGeneratedFace)
    }
}

extension YunaMotionTests {
    @MainActor func testPackedOpenANIFaceCoverageAndArmCalibration() throws {
        #if COMPANION_STANDALONE
        let root = URL(fileURLWithPath: "CompanionAssets/Characters")
        #else
        let root = try XCTUnwrap(ModelFiles.shared.url("CompanionAssets/Characters"))
        #endif
        for name in ["lumine", "ribbon"] {
            let folder = root.appendingPathComponent(name)
            let rig = try JSONDecoder().decode(YunaRig.self, from: Data(contentsOf: folder.appendingPathComponent("Rig.json")))
            let ids = Dictionary(uniqueKeysWithValues: rig.names.enumerated().map { (String($0.element.dropFirst(8)), $0.offset) })
            let base = try Data(contentsOf: folder.appendingPathComponent("Delta.bin"))
            var vertices = try Data(contentsOf: folder.appendingPathComponent("Vertex.bin"))
            let bank = try XCTUnwrap(OpenANIFacialBank(folder: folder, names: rig.morphs,
                                                        vertices: vertices.count / 84, base: base))
            XCTAssertEqual(bank.names.count, rig.morphs.count + 23)
            var covered = Set<String>()
            vertices.withUnsafeMutableBytes { storage in
                bank.install(into: storage)
                bank.deltas.withUnsafeBytes { records in
                    for i in stride(from: 0, to: storage.count, by: 84) {
                        let offset = Int(storage.loadUnaligned(fromByteOffset: i+52, as: UInt32.self))
                        let n = Int(storage.loadUnaligned(fromByteOffset: i+82, as: UInt16.self))
                        guard n > 0 else { continue }
                        guard (offset+n)*8 <= records.count else { XCTFail("invalid morph range"); return }
                        for j in offset..<(offset+n) {
                            let id = Int(records.loadUnaligned(fromByteOffset: j*8+6, as: UInt16.self))
                            guard bank.names.indices.contains(id) else { XCTFail("invalid morph index"); return }
                            covered.insert(bank.names[id])
                        }
                    }
                }
            }
            XCTAssertEqual(covered, Set(bank.names), name)
            let face = OpenANIFace(morphs: bank.names, eyeSpan: 0.07)
            var local = Array(repeating: matrix_identity_float4x4, count: rig.names.count)
            for channel in OpenANIFace.channels.indices {
                var controls = [Float](repeating: 0,count: 52)
                controls[channel] = 1
                if channel == 51 { controls[17] = 0.7 }
                var morphs: [String:Float] = [:]
                local = Array(repeating: matrix_identity_float4x4, count: rig.names.count)
                face.apply(controls, weight: 1, eyes: .zero, gazeLocked: false,
                           morphs: &morphs, locals: &local, index: ids, rest: rig.rest)
                if [1,2,3,4,8,9,10,11].contains(channel) {
                    let eye = try XCTUnwrap(ids[channel < 7 ? "L_Eye" : "R_Eye"])
                    XCTAssertGreaterThan(simd_quatf(local[eye]).angle, 0.12)
                } else if channel == 51 {
                    XCTAssertGreaterThan(morphs["V_Tongue_Out"] ?? 0, 0.5)
                } else {
                    XCTAssertTrue(morphs.contains { covered.contains($0.key) && $0.value > 0.01 },
                                  name + " " + OpenANIFace.channels[channel])
                }
            }
            var retarget = OpenANIRetarget(index: ids, parents: rig.parents, rest: rig.rest, morphs: bank.names)
            let tPose = OpenANIPose(stream: 1, local: Array(repeating: simd_quatf(real: 1,imag: .zero),count: 61),
                                    displacement: .zero, face: Array(repeating: 0,count: 52))
            for _ in 0..<15 {
                local = Array(repeating: matrix_identity_float4x4, count: rig.names.count)
                retarget.advance(tPose, dt: 1/60, driveBody: true, driveFace: false)
                retarget.compose(dt: 1/60, authoredStride: false, locals: &local)
            }
            for i in rig.names.indices where rig.parents[i] >= 0 { local[i] = local[rig.parents[i]] * local[i] }
            for side in ["L_", "R_"] {
                let arm = try XCTUnwrap(ids[side+"Upperarm"])
                let forearm = try XCTUnwrap(ids[side+"Forearm"])
                let direction = simd_quatf(local[arm]).act(normalize(rig.rest[forearm] - rig.rest[arm]))
                XCTAssertGreaterThan(abs(direction.x), 0.99, name)
                XCTAssertLessThan(abs(direction.y), 0.02, name)
            }
        }
    }
}
