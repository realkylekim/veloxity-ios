import XCTest
import simd
@testable import Veloxity

@MainActor final class CompanionQuietTests: XCTestCase {
    func testListenerUsesContentOnceAcrossTranscriptRevisions() {
        for (text, expected) in [("我同意", MotionAction.nod), ("你覺得呢？", .tilt),
                                  ("我好難過", .leanIn), ("I passed!", .smile)] {
            var director = MotionDirector(seed: 28)
            var context = MotionContext()
            var turn = MotionListeningTurn()
            var starts: [MotionAction] = []
            var last = Set<MotionAction>()
            for frame in 0..<75 {
                if frame < 30 { turn.observe(text, final:frame == 29, context:&context) }
                let phase = frame < 30 ? "listening" : "thinking"
                let cues = director.advance(dt:1/30,phase:phase,emotion:"calm",strength:0,
                                            level:0.4,context:context,reduced:false)
                let actions = Set(cues.map(\.action))
                starts += actions.subtracting(last)
                last = actions
            }
            XCTAssertEqual(context.listenerRevision,1)
            XCTAssertEqual(starts,[expected])
        }
        XCTAssertEqual(MotionListenerIntent.infer(from:"我不同意"), .neutral)
        XCTAssertEqual(MotionListenerIntent.infer(from:"I did not win"), .neutral)
        #if !COMPANION_STANDALONE
        XCTAssertEqual(YunaDialogue.speechGestures(from:"舉例來說"),[.explain])
        XCTAssertEqual(YunaDialogue.speechGestures(from:"",intent:.question),[.palmsUp,.tilt])
        XCTAssertTrue(YunaDialogue.speechGestures(from:"It's Wednesday.").isEmpty)
        XCTAssertTrue(YunaDialogue.speechGestures(from:"我同意",intent:.reading).isEmpty)
        #endif
    }

    func testNewPhraseDiscardsUnspentProposalsAndCloseUpKeepsTheHeadCue() {
        for cancel in [false, true] {
            var director = MotionDirector(seed: 37)
            var context = MotionContext()
            context.span = 0.56
            context.cue([.palmsUp], suggested:true)
            var actions = Set<MotionAction>()
            for i in 0..<18 {
                if cancel && i == 2 { context.sentenceRevision += 1 }
                context.beat = SpeechBeat(level:0.46,emphasis:0)
                let cues = director.advance(dt:1/30,phase:"speaking",emotion:"calm",strength:0.15,
                                            level:0.46,context:context,reduced:false)
                actions.formUnion(cues.map(\.action))
                XCTAssertFalse(director.modelRequested)
                XCTAssertEqual(director.audioWeight,0)
            }
            XCTAssertEqual(actions,cancel ? [] : [.tilt])
            if !cancel {
                XCTAssertTrue(director.diagnostics.decisions.contains { $0.action == .palmsUp && $0.reason == "framing" })
            }
        }
    }

    func testGestureStrengthAndFrequencyReflectPersonalityAndHistory() {
        func measure(_ style: MotionStyle, emotion: String) -> (Float, Int) {
            var director = MotionDirector(seed: 119)
            var context = MotionContext(style:style)
            var peak: Float = 0
            var count = 0
            var previous = Set<MotionAction>()
            for i in 0..<1200 {
                if i.isMultiple(of:30) { context.cue([i.isMultiple(of:60) ? .explain : .palmsUp],suggested:true) }
                context.beat = SpeechBeat(level:0.56,emphasis:i % 12 == 9 ? 0.9 : 0)
                let strokes = director.advance(dt:1/30,phase:"speaking",emotion:emotion,strength:0.9,
                                               level:0.56,context:context,reduced:false)
                let hand = strokes.first { $0.action.region == .hands }
                let current = Set(strokes.filter { $0.weight >= 0.05 }.map(\.action))
                count += current.subtracting(previous).count
                previous = current
                peak = max(peak, hand?.weight ?? 0)
            }
            return (peak, count)
        }
        let reserved = measure(.reserved,emotion:"calm")
        let lively = measure(.lively,emotion:"calm")
        let excited = measure(.lively,emotion:"excited")
        XCTAssertGreaterThan(reserved.1, 4)
        XCTAssertGreaterThan(lively.0, reserved.0)
        XCTAssertGreaterThan(excited.0, lively.0)
        XCTAssertGreaterThan(excited.1, reserved.1)
    }

