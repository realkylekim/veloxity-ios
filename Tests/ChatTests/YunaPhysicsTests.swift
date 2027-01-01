import Metal
import simd
import XCTest
@testable import Veloxity

final class YunaPhysicsTests: XCTestCase {
    private typealias Frame = (delta: Float, pose: [simd_float4x4])
    private typealias Offset = SIMD4<Float>

    func testClockSplitsHitchesAndPreservesPhaseAcrossQualityChanges() {
        var clock = YunaPhysicsClock()
        XCTAssertTrue(clock.advance(delta: 0, hz: 60, reset: false).reset)
        let half = clock.advance(delta: 1 / 120, hz: 60, reset: false)
        XCTAssertEqual(half.count, 0)
        XCTAssertEqual(half.fraction, 0.5, accuracy: 1e-6)
        let hitch = clock.advance(delta: 1 / 24, hz: 120, reset: false)
        XCTAssertEqual(hitch.count, 5)
        XCTAssertEqual(hitch.fraction, 0.5, accuracy: 1e-6)
        for i in 0..<hitch.count {
            XCTAssertEqual(hitch.poseFraction(step: i, delta: 1 / 24), (Float(i) + 0.5) / 5, accuracy: 1e-6)
        }
        for invalid in [Float.nan, .infinity, -1, 0.25] {
            let pause = clock.advance(delta: invalid, hz: 120, reset: false)
            XCTAssertTrue(pause.reset)
            XCTAssertEqual(pause.count, 0)
            XCTAssertEqual(pause.fraction, 0)
        }
        XCTAssertEqual(clock.advance(delta: 1 / 30, hz: 90, reset: false).count, 3)
        XCTAssertTrue(clock.advance(delta: 1 / 60, hz: 60, reset: true).reset)
    }

