import UIKit
import SwiftUI
import Combine
import Metal
import XCTest
import simd
@testable import Veloxity

@MainActor final class YunaRuntimeTests: XCTestCase {
    func testRelaxedArmsAcrossOutfits() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        for look in CompanionCharacter.installed {
            let rig = try YunaRig.read(root, character: look)
            let data = try Data(contentsOf: look.folder(in: root).appendingPathComponent("Vertex.bin"))
            let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 56)
            actor.garment = data.withUnsafeBytes {
                OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest, vertices: $0)
            }
            for frame in 0..<120 {
                let sample = actor.update(dt: 1/60, phase: "idle", emotion: "calm", visemes: [:],
                    energy: 0, animation: 3, facial: 3, reduced: false, context: MotionContext(inference: true))
                guard frame == 0 || frame == 119 else { continue }
                for side in ["L_", "R_"] {
                    let points = try ["Upperarm","Forearm","Hand","Mid1"].map { name -> SIMD3<Float> in
                        let i = try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + side + name))
                        let p = sample.bones[i] * SIMD4(rig.rest[i], 1)
                        return [p.x,p.y,p.z]
                    }
                    let down = normalize(points[2] - points[0])
                    print("ArmFit",look.id,frame,side,points[2],down)
                    XCTAssertLessThan(abs(down.x), 0.39, look.id)
                    XCTAssertLessThan(down.y, -0.87, look.id)
                    XCTAssertLessThan(points[3].y, points[2].y)
                }
            }
        }
    }

    func testGeneratedIdleArmContinuity() async throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let vertices = try Data(contentsOf: CompanionCharacter.lumine.folder(in: root).appendingPathComponent("Vertex.bin"))
        let surface = try ArmSurfaceProbe(root: root, rig: rig, data: vertices)
        let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 56)
        let profile = vertices.withUnsafeBytes {
            OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest, vertices: $0)
        }
        XCTAssertTrue(profile.present)
        actor.garment = profile
        let hands = try ["CC_Base_L_Hand", "CC_Base_R_Hand"].map { name in try XCTUnwrap(rig.names.firstIndex(of: name)) }
        let models = OpenANIModels()
        let meta = try await models.load(XCTUnwrap(ModelFiles.shared.url("CompanionAssets/OpenANI")))
        let buffer = OpenANIPoseBuffer()
        let raw = OpenANIPoseBuffer()
        XCTAssertTrue(raw.configure(offsets: meta.offsets, faceChannels: meta.faceChannels, rest: meta.rest))
        XCTAssertTrue(buffer.configure(offsets: meta.offsets, faceChannels: meta.faceChannels, rest: meta.rest))
        let audio = OpenANIAudioBuffer()
        var goal = OpenANISteering()
        var last = [SIMD3<Float>](repeating: .zero, count: 2), delta = last
        var peak: Float = 0, travel: Float = 0
        var maxima = [String: SIMD3<Float>]()
        var prior = [String: SIMD3<Float>](), steps = prior
        var display = 0
        func observe(_ stage: String, _ id: Int, _ wrist: SIMD3<Float>) {
            let key = stage + String(id)
            let d = wrist - (prior[key] ?? wrist)
            let dd = distance(steps[key] ?? d, d)
            if display > 40 {
                let values = SIMD3(wrist.y, length(d), dd)
                maxima[stage] = simd_max(maxima[stage] ?? values, values)
            }
            prior[key] = wrist
            steps[key] = d
        }
        let hip = try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_Hip"))
        actor.inspect = { stage, locals in
            guard [.target,.retarget,.neural,.limits,.legs,.contact,.hands,.submit].contains(stage) else { return }
            for (id, hand) in hands.enumerated() {
                var p = SIMD4(rig.rest[hand], 1)
                var i = hand
                while i >= 0 { p = locals[i] * p; i = rig.parents[i] }
                let relative = p - locals[hip] * SIMD4(rig.rest[hip],1)
                observe(stage.rawValue, id, SIMD3(relative.x,relative.y,relative.z))
            }
        }
        for window in 0..<24 {
            let base = buffer.root
            let history = buffer.bodyHistory ?? meta.rest
            let request = OpenANIRequest(first: window * 12, voiceFrame: nil, history: history,
                faceHistory: Array(repeating: meta.faceMean, count: 4).flatMap { $0 },
                garment: profile.values, anchor: [sin(base.z), 1 - cos(base.z), 3 * base.x, 3 * base.y],
                command: goal.command(base), cue: [0,0], style: 54, gesture: 0, listening: false, seed: UInt64(219 + window * 12))
            let result = try await models.generate(request, audio: audio)
            XCTAssertTrue(raw.append(startFrame: window * 12, body: result.body, face: result.face))
            XCTAssertTrue(buffer.append(startFrame: window * 12, body: result.body, face: result.face, conditionedHistory: history))
            for tick in (window == 0 ? 0 : window * 24 - 1)...(window * 24 + 22) {
                let pose = try XCTUnwrap(buffer.sample(time: Double(tick) / 60))
                display = tick
                let decoded = try XCTUnwrap(raw.sample(time: Double(tick) / 60))
                for (stage, pose) in [("model",decoded),("aligned",pose)] {
                    for (side, base) in [9,31].enumerated() {
                        var q = pose.local[0], p = SIMD3<Float>.zero
                        for j in [1,2,3,4,5,base,base+1,base+2,base+3] {
                            let k = 3 * j
                            p += q.act([meta.offsets[k],meta.offsets[k+1],meta.offsets[k+2]])
                            q = simd_normalize(q * pose.local[j])
                        }
                        observe(stage, side, p)
                    }
                }
                let palette = actor.update(dt: 1/60, phase: "idle", emotion: "calm", visemes: [:],
                    energy: 0, animation: 3, facial: 3, reduced: false, context: MotionContext(inference: true), openANI: pose)
                if tick < 96 { try surface.verify(palette.bones, dt: 1/60) }
                for (i, hand) in hands.enumerated() {
                    let p = palette.bones[hand] * SIMD4(rig.rest[hand], 1)
                    let here = SIMD3(p.x, p.y, p.z)
                    let step = here - last[i]
                    if tick > 40 {
                        let change = distance(step, delta[i])
                        peak = max(peak, change)
                        travel += length(step)
                    }
                    last[i] = here
                    delta[i] = step
                }
            }
        }
        print("ArmSurface", surface.frames, surface.worst)
        XCTAssertEqual(surface.frames, 96)
        XCTAssertLessThan(surface.worst, 1e-5)
        for k in maxima.keys.sorted() { print("ArmStage", k, maxima[k]!) }
        XCTAssertLessThan(try XCTUnwrap(maxima["submit"]).x, -0.05)
        XCTAssertLessThan(try XCTUnwrap(maxima["aligned"]).z, try XCTUnwrap(maxima["model"]).z)
        XCTAssertEqual(maxima["submit"], maxima["hands"])
        print("OpenANI idle wrist peak second difference (metres)", peak, "travel", travel)
        XCTAssertLessThan(travel, 0.15)
        XCTAssertLessThan(peak, 0.004)
    }

    /// Exercise the normal director, including its idle scheduling and approval
    /// of a spoken suggestion. The action bench bypasses both admission paths.
    func testBundledSOMAHoldsUntilPostureCueAndMovesDuringSpeechThenSettles() async throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 56)
        let joints = try ["Head", "L_Hand", "R_Hand", "L_Foot", "R_Foot"].map { name in
            try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + name))
        }
        var context = MotionContext(style: .lively, inference: true)
        var planted: [SIMD3<Float>] = []
        var drift: Float = 0
        var actions = Set<MotionAction>()

        func draw(_ phase: String, _ frame: Int) -> [SIMD3<Float>] {
            let speaking = phase == "speaking"
            let accent = frame % 24 == 17
            let level: Float = speaking ? (accent ? 0.86 : 0.36) : 0
            context.beat = speaking ? SpeechBeat(level: level, emphasis: accent ? 0.92 : 0) : nil
            let pose = actor.update(dt: 1/30, phase: phase, emotion: speaking ? "warm" : "calm",
                                    visemes: [:], energy: level, animation: 3, facial: 3,
                                    reduced: false, intensity: speaking ? 0.92 : 0, context: context)
            let points = joints.map { i -> SIMD3<Float> in
                let p = pose.bones[i] * SIMD4(rig.rest[i], 1)
                return SIMD3(p.x, p.y, p.z)
            }
            if planted.isEmpty { planted = Array(points.suffix(2)) }
            for (a,b) in zip(points.suffix(2), planted) { drift = max(drift, distance(a,b)) }
            return points
        }

        // Quiet time alone should not demand a full SOMA action. Exercise
        // the same model and displacement assertions on an intentional cue.
        for frame in 0..<240 {
            _ = draw("idle", frame)
            XCTAssertFalse(actor.strokes.contains { [.torso, .hands, .legs].contains($0.action.region) })
        }
        context.cue([.leanIn])
        for phase in ["idle", "speaking"] {
            if phase == "speaking" { context.cue([.explain], suggested: true) }
            let baseline = actor.predictions
            var peak: Float = 0, excursion: Float = 0
            var movingFrames = 0
            var initial: [SIMD3<Float>] = []
            var heardSpeech = false
            for frame in 0..<(phase == "idle" ? 240 : 135) {
                let points = draw(phase, frame)
                if initial.isEmpty { initial = points }
                let body = actor.strokes.filter { [.torso, .hands, .legs].contains($0.action.region) }
                actions.formUnion(body.map(\.action))
                heardSpeech = heardSpeech || actor.acceptsSpeechMotion
                if actor.predictions > baseline, actor.contribution > 0.0001 {
                    peak = max(peak, actor.contribution)
                    movingFrames += 1
                    for (a,b) in zip(points.prefix(3), initial) { excursion = max(excursion, distance(a,b)) }
                }
                // Give actual ORT work a playback clock. Skip through empty
                // holds without sleeping, and never assert a latency target.
                if !body.isEmpty && movingFrames < 12 {
                    try await Task.sleep(for: .milliseconds(32))
                } else {
                    await Task.yield()
                }
            }
            XCTAssertGreaterThan(actor.predictions, baseline, "No fresh SOMA output during \(phase)")
            XCTAssertGreaterThan(peak, 0.0005, "No model contribution during \(phase)")
            XCTAssertGreaterThan(movingFrames, 2, "Only a transient correction during \(phase)")
            XCTAssertGreaterThan(excursion, 0.002, "No visible upper-body displacement during \(phase)")
            if phase == "speaking" { XCTAssertTrue(heardSpeech) }
        }
        XCTAssertTrue(actions.contains(.explain))
        XCTAssertGreaterThan(actions.count, 1)
        context.selecting = true
        context.cue([])
        for frame in 0..<45 { _ = draw("idle", frame) }
        XCTAssertEqual(actor.contribution, 0, accuracy: 0.0001)
        XCTAssertFalse(actor.acceptsSpeechMotion)
        XCTAssertLessThan(drift, 0.004, "Standing gestures moved a planted foot")
        XCTAssertEqual(actor.stability.rejected, 0)
        #if DEBUG
        try await actor.finishInference()
        #endif
    }


    /// Use the bundled voice, three consecutive trained windows and the
    /// same garment, rig and GPU skinning path as the interactive portrait.
    func testOpenANIMandarinSpeechDrivesInstalledMeshes() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let library = try await device.makeLibrary(source: CompanionStage.shaderSource(in: root), options: nil)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let dna = VoiceDNA(identity: "openani", personality: .init(neuralVoice: 0), genome: nil)
        addTeardownBlock { ExpressiveVoice.shared.unload(interrupt: true) }
        var packets: [SpeechChunk] = []
        let speech = SpeechContext(quality: .lightweight, generating: true, avatar: true)
        let line = try XCTUnwrap(YunaDialogue.parse(#"{"emotion":"warm","speech":"（微笑）**你好**，今天想和我一起去散散步嗎？"}"#))
        XCTAssertEqual(line.speech, "你好，今天想和我一起去散散步嗎？")
        for try await chunk in ExpressiveVoice.shared.stream(line.speech, language: "zh-TW", dna: dna, speed: 1, context: speech) {
            XCTAssertEqual(chunk.provider, .zonos)
            packets.append(chunk)
        }
        XCTAssertGreaterThan(packets.count, 3)
        var subtitles = YunaSpeechTrack(sampleRate: SpeechChunk.sampleRate)
        var seen = [String]()
        var cursor = 0
        for packet in packets {
            subtitles.append(packet, pcm: packet.samples.map { Float($0) / 32768 },
                             phones: nil, emotion: "warm", intensity: 0.7)
            while cursor < subtitles.end {
                if let caption = subtitles.sample(at: Double(cursor) / Double(SpeechChunk.sampleRate))?.caption,
                   seen.last != caption { seen.append(caption) }
                cursor += SpeechChunk.sampleRate / 60
            }
        }
        XCTAssertEqual(seen.joined(), line.speech)
        XCTAssertGreaterThanOrEqual(packets.reduce(0) { $0 + $1.samples.count }, 36 * 800)
        let session = OpenANIPerformance()
        let jaw = try XCTUnwrap(OpenANIFace.channels.firstIndex(of: "jawOpen"))
        XCTAssertEqual(Set(CompanionCharacter.installed), Set(CompanionCharacter.allCases))
        for look in CompanionCharacter.installed {
            session.resetCharacter(keepAudio: false)
            let asset = try YunaAsset(device: device, library: library, root: root, character: look)
            let garment = asset.motion.garment.values
            var context = MotionContext(style: .lively, inference: true)
            let wrists = try ["CC_Base_L_Hand","CC_Base_R_Hand"].map { name in
                try XCTUnwrap(asset.rig.names.firstIndex(of: name))
            }
            var last = [String: SIMD3<Float>](), step = last
            var acceleration = [String: Float]()
            func measure(_ stage: String, _ i: Int, _ p: SIMD3<Float>) {
                let key = stage + String(i)
                if let prior = last[key] {
                    let v = p - prior
                    if let u = step[key] { acceleration[stage] = max(acceleration[stage] ?? 0, distance(u,v)) }
                    step[key] = v
                }
                last[key] = p
            }
            let rig = asset.rig
            asset.motion.inspect = { stage, locals in
                guard [.target,.retarget,.limits,.contact,.hands,.submit].contains(stage) else { return }
                for hand in wrists {
                    var p = SIMD4(rig.rest[hand],1), i = hand
                    while i >= 0 { p = locals[i] * p; i = rig.parents[i] }
                    measure(stage.rawValue,hand,[p.x,p.y,p.z])
                }
            }
            let feet = try ["CC_Base_L_Foot", "CC_Base_R_Foot"].map { name in
                try XCTUnwrap(asset.rig.names.firstIndex(of: name))
            }
            var slip: Float = 0
            let baseline = session.generatedWindows
            let deadline = ContinuousClock.now + .seconds(30)
            func sample(_ frame: Int) -> OpenANIPose? {
                session.advance(dt: 1/30, playback: Double(frame)/30, phase: "speaking",
                                context: context, intent: nil, garment: garment, active: true)
            }
            var scheduledEnds: [Int] = []
            var endSample = 0, nextPacket = 0
            var first: OpenANIPose?
            var maxDelta: Float = 0
            var jawValues: [Float] = []
            for frame in 0..<36 {
                // Match the player's three-buffer limit and keep the native
                // 80 ms / 240 ms codec packet boundaries and terminal flags.
                scheduledEnds.removeAll { $0 <= frame * 800 }
                while scheduledEnds.count < 3 && nextPacket < packets.count {
                    let packet = packets[nextPacket]
                    session.append(packet.samples.map { Float($0) / 32768 }, sampleRate: SpeechChunk.sampleRate,
                                   endsPhrase: packet.endsPhrase)
                    endSample += packet.samples.count
                    scheduledEnds.append(endSample)
                    nextPacket += 1
                }
                while session.generatedWindows <= baseline + frame / 12 && ContinuousClock.now < deadline {
                    _ = sample(frame)
                    try await Task.sleep(for: .milliseconds(4))
                }
                let pose = try XCTUnwrap(sample(frame), look.id)
                if let first {
                    for (a,b) in zip(first.local,pose.local) {
                        maxDelta = max(maxDelta, simd_length(a.act([0,0,1]) - b.act([0,0,1])))
                    }
                } else { first = pose }
                if frame == 12 { context.cue([.wave]) }
                for j in [9,10,11,12,31,32,33,34] {
                    measure("sampleAxis",j,pose.local[j].act([0,1,0]))
                }
                jawValues.append(pose.face[jaw])
                let result = asset.motion.update(dt: 1/30, phase: "speaking", emotion: "warm",
                    visemes: [:], energy: 0.3, animation: 3, facial: 3, reduced: false,
                    context: context, openANI: pose)
                for hand in wrists {
                    let p = result.bones[hand] * SIMD4(rig.rest[hand],1)
                    measure("palette",hand,[p.x,p.y,p.z])
                }
                if frame == 35 { print("ArmSpeech",look.id,acceleration) }
                for i in feet {
                    let point = asset.rig.rest[i]
                    let foot = result.bones[i] * SIMD4(point, 1)
                    slip = max(slip, distance(point, SIMD3(foot.x, foot.y, foot.z)))
                }
                XCTAssertTrue(asset.motion.ownsGeneratedBody)
                XCTAssertTrue(asset.motion.ownsGeneratedFace)
                XCTAssertEqual(asset.motion.predictions, 0, "Unexpected SOMA prediction")
                if frame % 12 == 11 {
                    let command = try XCTUnwrap(queue.makeCommandBuffer())
                    XCTAssertTrue(asset.deform(command: command, pose: result.bones, expressions: result.morphs,
                                               delta: 1/30, reset: frame == 11, options: .preset(.medium)))
                    let ok = await withCheckedContinuation { continuation in
                        command.addCompletedHandler { continuation.resume(returning: $0.status == .completed) }
                        command.commit()
                    }
                    XCTAssertTrue(ok, look.id)
                }
            }
            let jawSpan = try XCTUnwrap(jawValues.max()) - XCTUnwrap(jawValues.min())
            print("OpenANI planted speech", look.id, slip)
            XCTAssertLessThan(slip, 0.001)
            print("OpenANI speech", look.id, "jaw range", jawSpan, "joint direction delta", maxDelta)
            XCTAssertGreaterThan(jawSpan, 0.001)
            XCTAssertGreaterThan(maxDelta, 0.001)
            session.endSpeech(interrupted: true)
        }
    }

    func testEachInstalledPMXLoadsAndDeformsOnGPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let looks = CompanionCharacter.installed
        guard !looks.isEmpty else { throw XCTSkip("Local PMX packs are optional") }
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let source = try CompanionStage.shaderSource(in: root)
        let library = try device.makeLibrary(source: source, options: nil)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        XCTAssertEqual(Set(CompanionCharacter.roster).count, CompanionCharacter.roster.count)
        for character in looks {
            try autoreleasepool {
                let asset = try YunaAsset(device: device, library: library, root: root, character: character)
                XCTAssertGreaterThan(asset.rig.crown, asset.eyeHeight)
                XCTAssertEqual(asset.fur != nil, character == .ribbon)
                XCTAssertEqual(MemoryLayout<YunaAsset.PaintedMaterial>.stride, 144)
                XCTAssertEqual(MemoryLayout<NativePortraitRenderer.Frame>.stride, 624)
                let iris = try XCTUnwrap(asset.draws.first { $0.paint.tint.w == 5 && $0.paint.irisPositive.z > 0 })
                XCTAssertGreaterThan(iris.paint.irisNegative.w, 0)
                XCTAssertNotEqual(Int(iris.paint.maps.w) & 32, 0, "Baked catchlights must not be doubled")
                if character == .ribbon {
                    let plush = try XCTUnwrap(asset.draws.first { $0.part.name == "13-ヘッドホン" })
                    XCTAssertEqual(plush.paint.brdf.y, 0)
                    XCTAssertTrue(asset.draws.contains { $0.paint.tint.w == 5 })
                    XCTAssertEqual(asset.rig.guides.filter { $0.role == "ear" }.count, 2)
                }
                XCTAssertTrue(asset.rig.guides.contains { $0.kind == 1 })
                XCTAssertTrue(asset.rig.guides.contains { $0.kind == 0 })
                try assertArtBindings(asset, character: character, root: root)
                XCTAssertTrue(asset.draws.allSatisfy { $0.fabric == nil }, "No remaining look wears fitted nylon")
                XCTAssertTrue(asset.rig.morphs.contains("Eye_Blink_L"))
                XCTAssertTrue(character.identity.appearances.contains(character))
                let pose = asset.motion.update(dt: 1/30, phase: "speaking", emotion: "warm",
                    visemes: ["V_Open": 0.5], energy: 0.5, animation: 3, facial: 3, reduced: false)
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                XCTAssertTrue(asset.deform(command: command, pose: pose.bones, expressions: pose.morphs,
                                           delta: 1/30, reset: true, options: .preset(.medium)))
                command.commit()
                command.waitUntilCompleted()
                XCTAssertEqual(command.status, .completed, "\(character.id): \(String(describing: command.error))")
                try assertGeneratedNoseDeformation(asset, queue: queue, label: character.id)
            }
        }
    }

    /// Run the same bind palette through the GPU twice. The unilateral
    /// sneer is absent from the original pack, so this verifies the actual
    /// retarget, sidecar addressing, units and anatomical left convention.
    private func assertGeneratedNoseDeformation(_ asset: YunaAsset, queue: MTLCommandQueue, label: String) throws {
        let skin = try XCTUnwrap(asset.rig.parts.first { $0.toon?.layer == 2 }, label)
        let indices = asset.indices.contents().assumingMemoryBound(to: UInt32.self)
        let ids = Set((skin.offset..<(skin.offset + skin.count)).map { Int(indices[$0]) })
        let start = try XCTUnwrap(ids.min()), end = try XCTUnwrap(ids.max())
        guard start >= 0, end < asset.rig.vertices else { return XCTFail("Invalid face indices") }
        let stride = 36
        let length = (end - start + 1) * stride
        let bind = Array(repeating: matrix_identity_float4x4, count: asset.rig.names.count)
        func surface(_ expressions: [String: Float]) throws -> MTLBuffer {
            let read = try XCTUnwrap(queue.device.makeBuffer(length: length, options: .storageModeShared))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertTrue(asset.deform(command: command, pose: bind, expressions: expressions,
                                       delta: 1/30, reset: true, options: .preset(.medium)))
            let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
            blit.copy(from: asset.points, sourceOffset: start * stride, to: read, destinationOffset: 0, size: length)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed, label)
            return read
        }

        let neutral = try surface([:])
        var controls = [Float](repeating: 0, count: 52)
        controls[try XCTUnwrap(OpenANIFace.channels.firstIndex(of: "noseSneerLeft"))] = 1
        let pose = OpenANIPose(stream: 1, local: Array(repeating: simd_quatf(real: 1, imag: .zero), count: 61),
                               displacement: .zero, face: controls)
        let driven = asset.motion.update(dt: 1/20, phase: "speaking", emotion: "calm", visemes: [:],
                                         energy: 0, animation: 3, facial: 3, reduced: false, openANI: pose)
        let amount = try XCTUnwrap(driven.morphs["Nose_Sneer_L"], label)
        XCTAssertEqual(amount, 1, accuracy: 0.001)
        let active = try surface(["Nose_Sneer_L": amount])
        func point(_ buffer: MTLBuffer, _ i: Int) -> SIMD3<Float> {
            let p = buffer.contents().advanced(by: (i-start)*stride).assumingMemoryBound(to: Float.self)
            return [p[0], p[1], p[2]]
        }
        var peak = SIMD3<Float>.zero
        for i in ids {
            let delta = point(active, i) - point(neutral, i)
            if length_squared(delta) > length_squared(peak) { peak = delta }
        }
        XCTAssertGreaterThan(peak.x, 0.001, label)
        XCTAssertGreaterThan(peak.y, 0.002, label)
        XCTAssertLessThan(simd_length(peak), 0.005, label)
    }

    /// An absent texture is replaced by a one-pixel constant at runtime for
    /// third-party packs. The shipped looks must use the full baked maps.
    private func assertArtBindings(_ asset: YunaAsset, character: CompanionCharacter, root: URL) throws {
        let manifest = character.folder(in: root).appendingPathComponent("Maps/maps.json")
        let maps = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: manifest))
        for draw in asset.draws {
            let label = "\(character.id) / \(draw.part.name)"
            let info = try XCTUnwrap(maps[draw.part.name], label)
            let layer = try XCTUnwrap(draw.part.toon, label).layer
            guard draw.textures.count == 8 else { return XCTFail("Missing PMX bindings for \(label)") }
            XCTAssertEqual(Int(draw.paint.maps.w) & 4 != 0, layer == 6, label)
            XCTAssertEqual(Int(draw.paint.maps.w) & 8 != 0, layer == 2, label)
            var expected = [(5, "nprMask")]
            if layer == 6 {
                expected.append((6, "nprFlow"))
                XCTAssertEqual(draw.textures[5].width, 1024, label)
                XCTAssertEqual(draw.textures[6].width, 1024, label)
            }
            if layer == 2 { expected.append((7, "nprFace")) }
            for (slot, key) in expected {
                let texture = draw.textures[slot]
                let file = try XCTUnwrap(info[key], "\(label) / \(key)")
                XCTAssertEqual(texture.label, file, label)
                XCTAssertEqual(texture.pixelFormat, .astc_4x4_ldr, label)
                XCTAssertGreaterThan(texture.width, 1, label)
                XCTAssertGreaterThan(texture.mipmapLevelCount, 1, label)
            }
        }
    }

    func testFirstChoiceAndRemovedLooksFallBackToLumine() {
        let roster: [CompanionCharacter] = [.lumine]
        for saved in [nil, "dress", "keqing", "torino"] {
            XCTAssertEqual(CompanionCharacter.initial(in: roster, saved: saved), .lumine)
        }
    }

    func testOnlyConfirmedCompanionsBypassTheChooser() throws {
        let suite = "CompanionChoice-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func open() -> CompanionExperience { CompanionExperience(selectionDefaults: defaults) }
        guard CompanionCharacter.installed.count == CompanionCharacter.allCases.count else {
            throw XCTSkip("Requires all bundled looks")
        }

        let first = open()
        XCTAssertTrue(first.choosingCharacter)
        XCTAssertEqual(first.character, .lumine)
        first.wear(.ribbon)
        first.confirmChoice() // Loading, confirmation unavailable.
        XCTAssertTrue(open().choosingCharacter)
        XCTAssertEqual(open().character, .lumine)
        XCTAssertEqual(first.preferredLook(for: .lumine), .ribbon)

        first.ready = true
        first.confirmChoice()
        let returning = open()
        XCTAssertFalse(returning.choosingCharacter)
        XCTAssertEqual(returning.character, .ribbon)
        returning.wear(.lumine)
        XCTAssertEqual(open().character, .lumine)
        returning.choosingCharacter = true
        returning.wear(.ribbon)
        XCTAssertEqual(open().character, .lumine, "a preview is not a choice")
        returning.ready = true
        returning.confirmChoice()
        XCTAssertFalse(open().choosingCharacter)
        XCTAssertEqual(open().character, .ribbon)
        XCTAssertEqual(open().preferredLook(for: .lumine), .ribbon)
    }

    func testMissingCompanionReopensChooserAndMissingOutfitKeepsIdentity() throws {
        let suite = "CompanionChoice-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func start(_ looks: [CompanionCharacter]) -> (character: CompanionCharacter, choosing: Bool) {
            CompanionCharacter.startup(defaults: defaults, available: looks, arguments: [])
        }
        for removed in ["dress", "keqing", "torino"] {
            defaults.set(removed, forKey: "companion.lastChosen")
            defaults.set("torino", forKey: "companion.appearance.keqing")
            XCTAssertTrue(start([.lumine]).choosing, removed)
            XCTAssertEqual(start([.lumine, .ribbon]).character, .lumine, removed)
        }
        defaults.set("lumine", forKey: "companion.lastChosen")
        defaults.set("ribbon", forKey: "companion.appearance.lumine")
        XCTAssertFalse(start([.lumine, .ribbon]).choosing)
        XCTAssertEqual(start([.lumine, .ribbon]).character, .ribbon)
        XCTAssertEqual(start([.lumine]).character, .lumine, "a missing outfit keeps the identity")
        XCTAssertEqual(start([.ribbon]).character, .ribbon)
    }

    func testAppearanceIsIndependentFromConversationIdentity() {
        XCTAssertEqual(CompanionCharacter.allCases.filter { $0.identity == .lumine }, [.lumine, .ribbon])
        for look in CompanionCharacter.allCases {
            XCTAssertFalse(look.label.hasPrefix("companion."), "Missing localized label for \(look)")
        }
        XCTAssertEqual(CompanionCharacter.ribbon.identity, .lumine)
        let model = CompanionExperience()
        model.choosingCharacter = true
        model.select(.lumine)
        model.prompt = "draft"
        let revision = model.revision
        model.choosingCharacter = false
        model.select(.ribbon)
        XCTAssertNotEqual(model.revision, revision)
        XCTAssertEqual(model.prompt, "draft")
        XCTAssertFalse(model.ready)
    }

    func testProductionRigAndAllTextureBindings() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let asset = try makeAsset(device)
        try assertRig(asset)
    }

    private func makeAsset(_ device: MTLDevice) throws -> YunaAsset {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let source = try CompanionStage.shaderSource(in: root)
        let library = try device.makeLibrary(source: source, options: nil)
        return try YunaAsset(device: device, library: library, root: root)
    }
    private func assertRig(_ asset: YunaAsset) throws {
        XCTAssertEqual(CompanionCharacter.roster, [.lumine])
        XCTAssertNil(Bundle.main.url(forResource: "Yuna", withExtension: "json", subdirectory: "CompanionAssets"))
        XCTAssertEqual(asset.rig.version, 3)
        XCTAssertTrue(asset.rig.morphs.contains("V_Open"))
        XCTAssertTrue(asset.draws.contains { $0.part.kind == 11 && $0.paint.maps.x == 1 })
        XCTAssertTrue(asset.draws.contains { $0.part.kind == 12 && $0.paint.maps.y == 2 })
        XCTAssertTrue(asset.rig.guides.contains { $0.kind == 1 })
        XCTAssertEqual(asset.rig.parts.reduce(0) { $0 + $1.count }, asset.rig.indices)
    }
    func testFullRigGuideResponseAcrossTurnSpeechAndResume() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let asset = try makeAsset(device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let head = try XCTUnwrap(asset.rig.names.firstIndex(of: "CC_Base_Head"))
        let pivot = asset.rig.rest[head]
        var peak = [Float](repeating: 0, count: 3)
        var delta = peak
        var previous: [SIMD3<Float>] = []
        let track = try XCTUnwrap(YunaVisemeTrack(phones: ["m","a","p","o","i","s","u"],
                                                 frames: [5,8,5,6,5,3,9], duration: 0.8))
        var stopped: [simd_float4x4]?
        let options = CompanionOptions.preset(.high)
        for i in 0...180 {
            let dt: Float = i == 175 ? 2 : i < 24 ? 1/24 : i < 48 ? 1/120 : 1/60
            let talking = (48..<96).contains(i)
            let phase = i < 18 ? "idle" : i < 40 ? "listening" : i < 48 ? "thinking" : talking ? "speaking" : "idle"
            let pose = asset.motion.update(dt: dt, phase: phase, emotion: talking ? "amused" : "warm",
                visemes: track.sample(at: Double(i-48)/60), energy: talking ? 0.64 : 0,
                animation: 3, facial: 3, reduced: false, intensity: 0.9)
            var bones = stopped ?? pose.bones
            if (60..<84).contains(i) {
                // 24-degree turn, stop, then return the head and descendants in world space.
                let angle = min(1, Float(min(i-60,84-i))/8) * 0.419
                var turn = simd_float4x4(simd_quatf(angle: angle, axis: [0,1,0]))
                let center = bones[head] * SIMD4<Float>(pivot, 1)
                turn.columns.3 += center - turn * center
                for joint in bones.indices {
                    var ancestor = joint
                    while ancestor >= 0 && ancestor != head { ancestor = asset.rig.parents[ancestor] }
                    if ancestor == head { bones[joint] = turn * bones[joint] }
                }
            }
            if i == 109 { stopped = bones }
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            guard asset.deform(command: command, pose: bones, expressions: pose.morphs, delta: dt,
                               reset: i == 0, options: options) else { return XCTFail("Encoder rejected pose") }
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed, "\(String(describing: command.error))")
            let values = asset.physics.output.contents().assumingMemoryBound(to: SIMD4<Float>.self)
            var frame: [SIMD3<Float>] = []
            var change = [Float](repeating: 0, count: 3)
            for guide in asset.rig.guides {
                let kind = guide.kind
                for index in guide.points.indices {
                    let raw = values[frame.count]
                    let p = SIMD3<Float>(raw.x, raw.y, raw.z)
                    let distance = simd_length(p)
                    guard distance.isFinite, distance < 0.09, index != 0 || distance < 1e-6 else {
                        return XCTFail("Invalid offset \(i) \(frame.count) \(p)")
                    }
                    peak[kind] = max(peak[kind], distance)
                    if !previous.isEmpty {
                        let step = simd_distance(p, previous[frame.count])
                        change[kind] = max(change[kind], step)
                        delta[kind] = max(delta[kind], step)
                    }
                    frame.append(p)
                }
            }
            if i == 174 {
                print("YUNA_GUIDE_STEP_MM_AT_REST", change.map { $0 * 1000 })
                XCTAssertLessThan(change.max()!, 0.001)
            }
            if i == 175 { XCTAssertLessThan(frame.map { simd_length($0) }.max()!, 1e-5) }
            previous = frame
        }
        print("YUNA_GUIDE_PEAK_MM", peak.map { $0 * 1000 }, "STEP_MM", delta.map { $0 * 1000 })
        XCTAssertGreaterThan(peak[1], 1e-6)
    }

}