    func testPhaseFlickerAndBackgroundNoiseDoNotSupplySemanticCues() {
        var director = MotionDirector(seed: 11)
        var context = MotionContext(style:.lively)
        context.inference = true
        for i in 0..<240 {
            let phase = i < 60 && (i / 2).isMultiple(of: 2) ? "speaking" : "listening"
            if i >= 120 { context.beat = .init(level:0.25, emphasis:i % 8 == 0 ? 1 : 0, breath:1) }
            let strokes = director.advance(dt:1/30,phase:phase,emotion:"calm",strength:0,
                                           level:i % 8 == 0 ? 0.9 : 0.1,context:context,reduced:false)
            if i < 60 { XCTAssertTrue(strokes.isEmpty) }
            XCTAssertFalse(strokes.contains { [.wave,.jump,.cheer,.nod].contains($0.action) })
        }
        XCTAssertTrue(director.diagnostics.decisions.isEmpty)
        for greeting in ["你好", "hello", "再見", "bye", "太棒了", "well done"] {
            XCTAssertTrue(MotionContext.cues(from:greeting).isEmpty)
        }
    }

    func testHeldPeakDoesNotDelayASemanticGestureUntilTheNextAccent() throws {
        for fps in [24, 60, 120] {
            var director = MotionDirector(seed: 11)
            var context = MotionContext(style:.lively)
            context.cue([.explain], suggested:true)
            var firstFrame: Int?
            for frame in 0..<(fps * 2) {
                // The phrase is heard while the meter is already high.
                let high = frame < fps / 2 || frame >= fps
                context.beat = SpeechBeat(level:0.9, emphasis:high ? 1 : 0)
                let strokes = director.advance(dt:1/Float(fps),phase:"speaking",emotion:"warm",
                                               strength:0.92,level:0.9,context:context,reduced:false)
                if strokes.contains(where: { $0.action == .explain }) {
                    firstFrame = frame
                    break
                }
            }
            XCTAssertLessThan(Float(try XCTUnwrap(firstFrame)) / Float(fps), 0.35)
            XCTAssertEqual(director.diagnostics.decisions.filter(\.scheduled).map(\.reason), ["phrase"])
        }
    }

    func testRepeatedProposalsOnlyDriveApprovedSpeechAndLeaveHolds() {
        var director = MotionDirector(seed:20)
        var context = MotionContext(style:.lively)
        var last = [MotionAction: Int]()
        var peak: Float = 0
        var hands = 0, holds = 0
        var previous: MotionAction?
        for i in 0..<1200 {
            if i.isMultiple(of:30) {
                context.cue([i.isMultiple(of:60) ? .explain : .palmsUp, .dance],suggested:true)
            }
            context.beat = SpeechBeat(level:0.9, emphasis:i % 8 < 3 ? 1 : 0)
            let strokes = director.advance(dt:1/30,phase:"speaking",emotion:"excited",strength:1,
                                           level:0.9,context:context,reduced:false)
            let physical = strokes.filter { [.hands,.torso,.legs].contains($0.action.region) }
            if physical.count > 1 || strokes.contains(where: { $0.action.expansive }) {
                return XCTFail("Incompatible automatic gestures at frame \(i)")
            }
            guard let gesture = physical.first ?? strokes.first else {
                holds += 1
                previous = nil
                if director.modelRequested || director.audioWeight > 0 { return XCTFail("Unowned motion") }
                continue
            }
            if gesture.action.region == .hands {
                XCTAssertTrue(director.modelRequested)
                peak = max(peak,director.audioWeight)
                if previous != gesture.action {
                    let action = gesture.action
                    hands += 1
                    XCTAssertGreaterThanOrEqual(i - (last[action] ?? -1000),Int(action.seconds * 30 / 1.18) - 1)
                    last[action] = i
                }
            }
            previous = gesture.action
        }
        XCTAssertTrue((3...18).contains(hands))
        XCTAssertGreaterThan(holds, 90)
        XCTAssertGreaterThan(peak, 0.25)
        XCTAssertEqual(director.diagnostics.decisions.count, 48)
        XCTAssertTrue(director.diagnostics.decisions.contains { $0.reason == "context" && $0.action == .dance })
    }