    private func makeMetal() throws -> (MTLDevice, MTLLibrary, MTLCommandQueue) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "YunaPhysics.metal", withExtension: "txt",
                                                subdirectory: "CompanionAssets"))
        let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        return (device, library, try XCTUnwrap(device.makeCommandQueue()))
    }

    @MainActor private func run(_ solver: YunaPhysics, _ queue: MTLCommandQueue, _ options: CompanionOptions,
                                _ frames: [Frame], reset: Bool = true) throws -> [Offset] {
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        var output: MTLBuffer?
        for (i, frame) in frames.enumerated() {
            output = try XCTUnwrap(solver.encode(command: command, bones: frame.pose, delta: frame.delta,
                                                 reset: reset && i == 0, options: options))
        }
        let buffer = try XCTUnwrap(output)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        XCTAssertEqual(command.status, .completed)
        let pointer = buffer.contents().assumingMemoryBound(to: Offset.self)
        return Array(UnsafeBufferPointer(start: pointer, count: buffer.length / MemoryLayout<Offset>.stride))
    }

    private func translation(_ x: Float) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3.x = x
        return matrix
    }

    @MainActor func testBundledGuidesMatchAcrossFrameCadencesAndResetAfterPause() throws {
        let (device, library, queue) = try makeMetal()
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let rig = try YunaRig.read(root, character: .lumine)
        let solver = try YunaPhysics(device: device, library: library, guides: rig.guides, names: rig.names,
                                     rest: rig.rest, character: .lumine)
        var options = CompanionOptions()
        options.simHz = 120
        options.iterations = 6
        options.collisions = 3
        func pose(_ tick: Int) -> [simd_float4x4] {
            Array(repeating: translation(Float(tick) * 0.002), count: rig.names.count)
        }
        // Replay the same 100 ms of constant-speed motion, including a frame
        // shorter than a tick and one frame that requires four substeps.
        func replay(_ ticks: [Int]) throws -> [Offset] {
            var elapsed = 0
            var frames: [Frame] = [(0, pose(0))]
            for n in ticks {
                elapsed += n
                frames.append((Float(n) / 240, pose(elapsed)))
            }
            return try run(solver, queue, options, frames)
        }
        let regular = try replay(Array(repeating: 2, count: 12))
        let irregular = try replay([1, 7, 3, 5, 1, 7])
        XCTAssertEqual(regular.count, rig.guides.count * 6)
        XCTAssertEqual(regular.count, irregular.count)
        var peaks = [Float](repeating: 0, count: 3)
        var divergence: Float = 0
        for (id, guide) in rig.guides.enumerated() {
            XCTAssertEqual(irregular[id * 6], .zero)
            for j in 0..<6 {
                let i = id * 6 + j
                let travel = simd_length(irregular[i])
                XCTAssertTrue(travel.isFinite)
                let limit: Float = [0.028, 0.115, 0.045][guide.kind]
                XCTAssertLessThanOrEqual(travel, limit * guide.mobility[j] + 1e-5)
                peaks[guide.kind] = max(peaks[guide.kind], travel)
                divergence = max(divergence, simd_distance(regular[i], irregular[i]))
            }
        }
        XCTAssertGreaterThan(peaks[1], 0.0001)
        XCTAssertLessThan(divergence, 0.0005)
        let paused = try run(solver, queue, options, [(0.7, pose(120))], reset: false)
        XCTAssertTrue(paused.allSatisfy { $0 == .zero })
    }

    @MainActor func testSupportedTissueRespondsToImpulseAndSettlesWithoutDrift() throws {
        let (device, library, queue) = try makeMetal()
        let points = (0..<6).map { SIMD3<Float>(0.08, 1.25, 0.014 * Float($0)) }
        let options = CompanionOptions.preset(.cinematic)
        func peak(_ support: Float) throws -> Float {
            var guide = YunaGuide(bone: 0, kind: 0, points: points, mobility: [0,0.3,0.5,0.7,0.9,1])
            guide.tissue = .init(coverage: 1, support: support)
            let solver = try YunaPhysics(device: device, library: library, guides: [guide],
                                         names: ["Root"], rest: [.zero], adultCharacter: true)
            let start: Frame = (0, [translation(0)])
            let moved: Frame = (1/60, [translation(0.014)])
            let response = try run(solver, queue, options, [start, moved, moved])
            XCTAssertEqual(response[0], .zero)
            XCTAssertTrue(response.allSatisfy { length($0) < 0.022 })
            XCTAssertLessThan(response[5].x, -0.0001)
            let settled = try run(solver, queue, options, Array(repeating: moved, count: 100), reset: false)
            XCTAssertLessThan(length(settled[5]), 0.0004)
            return abs(response[5].x)
        }
        let light = try peak(0.1)
        let firm = try peak(1)
        XCTAssertLessThan(firm, light)
    }

    @MainActor func testPoseCutTransportsGuideBendWithoutASecondImpulse() throws {
        let (device, library, queue) = try makeMetal()
        let points = (0..<6).map { SIMD3<Float>(0.08, 1.55 - Float($0) * 0.027, 0) }
        let guide = YunaGuide(bone: 0, kind: 1, points: points, mobility: [0,0.2,0.4,0.6,0.8,1], role: "lock")
        let solver = try YunaPhysics(device: device, library: library, guides: [guide], names: ["Root"], rest: [.zero])
        var options = CompanionOptions.preset(.high)
        options.simHz = 60
        let start: Frame = (0, [translation(0)])
        let moving: Frame = (1/60, [translation(0.012)])
        var cut = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [0,1,0]))
        cut.columns.3.x = 0.64
        let turned: Frame = (1/60, [cut])
        // At exactly one simulation tick per frame, the display samples
        // the older tick expressed in the current joint's orientation.
        let before = try run(solver, queue, options, [start, moving, turned])
        let after = try run(solver, queue, options, [turned], reset: false)
        XCTAssertGreaterThan(abs(before[5].z), 0.0005)
        XCTAssertEqual(before[5].x, 0, accuracy: 1e-5)
        for i in 0..<6 { XCTAssertLessThan(distance(after[i], before[i]), 0.00001) }
        let settled = try run(solver, queue, options, Array(repeating: turned, count: 180), reset: false)
        XCTAssertLessThan(length(settled[5]), 0.0005)
    }

    @MainActor func testHairLagsAnImpulseSettlesAndRespondsToMovingHeadCollider() throws {
        let (device, library, queue) = try makeMetal()
        let points = (0..<6).map { SIMD3<Float>(0.081, 1.55 - Float($0) * 0.012, -0.0055) }
        let guide = YunaGuide(bone: 0, kind: 1, points: points, mobility: [0, 1, 1, 1, 1, 1])
        let solver = try YunaPhysics(device: device, library: library, guides: [guide],
                                     names: ["Root", "CC_Base_Head"], rest: [.zero, [0, 1.452, -0.0245]])
        var options = CompanionOptions()
        options.simHz = 60
        options.hairPhysics = 3
        options.collisions = 3
        let start: Frame = (0, [translation(0), translation(0)])
        let moved: Frame = (1 / 60, [translation(0.018), translation(0)])
        let lag = try run(solver, queue, options, [start, moved, moved])
        XCTAssertEqual(lag[0], .zero)
        XCTAssertLessThan(lag[5].x, -0.001)
        let settled = try run(solver, queue, options,
                              Array(repeating: (0.1, moved.pose), count: 30), reset: false)
        XCTAssertLessThan(abs(settled[5].x), 0.0005)
        // Keep the guide fixed and move just the CC5 head capsule through it.
        let contact: Frame = (1 / 60, [translation(0), translation(0.008)])
        let pushed = try run(solver, queue, options, [start, contact, contact])
        XCTAssertEqual(pushed[0], .zero)
        // 70.2 mm capsule radius and 6 mm hair margin, translated 8 mm.
        XCTAssertEqual(0.081 + pushed[5].x - 0.008, 0.0762, accuracy: 0.0003)
    }
}