extension YunaRuntimeTests {
    func testDraftIsConsumedOnceAndLateReplyCannotRestartPlayback() async {
        let model = CompanionExperience(deviceReply: { _, _, _, _, _ in
            try? await Task.sleep(for: .milliseconds(50))
            return "[warm] Late answer"
        })
        model.prompt = "Hello"
        model.submit()
        XCTAssertTrue(model.prompt.isEmpty)
        model.interrupt()
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(model.reply.isEmpty)
        XCTAssertEqual(model.phase, .idle)
    }

    func testWideGroomFitsAndMovingPortraitAlwaysCoversItsTile() {
        let lens = CompanionLens()
        lens.reduced = true
        lens.compose(.portrait)
        for aspect: Float in [0.35, 0.46, 1, 1.85] {
            let span = lens.advance(1/60, aspect: aspect, selecting: false, inspecting: false, headWidth: 0.3738).x
            XCTAssertGreaterThanOrEqual(span * aspect, 0.3737)
            for x: Float in [0.2, 0.55, 0.96] {
                let v = CompanionLens.avatarViewport(size: 144, span: span * 0.68, aspect: aspect, center: [x, 1-x])
                XCTAssertLessThanOrEqual(max(v.originX, v.originY), 0)
                XCTAssertGreaterThanOrEqual(min(v.originX + v.width, v.originY + v.height), 143.999)
            }
        }
    }