    func testInteractionCannotStealExplicitIntentOrQueueAStaleResponse() {
        var director = MotionDirector(seed:71)
        var context = MotionContext()
        func frame() -> [MotionStroke] {
            director.advance(dt:1/60,phase:"idle",emotion:"calm",strength:0,
                             level:0,context:context,reduced:false)
        }
        context.cue([.clap])
        _ = frame()
        context.react(to:.thumbsUp)
        for _ in 0..<42 { _ = frame() }
        XCTAssertTrue(frame().contains { $0.action == .clap && $0.weight > 0.95 })
        for _ in 0..<300 { XCTAssertFalse(frame().contains { $0.action == .thumbsUp }) }

        var other = MotionDirector(seed:71)
        context.react(to:.smile)
        var responses = 0
        var wasActive = false
        for _ in 0..<480 {
            context.react(to:.smile)
            let next = other.advance(dt:1/60,phase:"idle",emotion:"calm",strength:0,
                                     level:0,context:context,reduced:false)
            if !next.isEmpty && !wasActive { responses += 1 }
            wasActive = !next.isEmpty
        }
        XCTAssertEqual(responses,1)
    }

    func testQuietSpeechAndLiveListeningHaveVarietyAndIrregularRests() {
        for phase in ["listening", "speaking"] {
            var director = MotionDirector(seed:183)
            var context = MotionContext(style:.graceful)
            context.inference = true
            context.beat = .init(level:0.08, emphasis:0.03)
            var last = Set<MotionAction>(), actions = Set<MotionAction>()
            var starts: [Int] = [], rests = 0
            for i in 0..<900 {
                let strokes = director.advance(dt:1/30,phase:phase,emotion:"calm",strength:0,
                                               level:0.08,context:context,reduced:false)
                let current = Set(strokes.filter { $0.weight >= 0.05 }.map(\.action))
                if !current.subtracting(last).isEmpty { starts.append(i) }
                if current.isEmpty { rests += 1 }
                actions.formUnion(current)
                last = current
            }
            XCTAssertGreaterThanOrEqual(actions.count, 3, phase)
            XCTAssertFalse(actions.contains(where: \.expansive))
            XCTAssertGreaterThan(rests, 90)
            XCTAssertGreaterThan(Set(zip(starts.dropFirst(),starts).map(-)).count, 1)
            let trace = director.diagnostics
            XCTAssertEqual(trace.observedSeconds, 30, accuracy:0.01)
            XCTAssertEqual(trace.scheduledPerMinute, trace.smallPerMinute + trace.mediumPerMinute, accuracy:0.01)
            XCTAssertGreaterThan(trace.smallPerMinute, 0)
            XCTAssertEqual(trace.largePerMinute, 0)
            XCTAssertTrue(trace.decisions.allSatisfy { $0.score.isFinite && !$0.reason.isEmpty })
        }
    }

    func testOneNeutralReplyCanGestureOnSeveralHeardClauses() {
        var director = MotionDirector(seed:183)
        var context = MotionContext()
        context.sentenceRevision = 1
        context.confidence = 0.02
        context.beat = .init(level:0.035)
        let phrases: [MotionPhrase] = [.answer,.question,.agreement,.denial,.explanation,.joke,.thinking,.support]
        var choices = Set<MotionAction>()
        for phrase in phrases {
            context.phrase = phrase
            context.phraseRevision += 1
            for _ in 0..<90 {
                let strokes = director.advance(dt:1/30,phase:"speaking",emotion:"calm",strength:0,
                                               level:0.035,context:context,reduced:false)
                choices.formUnion(strokes.filter { $0.weight > 0.05 }.map(\.action))
            }
        }
        XCTAssertGreaterThanOrEqual(choices.count, 5)
        XCTAssertFalse(choices.isDisjoint(with: [.explain,.palmsUp,.point]))
        XCTAssertFalse(choices.isDisjoint(with: [.tilt,.raiseBrow,.curiousLook]))
        XCTAssertFalse(choices.contains(where: \.expansive))
        XCTAssertEqual(context.sentenceRevision, 1)
        XCTAssertGreaterThanOrEqual(director.diagnostics.decisions.filter { $0.scheduled && $0.reason == "phrase" }.count, 5)
    }

    func testWeakAffectAndStrongPerformanceUseDistinctTiers() {
        for strength: Float in [0.08, 1] {
            var director = MotionDirector(seed:18)
            var context = MotionContext(style:.lively)
            context.performing = .excitement
            context.performanceStrength = strength
            for _ in 0..<18 {
                _ = director.advance(dt:1/30,phase:"speaking",emotion:"excited",strength:strength,
                                     level:0,context:context,reduced:false)
            }
            let choices = director.diagnostics.decisions
            XCTAssertTrue(choices.contains { $0.tier == .large && $0.scheduled == (strength > 0.5) })
            XCTAssertEqual(choices.filter(\.scheduled).map(\.tier), [strength > 0.5 ? .large : .small])
            XCTAssertTrue(choices.filter(\.scheduled).allSatisfy { $0.score >= $0.threshold })
        }
    }

