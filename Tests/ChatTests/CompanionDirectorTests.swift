import XCTest
import simd
@testable import Veloxity

@MainActor final class CompanionDirectorTests: XCTestCase {
    func testAttentionLeadsBodyAndYieldsToListening() throws {
        for rate in [30, 60, 120] {
            let dt = 1 / Float(rate)
            var entrance = CompanionArrival(variation: 0.8)
            var c = MotionContext(style: .lively)
            var director = MotionDirector(seed: 52)
            var previous: Float = 0
            for tick in 0..<(3 * rate) {
                let phase = tick >= rate && tick < 2 * rate ? "listening" : "idle"
                c.arrival = entrance.advance(dt: dt, context: c, phase: phase, character: .lumine, recent: true)
                let motions = director.advance(dt: dt, phase: phase, emotion: "calm", strength: 1,
                                              level: 0, context: c, reduced: false)
                if tick < rate {
                    XCTAssertTrue(c.arrival?.engaged == true)
                    XCTAssertFalse(motions.contains { $0.action.fullReach || $0.action == .shiftWeight })
                }
                if tick == rate / 2 {
                    let a = try XCTUnwrap(c.arrival)
                    XCTAssertEqual(a.eyes.y, 0, accuracy: 0.001)
                    XCTAssertGreaterThan(abs(a.neck.y), 0.2)
                }
                if tick == rate {
                    let a = try XCTUnwrap(c.arrival)
                    XCTAssertFalse(a.engaged)
                    XCTAssertGreaterThan(a.invitation, a.wrist)
                    XCTAssertGreaterThan(a.smile, 0.12)
                }
                let shift = c.arrival?.support ?? 0
                if tick > 0 { XCTAssertLessThan(abs(shift - previous), 0.11 * dt) }
                previous = shift
                if tick > rate * 3 / 2 { XCTAssertNil(c.arrival) }
            }
        }
        func atGreeting(_ style: MotionStyle, _ recent: Bool) throws -> CompanionArrival.Sample {
            var entrance = CompanionArrival(variation: 0.8)
            for _ in 0..<72 {
                _ = entrance.advance(dt: 1/60, context: MotionContext(style: style), phase: "idle",
                                     character: .lumine, recent: recent)
            }
            return try XCTUnwrap(entrance.advance(dt: 1/60, context: MotionContext(style: style),
                                                phase: "idle", character: .lumine, recent: recent))
        }
        let warm = try atGreeting(.lively, true)
        XCTAssertGreaterThan(warm.smile, try atGreeting(.lively, false).smile)
        XCTAssertGreaterThan(warm.invitation, try atGreeting(.reserved, true).invitation)
    }