    func testLensStartsAtMidThighAndPreservesExplicitConversationShot() {
        let lens = CompanionLens()
        func span(selecting: Bool) -> Float {
            lens.advance(1/60, aspect: 0.46, selecting: selecting, inspecting: false).x
        }
        let expected = CompanionLens.Shot.medium.span
        XCTAssertEqual(span(selecting: false), expected, accuracy: 0.0001)
        lens.reduced = true
        XCTAssertEqual(span(selecting: true), expected, accuracy: 0.0001)
        XCTAssertEqual(span(selecting: false), expected, accuracy: 0.0001)
        lens.compose(.waist)
        XCTAssertEqual(span(selecting: true), expected, accuracy: 0.0001)
        XCTAssertEqual(span(selecting: false), CompanionLens.Shot.waist.span, accuracy: 0.0001)
    }

    func testLensCompositionsRecoverAfterKeyboardAndInspector() {
        let lens = CompanionLens()
        lens.reduced = true
        for aspect: Float in [0.38, 0.46, 0.76, 1.1, 1.4, 2.1] {
            func span(_ inspector: Bool = false) -> Float {
                lens.advance(1/60, aspect: aspect, selecting: false, inspecting: inspector).x
            }
            let spans = CompanionLens.Shot.allCases.map { shot in lens.compose(shot); return span() }
            XCTAssertTrue(zip(spans, spans.dropFirst()).allSatisfy(<))
            XCTAssertGreaterThanOrEqual(spans[2] * aspect, 0.59)
            XCTAssertGreaterThan(spans[3], 2.0)
            lens.editing = true
            XCTAssertLessThan(span(), 1.01)
            lens.editing = false
            XCTAssertLessThan(span(true), 0.90)
            XCTAssertEqual(span(), spans[3])
            XCTAssertFalse(lens.moving)
        }
    }
}