extension YunaPhysicsTests {
    private typealias Point = SIMD3<Float>
    private typealias Peaks = [String: Float]

    private func millimeters(_ values: Peaks) -> String {
        values.keys.sorted().map { $0 + "=" + String(format: "%.3f", values[$0]! * 1_000) }.joined(separator: " ")
    }

    @MainActor func testInstalledLooksRespondToTurnsStopsTiltsShakingAndBodyMotion() throws {
        let (device, library, queue) = try makeMetal()
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let looks = CompanionCharacter.installed
        guard !looks.isEmpty else { throw XCTSkip("Local PMX packs are optional") }
        for look in looks {
            let rig = try YunaRig.read(root, character: look)
            let solver = try YunaPhysics(device: device, library: library, guides: rig.guides, names: rig.names,
                                         rest: rig.rest, character: look)
            try stress(look, rig, solver, queue)
        }
    }

    @MainActor private func stress(_ look: CompanionCharacter, _ rig: YunaRig,
                                   _ solver: YunaPhysics, _ queue: MTLCommandQueue) throws {
        let head = try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_Head"))
        let pivot = Offset(rig.rest[head], 1)
        let neutral = Array(repeating: matrix_identity_float4x4, count: rig.names.count)
        func headPose(_ angle: Float, axis: Point = [0, 1, 0]) -> [simd_float4x4] {
            var pose = neutral
            var turn = simd_float4x4(simd_quatf(angle: angle, axis: axis))
            turn.columns.3 += pivot - turn * pivot
            for i in pose.indices {
                if i == head { pose[i] = turn }
                else if rig.parents[i] >= 0 { pose[i] = pose[rig.parents[i]] }
            }
            return pose
        }

        var previous = [Offset]()
        var peaks = Peaks()
        var maxStretch: Float = 0
        var maxStep: Float = 0
        var options = CompanionOptions.preset(.cinematic)
        let roles = try rig.guides.map { try XCTUnwrap($0.role, look.id) }
        var required: Set<String> = ["bust", "fringe", "lock", "hair", "skirt", "ribbon", "earring"]
        if look == .ribbon { required.insert("ear") }
        XCTAssertTrue(required.isSubset(of: roles), "\(look.id) missing \(required.subtracting(roles))")

        // Inputs are only rigid joint transforms. Every observed offset comes
        // from the production fixed-step Metal kernels, including interpolation.
        @discardableResult
        func step(_ dt: Float, _ pose: [simd_float4x4], reset: Bool = false, translated: Bool = false) throws -> Float {
            let frame = try run(solver, queue, options, [(dt, pose)], reset: reset)
            guard frame.count == rig.guides.count * 6 else { throw YunaRig.Failure.invalidAsset }
            if reset || dt > 0.125 {
                XCTAssertTrue(frame.allSatisfy { $0 == .zero }, "\(look.id) stale state after reset")
                previous = frame
                peaks = [:]
                return 0
            }
            var change: Float = 0
            for (g, guide) in rig.guides.enumerated() {
                let role = roles[g]
                let radius: Float = [0.028, 0.115, 0.045][guide.kind]
                for j in guide.points.indices {
                    let i = g * 6 + j
                    let d = simd_length(frame[i])
                    guard d.isFinite, frame[i].w == 0, j != 0 || d == 0, d <= radius * guide.mobility[j] + 1e-5 else {
                        XCTFail("\(look.id) \(role) invalid displacement at \(i) \(frame[i])")
                        throw YunaRig.Failure.invalidAsset
                    }
                    peaks[role] = max(peaks[role, default: 0], d)
                    change = max(change, simd_distance(previous[i], frame[i]))
                    // For pure translations the posed rest edge is unchanged
                    // across both ticks contributing to the display sample.
                    if translated && j > 0 {
                        let edge = guide.points[j] - guide.points[j - 1]
                        let diff = frame[i] - frame[i - 1]
                        let stretch = simd_length(edge + Point(diff.x, diff.y, diff.z)) / simd_length(edge) - 1
                        maxStretch = max(maxStretch, stretch)
                        let limit: Float = [0.10, 0.035, 0.06][guide.kind]
                        if !stretch.isFinite || stretch > limit + 0.002 {
                            XCTFail("\(look.id) \(role) edge \(i) excess stretch \(stretch)")
                            throw YunaRig.Failure.invalidAsset
                        }
                    }
                }
            }
            maxStep = max(maxStep, change)
            previous = frame
            return change
        }

        try step(0, neutral, reset: true)
        try step(1 / 15, neutral)
        XCTAssertLessThan(peaks.values.max() ?? 1, 0.00001, "\(look.id) drift at rest")

        // Turn 60 degrees in 133 ms. Freeze every joint and measure both
        // immediate follow-through and the worst step in the final quiet window.
        for i in 1...8 { try step(1 / 60, headPose(Float(i) * .pi / 24)) }
        let turn = peaks
        let stopped = headPose(.pi / 3)
        var follow: Float = 0
        for _ in 0..<8 { follow = max(follow, try step(1 / 60, stopped)) }
        for _ in 0..<48 { try step(1 / 24, stopped) }
        var jitter: Float = 0
        for _ in 0..<12 { jitter = max(jitter, try step(1 / 60, stopped)) }
        XCTAssertGreaterThan(turn["lock", default: 0], 0.001, look.id)
        XCTAssertGreaterThan(follow, 0.0001, look.id)
        XCTAssertLessThan(jitter, 0.0005, look.id)

        try step(0, neutral, reset: true)
        for i in 1...48 { try step(1 / 24, headPose(Float(i) * .pi / 288, axis: [0, 0, 1])) }
        let tilt = peaks["lock", default: 0]
        XCTAssertGreaterThan(tilt, 0.0001, look.id)

        // Four cycles at 2 Hz. Frame intervals range from 1/240 through
        // 1/20 second, exercising frames with zero and multiple solver ticks.
        try step(0, neutral, reset: true)
        var time = 0
        for _ in 0..<12 {
            for ticks in [1, 7, 2, 8, 10, 12] {
                time += ticks
                try step(Float(ticks) / 240, headPose(0.6 * sin(Float(time) * .pi / 60)))
            }
        }
        let shake = peaks["lock", default: 0]
        XCTAssertGreaterThan(shake, 0.001, look.id)

        // Large lateral body excursion at 15 fps with the low preset.
        options = .preset(.low)
        try step(0, neutral, reset: true)
        for x in [Float(0.08), 0.16, 0.24, 0.32, 0.32, 0.24, 0.16, 0.08, 0, 0] {
            try step(1 / 15, Array(repeating: translation(x), count: neutral.count), translated: true)
        }
        let body = peaks
        for role in required {
            XCTAssertGreaterThan(body[role, default: 0], 0.00001, "\(look.id) inactive \(role)")
        }
        let longHair = max(body["lock", default: 0], body["tail", default: 0])
        XCTAssertGreaterThan(longHair, body["fringe", default: 0], look.id)
        XCTAssertGreaterThan(longHair, body["bust", default: 0], look.id)
        try step(0.5, neutral)
        try step(1 / 15, neutral)
        XCTAssertLessThan(peaks.values.max() ?? 1, 0.00001, "\(look.id) residual velocity after pause")
        print("YUNA_XPBD", look.id, "mm", millimeters(["turnLock": turn["lock"] ?? 0, "follow": follow,
              "quietStep": jitter, "tiltLock": tilt, "shakeLock": shake, "maxStep": maxStep]),
              "maxStretchPct", String(format: "%.2f", maxStretch * 100), "body_mm", millimeters(body))
    }