    func testLumineGeneratedArrivalListeningAndContact() async throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let data = try Data(contentsOf: CompanionCharacter.lumine.folder(in: root).appendingPathComponent("Vertex.bin"))
        let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 42)
        actor.garment = data.withUnsafeBytes {
            OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest, vertices: $0)
        }
        let live = OpenANIPerformance(seed: 219)
        var entrance = CompanionArrival(variation: 0.8)
        var c = MotionContext(style: .lively, inference: true)
        let names = try ["L_Hand","R_Hand","L_Mid1","R_Mid1","L_Upperarm","R_Upperarm"].map {
            try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + $0))
        }
        var prior = [SIMD3<Float>](repeating: .zero, count: 2), delta = prior
        var peak: Float = 0, gap: Float = 0, travel: Float = 0
        var contacts = 0
        for tick in 0..<288 {
            let phase = tick < 54 || tick >= 100 ? "idle" : "listening"
            if tick == 100 { c.cue([.handsHips]) }
            c.arrival = entrance.advance(dt: 1/60, context: c, phase: phase, character: .lumine, recent: true)
            func advance(_ dt: Float) -> OpenANIPose? {
                live.advance(dt: dt, playback: nil, phase: phase, context: c, intent: nil,
                             garment: actor.garment.values, active: true)
            }
            // Give the serial Core ML worker time without advancing the synthetic display clock.
            if tick % 24 == 1 || tick % 24 == 20 {
                let expected = tick / 24 + (tick % 24 == 1 ? 1 : 2)
                for _ in 0..<1500 {
                    if live.generatedWindows >= expected { break }
                    try await Task.sleep(for: .milliseconds(5))
                    _ = advance(0)
                }
                guard live.generatedWindows >= expected else {
                    return XCTFail("No OpenANI window at tick " + String(tick))
                }
            }
            let pose = advance(1/60)
            let m = actor.update(dt: 1/60, phase: phase, emotion: "calm", visemes: [:], energy: 0,
                                 animation: 3, facial: 3, reduced: false, context: c, openANI: pose).bones
            if tick == 0 {
                XCTAssertEqual(actor.initialArms(m).count, 8)
                live.recordOpening(actor.initialArms(m))
            } else { XCTAssertTrue(actor.ownsGeneratedBody) }
            func point(_ slot: Int) -> SIMD3<Float> {
                let i = names[slot]
                let p = m[i] * SIMD4(rig.rest[i], 1)
                return [p.x,p.y,p.z]
            }
            let progress = actor.strokes.first { $0.action == .handsHips }?.progress ?? 0
            for i in 0..<2 {
                let p = point(i), d = p - prior[i]
                if tick == 0 { XCTAssertGreaterThan(point(i+4).y - p.y, 0.30) }
                if tick > 1 && tick < 100 {
                    peak = max(peak, distance(d,delta[i]))
                    travel += length(d)
                }
                prior[i] = p
                delta[i] = d
                if (0.52...0.64).contains(progress) {
                    let patch = actor.garment.waist[i], surface = patch.posed { m[$0] }
                    gap = max(gap, distance(p + 0.58 * (point(i+2) - p), surface.point + patch.pad * surface.normal))
                    contacts += 1
                }
            }
        }
        print("Lumine arrival",live.generatedWindows,"peak",peak,"travel",travel,"contacts",contacts,"gap",gap)
        XCTAssertLessThan(peak, 0.012)
        XCTAssertGreaterThan(travel, 0.04)
        XCTAssertGreaterThan(contacts, 12)
        XCTAssertLessThan(gap, 0.012)
        XCTAssertEqual(actor.predictions, 0)
    }

    func testVoiceAndActingAreSeparated() throws {
        let line = try XCTUnwrap(YunaDialogue.parse(#"{"motion":"shiftWeight+tilt+tuckHair+smile+bogus","speech":"Hi","emotion":"warm"}"#))
        XCTAssertEqual(line.motion, [.shiftWeight,.tilt,.tuckHair,.smile])
        XCTAssertEqual(line.speech, "Hi")
        XCTAssertTrue(MotionContext.cues(from: "不要揮手").isEmpty)
        XCTAssertNil(YunaDialogue.parse("motion: wave"))
    }

    func testAllControlsAreReachableAndConsentIsFailClosed() {
        for action in MotionAction.allCases {
            for allowed in [false,true] {
                var plan = MotionDirector(seed:43)
                var state = MotionContext(romance:allowed)
                state.audition = true
                state.cue([action])
                var maximum: Float = 0
                for _ in 0...Int(31*action.seconds) {
                    let active = plan.advance(dt:1/30,phase:"speaking",emotion:"warm",strength:1,level:0.5,
                                              context:state,reduced:false)
                    for s in active where s.action == action { maximum = max(maximum,s.weight) }
                }
                XCTAssertEqual(maximum, !allowed && action.intimate ? 0 : 1,accuracy:0.01,action.rawValue)
            }
        }
    }

    func testLayeringAndCancellation() {
        var d = MotionDirector(seed:113)
        var c = MotionContext()
        c.audition = true
        c.cue([.wave,.foldArms,.smile,.nod,.shiftWeight,.track,.leanIn])
        func step() -> [MotionStroke] {
            d.advance(dt:1/60,phase:"idle",emotion:"calm",strength:1,level:0,context:c,reduced:false)
        }
        for _ in 0..<20 { _ = step() }
        let t = step()
        XCTAssertEqual(Set(t.map(\.action)), [.wave,.smile,.nod,.shiftWeight,.track,.leanIn])
        c.cue([.thumbsUp])
        XCTAssertTrue(step().contains(where: { $0.action == .wave }))
        for _ in 0..<24 { _ = step() }
        let next = step().map(\.action)
        XCTAssertTrue(next.contains(.thumbsUp) && next.contains(.shiftWeight))
        XCTAssertFalse(next.contains(.wave))
        c.cue([])
        for _ in 0..<22 { _ = step() }
        XCTAssertTrue(step().isEmpty)
    }

    func testSilenceCannotProposeAnExpressiveAction() {
        for style in MotionStyle.allCases {
            var d = MotionDirector(seed: 56)
            var c = MotionContext(style: style, inference: true)
            c.span = 2.4
            var seen = Set<MotionAction>()
            var previous = Set<MotionAction>(), changes = 0, quiet = 0, longest = 0
            for _ in 0..<3600 {
                let active = d.advance(dt: 1/30, phase: "idle", emotion: "calm", strength: 0,
                                       level: 0, context: c, reduced: false)
                let actions = Set(active.map(\.action))
                XCTAssertLessThanOrEqual(actions.count, 1)
                changes += actions.subtracting(previous).count
                previous = actions
                quiet = active.isEmpty ? quiet + 1 : 0
                longest = max(quiet, longest)
                seen.formUnion(actions)
            }
            print("Quiet profile", style.rawValue, changes, Float(longest)/30)
            XCTAssertLessThanOrEqual(changes, 12)
            XCTAssertGreaterThan(longest, 30 * 10)
            XCTAssertFalse(seen.isEmpty)
            XCTAssertTrue(seen.allSatisfy { $0.region != .hands && !$0.fullReach &&
                ![.stepForward,.stepBack,.sidestep,.hipTurn,.turn,.twist,.turnHead].contains($0) }, String(describing: seen))
        }
    }

    func testCompleteMotionCatalogAndContextRestrictions() {
        let catalog = AutonomousBehaviorScheduler.catalog
        XCTAssertEqual(Set(catalog.keys), Set(MotionAction.allCases))
        XCTAssertTrue(catalog.values.allSatisfy { $0.weight > 0 && $0.contexts.contains(.explicit) })
        let idle = Set(AutonomousBehaviorScheduler.idleActions)
        let expected: Set<MotionAction> = [.straighten,.relax,.tilt,.glance,.shiftWeight,.alternate]
        XCTAssertTrue(idle.isDisjoint(with: [.tuckHair,.brushBangs,.handsHips,.behindBack,.sidestep,.survey,.stepForward]))
        XCTAssertTrue(expected.isSubset(of: idle))
        XCTAssertTrue(idle.isDisjoint(with: [.foldArms,.turn,.turnStep,.lookBack,.dance,.jump,.heart,.blowKiss,.stomp]))
        XCTAssertFalse(catalog[.shoulderRoll]!.contexts.contains(.listening))
        XCTAssertTrue(catalog[.chinRest]!.contexts.contains(.thinking))
        for emotion in CompanionEmotion.allCases {
            let options = AutonomousBehaviorScheduler.gestures(for: emotion)
            XCTAssertTrue(options.contains { catalog[$0]!.contexts.contains(.response) }, emotion.rawValue)
        }
    }

    func testSpontaneousMotionAndReducedMotionRespectTheCurrentContext() {
        var planner = MotionDirector(seed:56)
        var c = MotionContext()
        var actions = Set<MotionAction>()
        var rests = 0
        for _ in 0..<420 {
            let strokes = planner.advance(dt:1/30,phase:"idle",emotion:"calm",strength:0,level:0,context:c,reduced:false)
            actions.formUnion(strokes.map(\.action))
            if strokes.isEmpty { rests += 1 }
        }
        XCTAssertGreaterThan(rests, 30)
        XCTAssertTrue(actions.contains { [.hands,.torso,.legs].contains($0.region) })
        XCTAssertTrue(actions.contains { [.head,.face,.gaze].contains($0.region) })
        XCTAssertTrue(actions.isSubset(of: Set(c.style.idle)))
        c.cue([.jump,.clap])
        for _ in 0..<100 {
            let active = planner.advance(dt:1/30,phase:"speaking",emotion:"excited",strength:1,
                                         level:0.9,context:c,reduced:true)
            XCTAssertFalse(active.contains { [.jump,.clap].contains($0.action) })
        }
    }

    func testEffectOptOutKeepsFaceMotionAndPhonemesIndependent() throws {
        let line = try XCTUnwrap(YunaDialogue.parse(#"{"emotion":"anger","speech":"I am furious!","intensity":1,"confidence":1,"salience":1,"noEffect":true}"#))
        XCTAssertEqual(line.emotionIntent.emotion,.anger)
        XCTAssertTrue(line.emotionIntent.noEffect)
        var face = PerformanceFace()
        for _ in 0..<18 { face.advance(1/60,emotion:.anger,strength:1) }
        var morphs: [String:Float] = ["V_Open":0.71, "Eye_Blink_L":1,"Mouth_Pucker":0.6]
        face.apply(&morphs,speaking:true)
        XCTAssertEqual(morphs["V_Open"],0.71)
        XCTAssertEqual(morphs["Mouth_Pucker"],0.6)
        XCTAssertEqual(morphs["Eye_Blink_L"],1)
        XCTAssertGreaterThan(morphs["Brow_Down_R",default:0],0.55)
        XCTAssertGreaterThan(morphs["Mouth_Corner_Depress_R",default:0],0)
        let previous = face.color
        face.advance(1/60,emotion:.shy,strength:1)
        XCTAssertLessThan(distance(previous,face.color),0.2)
        for _ in 0..<60 { face.advance(1/60,emotion:.shy,strength:1) }
        XCTAssertGreaterThan(face.color.x, 0.9)
    }

    func testExplicitGestureCanInterruptAnotherWithoutAuditionMode() {
        var director = MotionDirector(seed: 91)
        var context = MotionContext()
        func advance() -> [MotionStroke] {
            director.advance(dt: 1/60, phase: "speaking", emotion: "calm", strength: 1,
                             level: 0.3, context: context, reduced: false)
        }
        context.cue([.wave])
        for _ in 0..<16 { _ = advance() }
        XCTAssertTrue(advance().contains { $0.action == .wave })
        context.cue([.thumbsUp])
        for _ in 0..<24 { _ = advance() }
        let actions = advance().map(\.action)
        XCTAssertTrue(actions.contains(.thumbsUp))
        XCTAssertFalse(actions.contains(.wave))
    }

    func testBundledSOMAFusesOnDevice() async throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest)
        var context = MotionContext()
        context.inference = true
        context.audition = true
        context.cue([.wave, .leanIn, .shiftWeight])
        func render(_ dt: Float) {
            _ = actor.update(dt: dt, phase: "speaking", emotion: "warm", visemes: [:],
                             energy: 0.4, animation: 3, facial: 3, reduced: false, context: context)
        }
        render(0)
        for _ in 0..<300 {
            if actor.neuralReady { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard actor.neuralReady else { return XCTFail("Bundled MotionBricks could not load") }
        for _ in 0..<60 {
            render(1/30)
            XCTAssertLessThan(actor.reachError, 0.004)
            if actor.contribution > 0.0001 { break }
            try await Task.sleep(for: .milliseconds(33))
        }
        XCTAssertGreaterThan(actor.predictions, 0)
        XCTAssertGreaterThan(actor.inferenceMS, 0)
        XCTAssertGreaterThan(actor.contribution, 0.0001)
        #if DEBUG
        try await actor.finishInference()
        #endif
    }

    func testSpeechUsesPCMClockAcrossPacketsAndPreservesClosures() throws {
        let rate = 24_000
        let signal = (0..<11_520).map { i in
            (1_920..<7_200).contains(i) ? Float(0.14) * sin(Float(i) * 0.055) : 0
        }
        var whole = YunaSpeechTrack(sampleRate: rate)
        whole.append(signal, phones: nil, emotion: "warm", intensity: 0.7)
        var stream = YunaSpeechTrack(sampleRate: rate)
        stream.append(Array(signal.prefix(5760)), phones: nil, emotion: "warm", intensity: 0.7)
        stream.append(Array(signal.dropFirst(5760)), phones: nil, emotion: "curious", intensity: 0.8, breath: 0.75)
        let attack = try XCTUnwrap(stream.sample(at: 0.09))
        XCTAssertGreaterThan(attack.beat.emphasis, 0.5)
        // Loud audio without a timed phone says nothing about lip shape.
        XCTAssertTrue(attack.mouth.isEmpty)
        XCTAssertNil(attack.lips)
        for t in [0.24, 0.23, 0.25, 0.24] {
            let a = try XCTUnwrap(whole.sample(at: t))
            let b = try XCTUnwrap(stream.sample(at: t))
            XCTAssertEqual(a.beat.level,b.beat.level,accuracy: 0.001)
            XCTAssertLessThan(b.beat.emphasis, 0.05)
            XCTAssertEqual(b.emotion, t < 0.24 ? "warm" : "curious")
        }
        let pause = try XCTUnwrap(stream.sample(at: 0.43))
        XCTAssertTrue(pause.mouth.isEmpty)
        XCTAssertGreaterThan(pause.beat.breath, 0.95)
        XCTAssertEqual(attack.beat.breath, 0)
        XCTAssertEqual(YunaDialogue.Expression.delivery("tender", fallback: .calm), .warm)
        XCTAssertEqual(YunaDialogue.Expression.delivery("hurt", fallback: .calm), .sad)
        XCTAssertEqual(YunaDialogue.Expression.delivery("teasing", fallback: .calm), .amused)
        XCTAssertNil(stream.sample(at: 0.48))
        XCTAssertNil(stream.sample(at: .nan))
        let phones = try XCTUnwrap(YunaVisemeTrack(phones: ["m", "a"], frames: [2_880, 2_880], duration: 0.24))
        stream.append(Array(signal.prefix(5760)), phones: phones, emotion: "warm", intensity: 0.7)
        let stop = try XCTUnwrap(stream.sample(at: 0.54))
        XCTAssertEqual(stop.mouth["V_Explosive"], 1)
        XCTAssertEqual(stop.mouth["V_Open"] ?? 0, 0)
    }

    func testSpeechGraphsAndCancellation() async throws {
        // A deterministic audio probe for graph shape, execution and reset.
        // Speech quality is measured separately with recorded TTS output.
        let pcm = (0..<16_000).map { i in 0.18 * sin(Float(i) * 0.08) }
        let hands = CompanionEMAGE()
        let face = CompanionClaire()
        hands.prepare(samples: pcm, sampleRate: 16_000)
        face.append(pcm, sampleRate: 16_000, start: 0, emotion: "warm", intensity: 0.7)
        for _ in 0..<300 {
            if hands.predictions > 0 && face.predictions > 0 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertGreaterThan(hands.predictions, 0)
        XCTAssertGreaterThan(face.predictions, 0)
        XCTAssertNotNil(hands.pose(at: 0.35))
        let before = hands.predictions
        hands.append(samples: Array(pcm.prefix(3840)), sampleRate: 16_000, start: 1)
        XCTAssertNotNil(hands.pose(at: 0.8), "Preparing the next packet must keep the active pose.")
        for _ in 0..<100 {
            if hands.predictions > before { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNotNil(hands.pose(at: 1.03))
        var shape = [String: Float]()
        face.apply(at: 0.04, dt: 1/30, morphs: &shape)
        XCTAssertNotNil(shape["V_Open"])
        XCTAssertTrue(shape.values.allSatisfy { (0...1).contains($0) })
        hands.cancel()
        face.reset()
        shape.removeAll()
        face.apply(at: 0.06, dt: 1/30, morphs: &shape)
        XCTAssertTrue(shape.isEmpty)
        XCTAssertNil(hands.pose(at: 0.35))
    }

    func testContinuityAtCutsAndBadSamples() {
        let pivot = SIMD3<Float>(0.20, 1.4, 0.06)
        var continuity = CompanionStability(index: ["Head": 0], rest: [pivot])
        func sample(_ angle: Float, _ dt: Float) -> Float {
            let q = simd_quatf(angle: angle, axis: [0,1,0])
            var m = simd_float4x4(q)
            m.columns.3 = SIMD4(pivot - q.act(pivot), 1)
            var pose = [m]
            continuity.advance(&pose, dt: dt)
            XCTAssertEqual(pose[0].determinant, 1, accuracy: 0.0001)
            XCTAssertLessThan(distance(pose[0] * SIMD4(pivot,1), SIMD4(pivot,1)), 0.0001)
            return simd_quatf(pose[0]).angle
        }
        _ = sample(0, 0)
        let first = sample(0.9, 1/60)
        XCTAssertGreaterThan(first, 0)
        XCTAssertLessThan(first, 0.09)
        let coast = sample(.nan, 1/60)
        XCTAssertGreaterThan(coast, first)
        XCTAssertEqual(continuity.rejected, 1)
        var last = coast
        for i in 0..<90 {
            let dt: Float = [1/24,1/120,1/60,1/30][i%4]
            let next = sample(0.9, dt)
            XCTAssertLessThan(abs(next-last), 6.5*dt)
            last = next
        }
        XCTAssertEqual(last, 0.9, accuracy: 0.002)
        _ = sample(.pi - 0.01, 1/60)
        for _ in 0..<50 { _ = sample(.pi - 0.01, 1/30) }
        XCTAssertGreaterThan(sample(-Float.pi+0.01, 1/30), 3.10)
    }

    func testAffectionRequiresConsentAndRespondsToBoundaries() {
        XCTAssertEqual(MotionAffection.infer(from: "不要飛吻"), .boundary)
        var director = MotionDirector(seed: 22)
        var context = MotionContext(style: .lively, rapport: 1, romance: true)
        context.affection = .playful
        func next() -> [MotionAction] {
            director.advance(dt: 1/60, phase: "speaking", emotion: "warm", strength: 0.9,
                             level: 0.2, context: context, reduced: false)
                .filter { $0.weight > 0.01 }.map(\.action)
        }
        let layered = (0..<65).map { _ in next() }
        XCTAssertTrue(layered.contains { $0.contains(.wink) && $0.count > 1 })
        context.affection = .boundary
        context.cue([.blowKiss])
        for _ in 0..<24 { _ = next() }
        for _ in 0..<48 { XCTAssertFalse(next().contains(where: \.intimate)) }
        context.affection = .fond
        context.romance = false
        context.cue([.heart])
        for _ in 0..<60 { XCTAssertFalse(next().contains(where: \.intimate)) }
    }

    func testTimelineRejectsAlternatingSamplesWithoutChangingIntentionalReversal() throws {
        let rotations: [Float] = [0,0,0,0,0.01,0.05,0.01,0.05,0.01,0.02,0.03,0.04,0.04,0.04,0.04,0.04,0.04,0.04]
        let frames: [CompanionSOMA.Frame] = rotations.enumerated().map { i, angle in
            let q = simd_quatf(angle: angle, axis: [0,1,0])
            let v = simd_quatf(angle: 0.05 * Float(min(i, 17-i)), axis: [1,0,0])
            return .init(rotations: [i.isMultiple(of:2) ? q : simd_quatf(vector: -q.vector), v],
                         offset: [Float(i)*0.001,0,0], contact: [0,1])
        }
        var stream = CompanionSOMA.Timeline()
        XCTAssertTrue(stream.enqueue(frames, origin:0, now:0, joints:[0,1]))
        for i in 1..<18 {
            let frame = try XCTUnwrap(stream.play(at:Double(i)/30,joints:[0,1]))
            let expected: Float = (4...8).contains(i) ? 0.01 : rotations[i]
            XCTAssertEqual(frame.rotations[0].act([0,0,1]).x, sin(expected), accuracy:0.00001)
            XCTAssertEqual(frame.rotations[1].vector, frames[i].rotations[1].vector)
            XCTAssertEqual(frame.offset, frames[i].offset)
            XCTAssertEqual(frame.contact, frames[i].contact)
        }
    }

    func testTimelineUsesPresentationTimeAcrossRenderRatesAndRejectsInvalidForecasts() throws {
        func frame(_ i: Int) -> CompanionSOMA.Frame {
            let q = simd_quatf(angle: Float(i)*0.02, axis: [0,1,0])
            return .init(rotations: [q], offset: [0,0,Float(i)*0.002], contact:[1,1])
        }
        let horizon = (0..<18).map(frame)
        for rate in [24,30,60,90,120] {
            var line = CompanionSOMA.Timeline()
            XCTAssertTrue(line.enqueue(horizon,origin:0,now:0.085,joints:[0]))
            XCTAssertNil(line.play(at:0.10,joints:[0]))
            var corrupt = horizon
            corrupt[12] = .init(rotations:[simd_quatf(vector:[0,0,0,0])], offset:.zero, contact:.zero)
            XCTAssertFalse(line.enqueue(corrupt,origin:0.1,now:0.2,joints:[0]))
            XCTAssertFalse(line.enqueue(horizon,origin:0,now:0.23,joints:[0]))
            XCTAssertEqual(line.diagnostics.rejected,2)
            for tick in 0...rate {
                let t = Double(tick)/Double(rate)
                guard t >= 4.0/30 && t <= 17.0/30 else { continue }
                let result = try XCTUnwrap(line.play(at:t,joints:[0]))
                XCTAssertEqual(result.rotations[0].act([0,0,1]).x, sin(0.6*Float(t)), accuracy:0.00001)
                XCTAssertEqual(result.offset.z, 0.06*Float(t), accuracy:0.00001)
            }
            XCTAssertEqual(line.diagnostics.underruns,0)
        }
    }

    func testTimelineDoesNotSpendAnEntireSeamErrorInTwoFrames() throws {
        func block(_ yaw: Float) -> [CompanionSOMA.Frame] {
            (0..<18).map { n in
                let q = simd_quatf(angle:yaw + Float(n)*0.01,axis:[0,1,0])
                return .init(rotations:[n.isMultiple(of:2) ? q : simd_quatf(vector:-q.vector)],
                             offset:[yaw*0.01,0,0], contact:[1,1])
            }
        }
        var line = CompanionSOMA.Timeline()
        XCTAssertTrue(line.enqueue(block(0),origin:0,now:0,joints:[0]))
        // A late prediction overlaps two intervals of the prior forecast.
        XCTAssertTrue(line.enqueue(block(0.85),origin:10.0/30,now:14.0/30,joints:[0]))
        var last: simd_quatf?
        for n in 14...27 {
            let sample = try XCTUnwrap(line.play(at:Double(n)/30,joints:[0]))
            if let last {
                let delta = sample.rotations[0]*last.inverse
                let arc = 2 * atan2(length(delta.imag),abs(delta.real))
                XCTAssertLessThan(arc,0.16)
                if n == 16 { XCTAssertEqual(arc,0.01,accuracy:0.012) }
            }
            last = sample.rotations[0]
        }
        XCTAssertEqual(try XCTUnwrap(last).act([0,0,1]).x,sin(1.02),accuracy:0.0001)
    }

    func testClapMeetsAtThePalmsAndReboundsOnEveryRig() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        for look in CompanionCharacter.installed {
            let rig = try YunaRig.read(root,character:look)
            func bone(_ name: String) throws -> Int {
                try XCTUnwrap(rig.names.firstIndex(of:"CC_Base_" + name))
            }
            let left = try bone("L_Hand"), right = try bone("R_Hand")
            let lm = try bone("L_Mid1"), rm = try bone("R_Mid1")
            let li = try bone("L_Index1"), ri = try bone("R_Index1")
            let lp = try bone("L_Pinky1"), rp = try bone("R_Pinky1")
            let width = distance(rig.rest[li],rig.rest[lp])
            for hz in [24,30,60,120] {
                let label = "\(look) \(hz) Hz"
                let actor = YunaMotion(names:rig.names,parents:rig.parents,rest:rig.rest)
                var context = MotionContext()
                context.audition = true
                context.cue([.clap])
                var previous: (SIMD3<Float>,SIMD3<Float>)?
                var hits = 0, rebounds = 0
                var touching = false
                var heights: [Float] = []
                let dt = 1 / Float(hz)
                for _ in 0..<(hz * 2) {
                    let pose = actor.update(dt:dt,phase:"idle",emotion:"calm",visemes:[:],energy:0,
                                            animation:3,facial:3,reduced:false,context:context)
                    func point(_ i: Int) -> SIMD3<Float> {
                        let p = pose.bones[i] * SIMD4(rig.rest[i],1)
                        return SIMD3(p.x,p.y,p.z)
                    }
                    let l = point(left), r = point(right)
                    if let previous {
                        let speed = max(distance(l,previous.0),distance(r,previous.1)) / dt
                        XCTAssertLessThan(speed,2.5,label)
                    }
                    previous = (l,r)
                    // Measure the opposed pads, not just proximity of wrists or fingertips.
                    let a = point(lm) - l, b = point(rm) - r
                    let delta = (l + 0.68 * a) - (r + 0.68 * b)
                    let gap = length(delta) / width
                    XCTAssertGreaterThan(gap,0.78,label)
                    if gap < 1.06 && !touching {
                        let nl = normalize(cross(a,point(li) - point(lp)))
                        let nr = normalize(cross(point(ri) - point(rp),b))
                        XCTAssertLessThan(dot(nl,nr),-0.96,label)
                        XCTAssertGreaterThan(dot(normalize(delta),nr),0.95,label)
                        heights.append((l.y + r.y) * 0.5)
                        hits += 1
                        touching = true
                    } else if touching && gap > 3 {
                        rebounds += 1
                        touching = false
                    }
                }
                XCTAssertEqual(hits,3,label)
                XCTAssertEqual(rebounds,3,label)
                XCTAssertGreaterThan((heights.max() ?? 0) - (heights.min() ?? 0),0.008,label)
            }
        }
    }

    func testInstalledMotionRigs() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        for look in CompanionCharacter.installed {
            let rig = try YunaRig.read(root,character:look)
            for name in ["Eye_Blink_R","Eye_Squint_Inner_L","Brow_Raise_Outer_R","Cheek_Puff","Mouth_Pucker"] {
                XCTAssertTrue(rig.morphs.contains(name),"\(look) \(name)")
            }
            let actor = YunaMotion(names:rig.names,parents:rig.parents,rest:rig.rest)
            var context = MotionContext()
            context.audition = true
            for group: [MotionAction] in [[.smile,.wave,.nod,.stepForward],[.spin,.leanIn],[.jump,.cheer],[.squat,.clap]] {
                context.cue(group)
                for i in 0..<75 {
                    let pose = actor.update(dt: 1/30,phase:"speaking",emotion:"curious",visemes:["V_Open":0.35],
                                            energy:0.32,animation:3,facial:3,reduced:false,context:context)
                    XCTAssertTrue(pose.morphs.values.allSatisfy { (0...1).contains($0) })
                    XCTAssertTrue(pose.bones.allSatisfy { abs($0.determinant-1) < 0.005 })
                    XCTAssertLessThan(actor.reachError,0.004,"\(look) \(group) frame \(i)")
                }
            }
        }
    }
}