extension YunaRuntimeTests {
    /// Exercise the same GPU compute, HDR blending and sampled depth paths as the stage.
    /// Render against far and near planes separately so a missing draw cannot pass as occlusion.
    func testParticlePreviewsRenderAndRespectDepthAcrossRigs() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let renderer = try ParticleRenderer(device: device, root: root)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let library = try device.makeLibrary(source: CompanionStage.shaderSource(in: root), options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "companionCompositeVertex")
        pipeline.fragmentFunction = library.makeFunction(name: "companionWindowLight")
        pipeline.colorAttachments[0].pixelFormat = .rgba16Float
        let backgroundPass = try device.makeRenderPipelineState(descriptor: pipeline)
        let width = 256, height = 384
        func texture(_ format: MTLPixelFormat, divisor: Int = 1, shared: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width / divisor,
                                                             height: height / divisor, mipmapped: false)
            d.storageMode = shared ? .shared : .private
            d.usage = [.renderTarget, .shaderRead]
            return try XCTUnwrap(device.makeTexture(descriptor: d))
        }
        let color = try texture(.rgba16Float, shared: true)
        let depth = try texture(.depth32Float)
        let background = try texture(.rgba16Float, divisor: 4)
        let settings = CompanionEffectsSettings()
        var director = EmotionEffectDirector()
        let moods = CompanionEmotion.allCases
        var observed = Set<CompanionEmotion>()
        var pixels = [SIMD4<Float16>](repeating: .zero, count: width * height)
        for (index, character) in CompanionCharacter.allCases.enumerated() {
            let rig = try YunaRig.read(root, character: character)
            let head = try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_Head"))
            let eye = try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_L_Eye"))
            let motion = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest)
            let binding = EffectAnchors.Binding(rig: rig, head: head)
            // Rotate both factors across eight environments to cover each shot/tier pair.
            for scene in CompanionStage.backgrounds.indices {
                let shot = CompanionLens.Shot.allCases[(index + scene / 2) % 4]
                let tier = (index + scene + 1) % 4
                let mood = scene == 0 ? .fondness : moods[(index * 7 + scene) % moods.count]
                let label = "\(character.id) \(shot) scene \(scene) tier \(tier) \(mood)"
                director.reset()
                var timelines: [EffectTimeline] = []
                for tick in 0...12 {
                    timelines = director.advance(dt: 1/30, phase: "idle", emotion: "calm", intensity: 0,
                        context: .init(), settings: settings, reduced: false, selecting: false, intent: nil,
                        preview: tick == 0 ? mood : nil)
                }
                let active = try XCTUnwrap(timelines.first(where: { $0.isPreview && $0.emotion == mood }), label)
                observed.insert(active.emotion)
                let emitters = EffectLibrary.emitters(for: timelines, character: character)
                XCTAssertFalse(emitters.isEmpty, label)
                let bones = motion.update(dt: 1/30, phase: "idle", emotion: "calm", visemes: [:],
                                          energy: 0, animation: 2, facial: 2, reduced: false).bones
                let anchor = bones[head] * SIMD4<Float>(0, rig.rest[eye].y, 0.035, 1)
                let anchors = binding.pose(bones, eyeLine: anchor)
                var frame = particleFrame(anchors: anchors, crown: rig.crown, shot: shot, scene: scene,
                                          size: SIMD2(Float(width), Float(height)))
                for occluded in [false, true] {
                    let command = try XCTUnwrap(queue.makeCommandBuffer())
                    if !occluded {
                        let light = MTLRenderPassDescriptor()
                        light.colorAttachments[0].texture = background
                        light.colorAttachments[0].loadAction = .dontCare
                        light.colorAttachments[0].storeAction = .store
                        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: light))
                        encoder.setRenderPipelineState(backgroundPass)
                        encoder.setFragmentBytes(&frame, length: MemoryLayout<NativePortraitRenderer.Frame>.stride, index: 2)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                        encoder.endEncoding()
                    }
                    let clear = MTLRenderPassDescriptor()
                    clear.colorAttachments[0].texture = color
                    clear.colorAttachments[0].loadAction = .clear
                    clear.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
                    clear.colorAttachments[0].storeAction = .store
                    clear.depthAttachment.texture = depth
                    clear.depthAttachment.loadAction = .clear
                    clear.depthAttachment.clearDepth = occluded ? 0 : 1
                    clear.depthAttachment.storeAction = .store
                    try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: clear)).endEncoding()
                    renderer.encode(command, emitters: emitters, frame: frame, anchors: anchors,
                                    color: color, depth: depth, background: background, settings: settings,
                                    quality: tier, lowPower: false, reduced: false)
                    command.commit()
                    command.waitUntilCompleted()
                    guard command.status == .completed else {
                        return XCTFail("\(label) GPU failure \(String(describing: command.error))")
                    }
                    pixels.withUnsafeMutableBytes {
                        color.getBytes($0.baseAddress!, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride,
                                       from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                    }
                    var peak: Float16 = 0
                    for pixel in pixels {
                        guard pixel.x.isFinite, pixel.y.isFinite, pixel.z.isFinite, pixel.w.isFinite else {
                            return XCTFail("\(label) nonfinite HDR sample")
                        }
                        if occluded && pixel != .zero { return XCTFail("\(label) leaked through depth") }
                        peak = max(peak, max(pixel.x, max(pixel.y, pixel.z)))
                    }
                    if !occluded { XCTAssertGreaterThan(peak, 0.001, label) }
                }
            }
        }
        XCTAssertEqual(observed, Set(moods))
    }

    private func particleFrame(anchors: EffectAnchors, crown: Float, shot: CompanionLens.Shot, scene: Int,
                               size: SIMD2<Float>) -> NativePortraitRenderer.Frame {
        let span = shot.span, aspect = size.x / size.y
        let target = SIMD3<Float>(0, shot == .full ? crown * 0.515 : crown - span * 0.359, 0.025)
        let fov = (25 + 8 * min(1, (span - 0.55) / 1.2)) * Float.pi / 180
        let distance = span / (2 * tan(fov / 2))
        let eye = target + SIMD3<Float>(0, 0, distance)
        let view = CompanionStage.perspective(fov, aspect, 0.035, 11) * CompanionStage.viewAt(eye, target)
        let light = CompanionStage.lights(scene, night: 1)
        var weights = SIMD8<Float>.zero
        weights[scene] = 1
        return NativePortraitRenderer.Frame(viewProjection: view, lightProjection: matrix_identity_float4x4,
            eyeTime: SIMD4(eye, 0.4), keyPosition: SIMD4(light.key, 0), windowPosition: SIMD4(light.window, 0),
            fillPosition: SIMD4(light.fill, 0), keyColor: SIMD4(light.keyColor, 1),
            windowColor: SIMD4(light.windowColor, 0), bounceColor: SIMD4(light.bounce, 0),
            camera: [eye.z - anchors.head.columns.3.z, 0.035, 11, 1], effects: [2, 2, 2, 2],
            surfaceOptions: [1, 2, 2, 1], world: [Float(scene), 0, 1, aspect], levels: [0.16, 0.14, 0.72, 1.35],
            grade: [-0.12, 0.65, 0, 0], head: anchors.head.columns.3, faceAxis: anchors.head.columns.0,
            headUp: anchors.head.columns.1, screen: [size.x, size.y, 0, 2], art: [0.14, 0.45, 0.8, 1],
            moods: weights.lowHalf, landscapes: weights.highHalf, rasterOffset: .zero)
    }
}