    @MainActor func testInstalledSkinMatchesEveryPackedGuideBinding() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let source = try CompanionStage.shaderSource(in: root)
        let library = try device.makeLibrary(source: source, options: nil)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let looks = CompanionCharacter.installed
        guard !looks.isEmpty else { throw XCTSkip("Local PMX packs are optional") }
        for look in looks {
            try autoreleasepool {
                let asset = try YunaAsset(device: device, library: library, root: root, character: look)
                let data = try Data(contentsOf: look.folder(in: root).appendingPathComponent("Vertex.bin"), options: .mappedIfSafe)
                try checkSurface(asset, look, data, queue)
            }
        }
    }

    @MainActor private func checkSurface(_ asset: YunaAsset, _ look: CompanionCharacter,
                                         _ vertices: Data, _ queue: MTLCommandQueue) throws {
        let rig = asset.rig
        guard vertices.count == rig.vertices * 84, asset.points.length == rig.vertices * 36 else {
            throw YunaRig.Failure.invalidBuffer(look.id)
        }
        // Identical final joint palettes cancel ordinary skinning. The sole
        // difference between the two surfaces is the solver's history.
        func surface(_ positions: [Float]) throws -> MTLBuffer {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            for (i, x) in positions.enumerated() {
                let pose = Array(repeating: translation(x), count: rig.names.count)
                guard asset.deform(command: command, pose: pose, expressions: [:], delta: 1 / 60,
                                   reset: i == 0, options: .preset(.cinematic)) else {
                    throw YunaRig.Failure.invalidAsset
                }
            }
            let result = try XCTUnwrap(queue.device.makeBuffer(length: asset.points.length, options: .storageModeShared))
            let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
            blit.copy(from: asset.points, sourceOffset: 0, to: result, destinationOffset: 0, size: result.length)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            XCTAssertEqual(command.status, .completed)
            return result
        }
        let baseline = try surface([0.04])
        let moving = try surface([0, 0.02, 0.04])
        let offsets = asset.physics.output.contents().assumingMemoryBound(to: Offset.self)
        var coverage = Set<Int>()
        var peaks = Peaks()
        var worst: Float = 0
        var normalChange: Float = 0
        // Evaluate the Hermite basis directly. Limit each tangent to the
        // smaller signed secant and flatten it at a local extremum.
        func tangent(_ a: Offset, _ b: Offset) -> Offset {
            var result = Offset.zero
            for c in 0..<3 where a[c] * b[c] > 0 {
                result[c] = abs(a[c]) < abs(b[c]) ? a[c] : b[c]
            }
            return result
        }
        func sample(_ id: Int, _ at: Float) -> Offset {
            let j = min(4, Int(at * 5))
            let i = 6 * id + j
            let t = at * 5 - Float(j)
            let u = 1 - t
            let d = offsets[i + 1] - offsets[i]
            let a = j == 0 ? d : tangent(offsets[i] - offsets[i - 1], d)
            let b = j == 4 ? d : tangent(d, offsets[i + 2] - offsets[i + 1])
            let position = (u * u * (1 + 2 * t)) * offsets[i] + (t * t * (1 + 2 * u)) * offsets[i + 1]
            return position + (u * u * t) * a - (t * t * u) * b
        }
        try vertices.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let rest = baseline.contents().assumingMemoryBound(to: Float.self)
            let live = moving.contents().assumingMemoryBound(to: Float.self)
            for v in 0..<rig.vertices {
                var expected = Offset.zero
                var dominant = -1
                var strongest: Float = 0
                var sum: Float = 0
                for k in 0..<4 {
                    // YunaRest has four UInt16 ids followed by two half4s.
                    let address = 84 * v + 56 + 2 * k
                    let weight = Float(bytes.load(fromByteOffset: address + 8, as: Float16.self))
                    guard (0...1).contains(weight) else { throw YunaRig.Failure.invalidBuffer("weight \(v)") }
                    if weight == 0 { continue }
                    let id = Int(bytes.load(fromByteOffset: address, as: UInt16.self))
                    let at = Float(bytes.load(fromByteOffset: address + 16, as: Float16.self))
                    guard rig.guides.indices.contains(id), (0...1).contains(at) else {
                        throw YunaRig.Failure.invalidBuffer("binding \(v)")
                    }
                    coverage.insert(id)
                    if weight > strongest {
                        strongest = weight
                        dominant = id
                    }
                    sum += weight
                    expected += weight * sample(id, at)
                }
                let p = v * 9
                let actual = Offset(live[p] - rest[p], live[p+1] - rest[p+1], live[p+2] - rest[p+2], 0)
                let error = simd_distance(actual, expected)
                let n = Point(live[p+3], live[p+4], live[p+5])
                let initial = Point(rest[p+3], rest[p+4], rest[p+5])
                guard abs(simd_length(n) - 1) < 0.002, abs(simd_length(initial) - 1) < 0.002 else {
                    return XCTFail("\(look.id) invalid vertex normal \(v)")
                }
                normalChange = max(normalChange, simd_distance(n, initial))
                guard sum <= 1.002, error.isFinite, error < 0.00001 else {
                    return XCTFail("\(look.id) vertex \(v) weight \(sum), skin error \(error) m")
                }
                worst = max(worst, error)
                if dominant >= 0, let role = rig.guides[dominant].role {
                    peaks[role] = max(peaks[role, default: 0], simd_length(actual))
                }
            }
        }
        XCTAssertGreaterThan(normalChange, 0.0001, "\(look.id) frozen shading normals")
        XCTAssertEqual(coverage, Set(rig.guides.indices), "\(look.id) unbound guides")
        for role in Set(rig.guides.compactMap(\.role)) {
            XCTAssertGreaterThan(peaks[role, default: 0], 0.00001, "\(look.id) static \(role) surface")
        }
        print("YUNA_SKIN_MM", look.id, millimeters(peaks), "maxError_mm", String(format: "%.6f", worst * 1_000))
    }
}