    func testScoringRespectsThePosedHandsAndUsesAnAlternativeUnderExplicitOwnership() throws {
        func trial(height: Float, explicit: Bool) -> [MotionDecision] {
            var director = MotionDirector(seed:53)
            director.feedback.hands = .init(repeating:height)
            var context = MotionContext()
            if explicit { context.cue([.wave]) }
            for i in 0..<18 {
                if i == 2 { context.cue([.explain,.tilt],suggested:true) }
                _ = director.advance(dt:1/30,phase:"speaking",emotion:"calm",strength:0,
                                     level:0.1,context:context,reduced:false)
            }
            return director.diagnostics.decisions
        }
        let ready = try XCTUnwrap(trial(height:0.52,explicit:false).first { $0.action == .explain })
        let far = try XCTUnwrap(trial(height:-0.5,explicit:false).first { $0.action == .explain })
        XCTAssertGreaterThan(ready.score, far.score)
        let busy = trial(height:0.52,explicit:true)
        XCTAssertTrue(busy.contains { $0.action == .explain && $0.reason == "explicit" })
        XCTAssertTrue(busy.contains { $0.action == .tilt && $0.scheduled })
    }

    func testPresenceContinuesAcrossHoldsSpeechAndChangesOfFocus() throws {
        let assets = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(assets,character:.lumine)
        let motion = YunaMotion(names:rig.names,parents:rig.parents,rest:rig.rest,seed:56)
        var context = MotionContext()
        // Isolate the analytic layers. YunaRuntimeTests checks live model contributions.
        context.inference = false
        let indices = try ["Hip","L_Foot","R_Foot","L_Hand","R_Hand","Head","Spine02"].map { name in
            try XCTUnwrap(rig.names.firstIndex(of:"CC_Base_" + name))
        }
        var origin: [SIMD3<Float>] = [], previous: [SIMD3<Float>] = []
        var travel = [Float](repeating:0,count:indices.count)
        var peak: Float = 0
        var eyes = [Float](), chest = [Float]()
        var blinks = [Float](repeating:0,count:3)
        let eye = try XCTUnwrap(rig.names.firstIndex(of:"CC_Base_L_Eye"))
        let phaseFrames = 24 * 10
        var previousContact = SIMD2<Float>(repeating: 1)
        var slip: Float = 0
        for i in 0..<(3 * phaseFrames) {
            let phase = i < phaseFrames ? "idle" : i < 2 * phaseFrames ? "listening" : "speaking"
            let level: Float = i % 12 < 4 ? 0.4 : 0.08
            context.beat = phase == "speaking" ? SpeechBeat(level:level,emphasis:level*2) : nil
            if i == phaseFrames + 15 { context.listenerIntent = .question; context.listenerRevision += 1 }
            if i == 2 * phaseFrames + 12 { context.cue([.explain],suggested:true) }
            let pose = motion.update(dt:1/24,phase:phase,emotion:"calm",visemes:[:],energy:level,
                                     animation:3,facial:3,reduced:false,intensity:0,
                                     context:context)
            let points = indices.map { index -> SIMD3<Float> in
                let p = pose.bones[index] * SIMD4(rig.rest[index],1)
                return SIMD3(p.x,p.y,p.z)
            }
            if origin.isEmpty { origin = points; previous = points }
            for j in indices.indices {
                travel[j] = max(travel[j],distance(points[j],origin[j]))
                peak = max(peak,distance(points[j],previous[j])*24)
            }
            if phase == "speaking" {
                eyes.append(pose.bones[eye].columns.2.x)
                chest.append(points[6].y)
            }
            for foot in 0..<2 where previousContact[foot] == 1 && motion.contact[foot] == 1 {
                slip = max(slip,distance(points[foot+1],previous[foot+1]))
            }
            previousContact = motion.contact
            blinks[i/phaseFrames] = max(blinks[i/phaseFrames],pose.morphs["Eye_Blink_L"] ?? 0)
            previous = points
        }
        XCTAssertTrue(blinks.allSatisfy { $0 > 0.9 })
        XCTAssertGreaterThan((chest.max() ?? 0) - (chest.min() ?? 0),0.0002)
        XCTAssertGreaterThan((eyes.max() ?? 0) - (eyes.min() ?? 0),0.01)
        XCTAssertGreaterThan(travel[0],0.004)
        XCTAssertLessThan(travel[0],0.06)
        XCTAssertLessThan(slip,0.001)
        XCTAssertGreaterThan(max(travel[3],travel[4]),0.15)
        XCTAssertLessThan(peak,3.2)
        XCTAssertEqual(motion.stability.rejected,0)
    }
}