extension YunaRuntimeTests {
    @MainActor func testDialogueCannotUnplantFeetOrInheritWindowTravel() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 56)
        let joints = try ["Hip","L_Calf","R_Calf","L_Foot","R_Foot"].map { name in
            try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + name))
        }
        var c = MotionContext(inference: true)
        var last = [SIMD3<Float>](), slip: Float = 0, peak: Float = 0, knee: Float = 0, excursion: Float = 0
        var minimum: Float = 1
        var range: Float = 0
        for t in 0..<300 {
            let voiced = (40..<170).contains(t)
            if t == 95 { c.cue([.wave]) }
            if t == 202 { c.cue([.shiftWeight]) }
            var q = Array(repeating: simd_quatf(real: 1, imag: .zero), count: 61)
            let sign: Float = t < 100 ? 1 : -1
            q[0] = simd_quatf(angle: 0.48 * sign, axis: [0,1,0])
            q[54] = simd_quatf(angle: 0.52 * sign, axis: [1,0,0])
            let p = OpenANIPose(stream: t < 100 ? 0 : 1, local: q, displacement: [0.26 * sign, -0.09, 0.16 * sign],
                                face: .init(repeating: 0, count: 52))
            let sample = actor.update(dt: 1/60, phase: voiced ? "speaking" : "idle", emotion: "calm",
                visemes: [:], energy: voiced ? 0.6 : 0, animation: 3, facial: 3, reduced: false,
                context: c, openANI: (146..<172).contains(t) ? nil : p)
            let pos = joints.map { i -> SIMD3<Float> in
                let v = sample.bones[i] * SIMD4(rig.rest[i], 1)
                return [v.x,v.y,v.z]
            }
            minimum = min(minimum, actor.contact.min())
            for i in 3...4 { slip = max(slip, distance(pos[i],rig.rest[joints[i]])) }
            excursion = max(excursion,distance(pos[0],rig.rest[joints[0]]))
            range = max(range,distance(pos[1],rig.rest[joints[1]]))
            if !last.isEmpty {
                peak = max(peak,distance(last[0],pos[0]))
                knee = max(knee,distance(last[1],pos[1]),distance(last[2],pos[2]))
            }
            last = pos
        }
        print("Stance stress",slip,peak,knee,excursion,range,minimum)
        XCTAssertGreaterThan(minimum, 0.99)
        XCTAssertLessThan(slip, 0.001)
        XCTAssertLessThan(peak, 0.009)
        XCTAssertLessThan(knee, 0.015)
        XCTAssertLessThan(excursion, 0.10)
        XCTAssertGreaterThan(range, 0.009)
    }
}