extension YunaPhysicsTests {
    func testOpenANIGarmentUsesPlayerAxesAndEmptyBandSentinels() throws {
        let none = OpenANIGarment()
        XCTAssertEqual(none.values.count, 18 * 8)
        XCTAssertEqual(Array(none.values.prefix(8)), [10,-10,10,-10,-10,-10,-10,-10])
        XCTAssertEqual(none.descriptor, Array(repeating: 0, count: 162))
        let guides = [(0.15,0.1),(-0.07,0.1),(0.15,-0.1),(-0.07,-0.1)].map { x, z in
            YunaGuide(bone: 0, kind: 2, points: [Point(Float(x), 1, Float(z)), Point(Float(x), 0.8, Float(z))],
                      mobility: [0,1], role: "skirt")
        }
        let cloth = OpenANIGarment(guides: guides, names: ["CC_Base_Hip"], rest: [[0,1,0]])
        let row = 13
        XCTAssertEqual(cloth.values[8 * row], -0.15, accuracy: 1e-6)
        XCTAssertEqual(cloth.values[8 * row + 1], 0.07, accuracy: 1e-6)
        XCTAssertEqual(cloth.values[8 * row + 4], 0.17 / sqrt(2), accuracy: 1e-6)
        XCTAssertEqual(cloth.values[8 * row + 6], 0.25 / sqrt(2), accuracy: 1e-6)
        XCTAssertEqual(cloth.descriptor[row], 1)
        XCTAssertEqual(cloth.descriptor[18 + 8 * row], -0.45, accuracy: 1e-6)
        XCTAssertGreaterThan(cloth.correction([0.13,-0.1,0.0], side: 1).x, 0)
        XCTAssertEqual(cloth.correction([0.19,-0.1,0.1], side: 1), .zero)
        XCTAssertEqual(cloth.correction([0.13,0.2,0.1], side: 1), .zero)
    }