extension YunaRuntimeTests {
    @MainActor func testStreamedCompanionRepliesShareOneSafeCaptionOnBothRoutes() async throws {
        let output = #"{"address":"ordinary","emotion":"warm","speech":"（點頭）**嗯**，算起來是 $2+3=5$。<think>secret</think>"}"#
        for online in [false, true] {
            var instructions = ""
            let local: CompanionExperience.DeviceReply = { prompt, _, _, _, progress in
                instructions = prompt
                for end in [25, 60, 78] { await progress(String(output.prefix(end))) }
                return output
            }
            let remote: CompanionExperience.RemoteReply = { prompt, _, _, _, progress in
                instructions = prompt
                for end in [25, 60, 78] { progress(String(output.prefix(end))) }
                return output
            }
            let model = CompanionExperience(deviceReply: local, remote: remote, localAllowed: !online)
            var captions = [String]()
            let subscription = model.$reply.sink { if !$0.isEmpty { captions.append($0) } }
            model.prompt = "幫我算一下"
            model.submit()
            let deadline = ContinuousClock.now + .seconds(2)
            while model.reply.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(instructions.contains(CompanionSpokenText.instruction))
            XCTAssertEqual(captions, ["嗯，算起來是二加三等於五。"])
            XCTAssertEqual(model.subtitle, "嗯，算起來是二加三等於五。")
            subscription.cancel()
            model.interrupt()
            XCTAssertNil(model.subtitle)
        }
    }
}

extension YunaRuntimeTests {
    @MainActor func testRequestedStepCanLeaveAndReplantDuringSpeech() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 22)
        let feet = try ["CC_Base_L_Foot","CC_Base_R_Foot"].map { name in
            try XCTUnwrap(rig.names.firstIndex(of: name))
        }
        var c = MotionContext(inference: true)
        var local = Array(repeating: simd_quatf(real: 1, imag: .zero), count: 61)
        local[0] = simd_quatf(angle: 0.38, axis: [0,1,0])
        let pose = OpenANIPose(stream: 0, local: local, displacement: [0.17, 0, -0.1],
                               face: .init(repeating: 0, count: 52))
        var height: Float = 0, drift: Float = 0, elapsed: Float = 0
        var issued = false
        while elapsed < 5 {
            if elapsed > 0.62 && !issued { c.cue([.stepForward]); issued = true }
            let dt: Float = elapsed < 1 ? 1/60 : elapsed < 2 ? 1/24 : 1/30
            elapsed += dt
            let m = actor.update(dt:dt, phase:"speaking", emotion:"warm", visemes:[:],
                                 energy:0.32, animation:3, facial:3, reduced:false, context:c, openANI:pose)
            XCTAssertGreaterThan(actor.contact.max(), 0.99)
            for (side, i) in feet.enumerated() {
                let p = rig.rest[i]
                let v = m.bones[i] * SIMD4(p, 1)
                height = max(height, v.y - p.y)
                if elapsed > 4 || actor.contact[1-side] < 0.95 {
                    drift = max(drift, distance(SIMD3(v.x,v.y,v.z), p))
                }
            }
        }
        print("Directed step", height, drift)
        XCTAssertGreaterThan(height, 0.03)
        XCTAssertLessThan(drift, 0.001)
        XCTAssertGreaterThan(actor.contact.min(), 0.99)
    }
}