    @MainActor func testGeneratedFeetLockDuringSlowRootDriftAndReleaseOnLift() throws {
        let names = ["Hip","L_Thigh","L_Calf","L_Foot","R_Thigh","R_Calf","R_Foot"]
        let index = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset) })
        let rest: [Point] = [[0,0.9,0], [0.08,0.88,0],[0.08,0.48,0.03],[0.08,0.08,0],
                             [-0.08,0.88,0],[-0.08,0.48,0.03],[-0.08,0.08,0]]
        let legs = CompanionFootwork(index:index, rest:rest, parents:[-1,0,1,2,0,4,5])
        XCTAssertTrue(legs.supportsLegs)
        for frame in 0..<80 {
            var poses = Array(repeating: matrix_identity_float4x4, count: rest.count)
            poses[0] = translation(min(Float(frame), 60) * 0.0004)
            if frame > 60 {
                let q = simd_quatf(angle: 0.72, axis: [1,0,0])
                poses[2] = simd_float4x4(q)
                poses[2].columns.3 = Offset(rest[2] - q.act(rest[2]), 1)
            }
            legs.prepare([], dt: 1/60, locals: &poses)
            legs.resolveGenerated(dt: 1/60, locals: &poses)
            let ankle = poses[0] * poses[1] * poses[2] * poses[3] * Offset(rest[3], 1)
            if frame == 60 {
                XCTAssertEqual(ankle.x, rest[3].x, accuracy: 0.001)
                XCTAssertGreaterThan(legs.contact.x, 0.98)
            }
            if frame == 79 {
                XCTAssertGreaterThan(ankle.y, rest[3].y + 0.035)
                XCTAssertLessThan(legs.contact.x, 0.01)
                XCTAssertGreaterThan(legs.contact.y, 0.98)
                var interrupted = Array(repeating: matrix_identity_float4x4, count: rest.count)
                legs.apply([], dt: 1/60, locals: &interrupted)
                let parent = interrupted[0] * interrupted[1] * interrupted[2] * interrupted[3]
                let after = parent * Offset(rest[3], 1)
                XCTAssertLessThan(distance(ankle, after), 0.015, "free foot must land before returning to stance")
            }
        }
    }
}

extension YunaPhysicsTests {
    /// Deterministic stress pose for the actual packed clothes. Can run
    /// without a GPU or a model pack, and never claims neural inference.
    @MainActor func testColdArrivalStartsOutsideClothingWithoutArmKick() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        for look in CompanionCharacter.installed {
            let rig = try YunaRig.read(root, character: look)
            let data = try Data(contentsOf: look.folder(in: root).appendingPathComponent("Vertex.bin"))
            let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 12)
            actor.garment = data.withUnsafeBytes {
                OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest, vertices: $0)
            }
            let hands = try ["L_Hand","R_Hand"].map { try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + $0)) }
            var entrance = CompanionArrival(variation: 0.4)
            var c = MotionContext()
            var first = [Point](), drift: Float = 0
            // Reproduce the first 300 ms of asynchronous pack loading.
            for tick in 0...18 {
                c.arrival = entrance.advance(dt: 1/60, context: c, phase: "idle", character: look, recent: false)
                let palette = actor.update(dt: 1/60, phase: "idle", emotion: "calm", visemes: [:], energy: 0,
                                           animation: 3, facial: 3, reduced: false, context: c).bones
                for (side, i) in hands.enumerated() {
                    let p = palette[i] * Offset(rig.rest[i], 1)
                    let hand = Point(p.x, p.y, p.z)
                    if tick == 0 { first.append(hand) }
                    drift = max(drift, distance(hand, first[side]))
                }
            }
            print("Cold wrist", look.id, drift)
            XCTAssertLessThan(drift, 0.030, look.id)
        }
    }

    @MainActor func testHipContactTracksBothWaistPatchesThroughSupportShift() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        for look in CompanionCharacter.installed {
            let rig = try YunaRig.read(root, character: look)
            let data = try Data(contentsOf: look.folder(in: root).appendingPathComponent("Vertex.bin"))
            let actor = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, seed: 12)
            actor.garment = data.withUnsafeBytes {
                OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest, vertices: $0)
            }
            XCTAssertEqual(actor.garment.waist.count, 2)
            var c = MotionContext()
            c.cue([.handsHips])
            func slot(_ key: String) throws -> Int { try XCTUnwrap(rig.names.firstIndex(of: "CC_Base_" + key)) }
            let hip = try slot("Hip")
            var support: Float = 0, gap: Float = 0, wristBend: Float = 0, speed: Float = 0
            var prior = [Point](repeating: .zero, count: 2)
            var contacts = 0
            for step in 0..<260 {
                let m = actor.update(dt: 1/60, phase: "idle", emotion: "calm", visemes: [:], energy: 0,
                                     animation: 3, facial: 3, reduced: false, context: c).bones
                let progress = actor.strokes.first { $0.action == .handsHips }?.progress ?? 0
                func point(_ i: Int) -> Point {
                    let p = m[i] * Offset(rig.rest[i],1)
                    return Point(p.x,p.y,p.z)
                }
                if progress > 0.20 && progress < 0.31 {
                    support = max(support, abs(point(hip).x - rig.rest[hip].x))
                }
                for (id, side) in ["L_","R_"].enumerated() {
                    let hand = try slot(side+"Hand"), mid = try slot(side+"Mid1")
                    let center = point(hand) + (point(mid) - point(hand)) * 0.58
                    if step > 0 { speed = max(speed, distance(prior[id],center) * 60) }
                    prior[id] = center
                    guard progress > 0.52, progress < 0.64 else { continue }
                    contacts += 1
                    let patch = actor.garment.waist[id]
                    let surface = patch.posed { m[$0] }
                    gap = max(gap, distance(center, surface.point + patch.pad * surface.normal))
                    let q = simd_quatf(m[rig.parents[hand]]).inverse * simd_quatf(m[hand])
                    wristBend = max(wristBend, 2 * acos(min(1, abs(q.real))))
                }
            }
            print("Waist",look.id,"contacts",contacts,"gap",gap,"shift",support,"bend",wristBend,"speed",speed)
            XCTAssertGreaterThan(contacts, 12)
            XCTAssertLessThan(gap, 0.012, look.id)
            XCTAssertGreaterThan(support, 0.013)
            XCTAssertLessThan(wristBend, 1.07)
            XCTAssertLessThan(speed, 2.8, look.id)
        }
    }

    @MainActor func testInstalledGarmentsCorrectCloseArmPoseAndHoldStance() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let installed = CompanionCharacter.installed
        guard !installed.isEmpty else { throw XCTSkip("No local rig bundles") }
        for character in installed {
            let rig = try YunaRig.read(root, character: character)
            let bytes = try Data(contentsOf: character.folder(in: root).appendingPathComponent("Vertex.bin"),
                                 options: .mappedIfSafe)
            let garment = bytes.withUnsafeBytes {
                OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest, vertices: $0)
            }
            let names = rig.names.map { $0.hasPrefix("CC_Base_") ? String($0.dropFirst(8)) : $0 }
            let index = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset) })
            let hip = try XCTUnwrap(index["Hip"])
            let feet = CompanionFootwork(index: index, rest: rig.rest, parents: rig.parents)
            let arms = CompanionGestureIK(index: index, rest: rig.rest, parents: rig.parents)
            arms.garment = garment
            XCTAssertTrue(garment.values.allSatisfy(\.isFinite))
            guard rig.guides.contains(where: { $0.role == "skirt" }) else { continue }
            XCTAssertTrue(garment.present)
            let ankles = try ["L_Foot","R_Foot"].map { try XCTUnwrap(index[$0]) }
            var start = [Point]()
            var initial: Float = 0, final: Float = 0, drift: Float = 0
            for frame in 0..<180 {
                let dt: Float = frame.isMultiple(of: 3) ? 1/30 : 1/120
                var pose = Array(repeating: matrix_identity_float4x4, count: names.count)
                pose[hip].columns.3.x = sin(Float(frame) * 0.027) * 0.012
                let hands = [("L_", Float(1)), ("R_", Float(-1))]
                for (prefix, side) in hands {
                    let joint = try XCTUnwrap(index[prefix + "Upperarm"])
                    let q = simd_quatf(angle: side * -0.76, axis: [0,0,1])
                    pose[joint] = simd_float4x4(q)
                    pose[joint].columns.3 = Offset(rig.rest[joint] - q.act(rig.rest[joint]),1)
                }
                feet.prepare([], dt: dt, locals: &pose)
                feet.resolveGenerated(dt: dt, locals: &pose)
                func joint(_ i: Int) -> Point {
                    var p = Offset(rig.rest[i],1)
                    var j = i
                    while j >= 0 {
                        p = pose[j] * p
                        j = rig.parents[j]
                    }
                    return Point(p.x, p.y, p.z)
                }
                func overlap() -> Float {
                    var depth: Float = 0
                    let origin = joint(hip)
                    for (prefix, sign) in hands {
                        for name in ["Forearm","Hand","Mid1","Mid2","Mid3"] {
                            guard let id = index[prefix + name] else { continue }
                            let p = joint(id) - origin
                            depth = max(depth, length(garment.correction(p, side: sign)))
                        }
                    }
                    return depth
                }
                initial = max(initial, overlap())
                arms.resolveGarment(dt: dt, locals: &pose)
                if frame >= 60 { final = max(final, overlap()) }
                for (i, ankle) in ankles.enumerated() {
                    let p = joint(ankle)
                    if frame == 0 { start.append(p) }
                    drift = max(drift, distance(start[i],p))
                }
                XCTAssertTrue(pose.allSatisfy { abs($0.determinant - 1) < 0.001 })
            }
            XCTAssertLessThan(drift, 0.0002, character.id)
            XCTAssertGreaterThan(initial, 0.01, character.id)
            XCTAssertLessThan(final, 0.003, character.id)
        }
    }
}