extension YunaRuntimeTests {
    @MainActor func testQuietSupportRejectsPeriodicModelDrift() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let joints = try ["Hip","Spine02","L_Clavicle","R_Clavicle","L_Foot","R_Foot"].map { name in
            try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + name), name)
        }
        for mode in ["idle", "listening"] {
            let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 56)
            let context = MotionContext(inference: true)
            var base = [SIMD3<Float>]()
            var peaks = Array(repeating: Float.zero, count: joints.count)
            for t in 0..<600 {
                let wave = sin(Float(t) * .pi / 90)
                var q = Array(repeating: simd_quatf(real: 1, imag: .zero), count: 61)
                for j in [0,1,3,5,9,31] { q[j] = simd_quatf(angle: 0.04 * wave, axis: [0,0,1]) }
                let pose = OpenANIPose(stream: 0, local: q, displacement: [0.025 * wave,0,0.02 * wave],
                                       face: .init(repeating: 0, count: 52))
                let frame = actor.update(dt: 1/60, phase: mode, emotion: "calm", visemes: [:], energy: 0,
                                         animation: 3, facial: 3, reduced: false, intensity: 0, context: context, openANI: pose)
                guard t >= 180 else { continue }
                let points = joints.map { i -> SIMD3<Float> in
                    let v = frame.bones[i] * SIMD4(rig.rest[i], 1)
                    return [v.x,v.y,v.z]
                }
                if base.isEmpty { base = points }
                for i in points.indices { peaks[i] = max(peaks[i], distance(base[i],points[i])) }
            }
            print("Quiet support", mode, peaks)
            XCTAssertLessThan(peaks[0], 0.001, mode)
            XCTAssertLessThan(peaks[1], 0.003, mode)
            XCTAssertGreaterThan(peaks[1], 0.00005, mode)
            XCTAssertLessThan(peaks.max()!, 0.004, mode)
        }
    }
}

extension YunaRuntimeTests {
    func testCompanionSubtitleCompactLayout() throws {
        let phrase = String(repeating: "語", count: 20)
        let root = CompanionSubtitle(phrase: phrase, compact: true).environment(\.dynamicTypeSize, .accessibility2)
        let host = UIHostingController(rootView: root)
        let fitting = host.sizeThatFits(in: CGSize(width: 288, height: 300))
        XCTAssertLessThanOrEqual(fitting.width, 288)
        XCTAssertLessThan(fitting.height, 110)
        XCTAssertGreaterThan(fitting.height, 42)
    }
}