#if DEBUG
/// Independent rigid vertices on both sides of each joint. No morphs, cloth
/// weights or CPU-side guesses about a skinning matrix's coordinate system.
@MainActor final class ArmSurfaceProbe {
    private let asset: YunaAsset
    private let queue: MTLCommandQueue
    private let snapshot: MTLBuffer
    private let vertices: [(Int, Int, SIMD4<Float>)]
    private(set) var worst: Float = 0
    private(set) var frames = 0

    init(root: URL, rig: YunaRig, data: Data) throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: CompanionStage.shaderSource(in: root), options: nil)
        asset = try YunaAsset(device: device, library: library, root: root, character: .lumine)
        queue = try XCTUnwrap(device.makeCommandQueue())
        let names = ["L_","R_"].flatMap { side in ["Upperarm","Forearm","Hand"].map { "CC_Base_" + side + $0 } }
        let slots = try names.map { try XCTUnwrap(rig.names.firstIndex(of: $0)) }
        vertices = try data.withUnsafeBytes { bytes -> [(Int,Int,SIMD4<Float>)] in
            try slots.map { joint in
                let start = try XCTUnwrap(stride(from: 0, to: bytes.count, by: 84).first { base in
                    Int(bytes[base+32]) == joint &&
                    bytes.loadUnaligned(fromByteOffset: base+40, as: Float16.self) == 1 &&
                    bytes.loadUnaligned(fromByteOffset: base+64, as: UInt64.self) == 0
                })
                let p = bytes.loadUnaligned(fromByteOffset: start, as: SIMD4<Float>.self)
                return (start / 84, joint, SIMD4(p.x,p.y,p.z,1))
            }
        }
        snapshot = try XCTUnwrap(device.makeBuffer(length: names.count * 12, options: .storageModeShared))
    }

    func verify(_ palette: [simd_float4x4], dt: Float) throws {
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertTrue(asset.deform(command: command, pose: palette, expressions: [:], delta: dt,
                                   reset: frames == 0, options: .preset(.medium)))
        let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        for (i, vertex) in vertices.enumerated() {
            blit.copy(from: asset.points, sourceOffset: 36 * vertex.0, to: snapshot, destinationOffset: i * 12, size: 12)
        }
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let raw = snapshot.contents().assumingMemoryBound(to: Float.self)
        for (i, vertex) in vertices.enumerated() {
            let p = palette[vertex.1] * vertex.2
            let difference = distance(SIMD3(p.x,p.y,p.z), SIMD3(raw[3*i],raw[3*i+1],raw[3*i+2]))
            XCTAssertTrue(difference.isFinite)
            worst = max(worst, difference)
        }
        frames += 1
    }
}
#endif
