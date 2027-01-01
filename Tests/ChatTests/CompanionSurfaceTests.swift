import Foundation
import Metal
import XCTest
import SwiftUI
import simd
@testable import Veloxity

final class CompanionSurfaceTests: XCTestCase {
    func testStageKeepsTextAndVoiceInsideTheSafeColumn() throws {
        // The hosting view may already have consumed the status strip or may still span the window.
        for width in [CGFloat(860), 954] {
            for rtl in [false, true] {
                let layout = CompanionStageLayout(size: CGSize(width: width, height: 640), right: 954 - width,
                                                  rail: CompanionRail(centerX: 905, top: 137), rtl: rtl)
                XCTAssertTrue(layout.split)
                XCTAssertLessThanOrEqual(layout.contentWidth + 12, 905 - 23)
                XCTAssertGreaterThanOrEqual(layout.readingWidth, 360)
                XCTAssertGreaterThan(layout.portraitWidth, 280)
                XCTAssertEqual(layout.portraitWidth + layout.readingWidth, layout.contentWidth, accuracy: 0.01)
                let center = (layout.lensOffset + 0.5) * 954
                let expected = rtl ? layout.contentWidth - layout.portraitWidth / 2 : layout.portraitWidth / 2
                XCTAssertEqual(center, expected, accuracy: 0.01)
                XCTAssertEqual(try XCTUnwrap(layout.controls).top, 137)
            }
        }
    }

    @MainActor func testDuoRailDoesNotExpandTheSafeLayoutProposal() {
        let safe = CGSize(width: 860, height: 640)
        let rail = CompanionRail(centerX: 905, top: 137)
        let host = UIHostingController(rootView: ZStack {
            Color.clear
            CompanionRailButtons(rail: rail) {
                ForEach(0..<3) { _ in Circle().frame(width: 46, height: 46) }
            }
        })
        XCTAssertEqual(host.sizeThatFits(in: safe).width, safe.width, accuracy: 0.5)
    }

    @MainActor func testReadingBesideThePortraitKeepsItsLensAndHaloAligned() throws {
        let bond = CompanionBond()
        bond.reduced = true
        bond.sideBySide = true
        bond.center = 0.225
        bond.shot = .overview
        let initial = try XCTUnwrap(bond.frame(1 / 60, span: 1.34))
        bond.scroll = 1.8
        let after = try XCTUnwrap(bond.frame(1 / 60, span: 1.34))
        XCTAssertEqual(initial.shift, after.shift, accuracy: 0.001)
        XCTAssertEqual(initial.span, after.span, accuracy: 0.001)
        let glow = bond.glow(1 / 60, tip: nil, held: 0, aspect: 1.42)
        XCTAssertEqual(glow.edge.y, 0.225, accuracy: 0.001)
        XCTAssertGreaterThan(glow.edge.w, 1)
        bond.sideBySide = false
        XCTAssertLessThan(try XCTUnwrap(bond.frame(1 / 60, span: 1.34)).shift, after.shift)
    }

    func testStageReflowsInSplitViewAndOnRotation() {
        for size in [CGSize(width: 1024, height: 1348), CGSize(width: 1348, height: 980), CGSize(width: 744, height: 450)] {
            let layout = CompanionStageLayout(size: size)
            XCTAssertTrue(layout.split)
            XCTAssertGreaterThanOrEqual(layout.readingWidth, 360)
            XCTAssertLessThanOrEqual(layout.readingWidth, 610)
            XCTAssertLessThan(layout.lensOffset, 0)
        }
        let phone = CompanionStageLayout(size: CGSize(width: 420, height: 850))
        XCTAssertFalse(phone.split)
        XCTAssertNil(phone.controls)
        XCTAssertEqual(phone.lensOffset, 0)
        XCTAssertEqual(phone.contentWidth, 420)
    }

    private typealias Q = CompanionSurfaceQuery

    // Two overlapping triangles, reversed winding on the near one. Duplicated
    // rear faces force internal BVH traversal even in this tiny fixture.
    private func fixture(cutout: Bool = false) throws -> (Q.Mesh, [Float]) {
        var bind = Data(), points: [Float] = []
        func pack<T>(_ value: T) { withUnsafeBytes(of: value) { bind.append(contentsOf: $0) } }
        for i in 0..<6 {
            let x: [Float] = [-0.5, 0.5, 0], y: [Float] = [-0.5, -0.5, 0.5]
            let p: [Float] = [x[i % 3], y[i % 3], i < 3 ? 0.25 : 0.8, 0, 0, 1, x[i % 3] + 0.5, y[i % 3] + 0.5]
            points += p + [1]
            for v in p { pack(v) }
            pack(UInt8(i % 3 == 2 ? 1 : 0))
            bind.append(Data(count: 7))
            pack(Float16(1))
            bind.append(Data(count: 22))
            pack(Float16(0.75))
            bind.append(Data(count: 6))
            pack(Float16(y[i % 3] + 0.5))
            bind.append(Data(count: 10))
        }
        let rear = Array(repeating: [3, 4, 5] as [UInt32], count: 36).flatMap { $0 }
        let source = Q.Source(rest: bind, indices: [0, 2, 1] + rear, materials: [
            .init(start: 0, count: 1, name: "bangs", kind: 12, layer: 6, region: 0, mask: 0),
            .init(start: 1, count: 36, name: "face", kind: 11, layer: 2, region: 1)
        ], names: ["CC_Base_Head", "CC_Base_L_Eye"], guideRoles: ["bang"], eye: [0.035, 0, 0])
        let mask = [UInt8](repeating: cutout ? 0 : 255, count: Q.Material.pixels)
        return (try XCTUnwrap(Q.Mesh(source, alpha: mask)), points)
    }

    private func frame(_ mesh: Q.Mesh, _ points: [Float], time: Double = 0) throws -> Q.Snapshot {
        try XCTUnwrap(Q.Snapshot(mesh: mesh, storage: .cpu(points), camera: matrix_identity_float4x4,
                                 eye: [0, 0, -1], time: time))
    }

    func testNearestTwoSidedHitCarriesUVSkinAndGuideCoordinates() throws {
        let (mesh, points) = try fixture()
        let snapshot = try frame(mesh, points)
        let hit = try XCTUnwrap(snapshot.hit([0.5, 0.5]))
        XCTAssertEqual(hit.vertices, [0, 2, 1])
        XCTAssertEqual(hit.barycentric, [0.25, 0.5, 0.25])
        XCTAssertEqual(hit.body, .hair)
        XCTAssertEqual(hit.position, [0, 0, 0.25])
        XCTAssertEqual(hit.normal, [0, 0, -1])
        XCTAssertEqual(hit.uv, [0.5, 0.5])
        XCTAssertEqual(hit.weights, [0: 0.5, 1: 0.5])
        XCTAssertEqual(hit.guideWeights[0], 0.75)
        XCTAssertEqual(hit.guidePosition[0], 0.5)
        XCTAssertNil(snapshot.hit([0, 0]))
        XCTAssertNil(snapshot.hit([-0.5, 0.5]))
        XCTAssertNil(snapshot.hit([.nan, 0.5]))
    }

    func testAnchorFollowsDeformationWithoutChangingTrianglesOrActors() throws {
        let (mesh, points) = try fixture()
        let initial = try frame(mesh, points)
        let anchor = try XCTUnwrap(initial.hit([0.5, 0.5])).anchor
        var moved = points
        for i in 0..<3 { moved[i * 9] += 0.75 }
        moved[2 * 9 + 1] += 0.2
        let after = try frame(mesh, moved, time: 1)
        let tracked = try XCTUnwrap(after.track(anchor))
        XCTAssertEqual(tracked.anchor, anchor)
        let opposite = try XCTUnwrap(Q.Snapshot(mesh: mesh, storage: .cpu(moved), camera: matrix_identity_float4x4,
                                                eye: [0, 0, 1], time: 2))
        XCTAssertEqual(opposite.track(anchor)?.normal, tracked.normal)
        XCTAssertEqual(opposite.hit(tracked.screen)?.normal, -tracked.normal)
        XCTAssertEqual(tracked.time, 1)
        XCTAssertEqual(tracked.screen.x, 0.875, accuracy: 0.00001)
        XCTAssertEqual(tracked.screen.y, 0.45, accuracy: 0.00001)
        XCTAssertEqual(after.hit([0.5, 0.5])?.body, .face)
        XCTAssertEqual(after.hit(tracked.screen)?.triangle, anchor.triangle)
        let (other, data) = try fixture()
        XCTAssertNil(try frame(other, data).track(anchor))
        XCTAssertNil(after.track(.init(mesh: mesh.id, triangle: Int.max, barycentric: [1, 0, 0])))
        XCTAssertNil(after.track(.init(mesh: mesh.id, triangle: 0, barycentric: [.nan, 0, 0])))
    }

    func testCutoutDegenerateAndInvalidGeometry() throws {
        let (transparent, p) = try fixture(cutout: true)
        XCTAssertEqual(try frame(transparent, p).hit([0.5, 0.5])?.body, .face)
        let (solid, points) = try fixture()
        var bad = points
        bad[18] = bad[0]
        bad[19] = bad[1]
        XCTAssertEqual(try frame(solid, bad).hit([0.5, 0.5])?.body, .face)
        bad[0] = .nan
        XCTAssertNil(Q.Snapshot(mesh: solid, storage: .cpu(bad), camera: matrix_identity_float4x4, eye: .zero, time: 0))
        XCTAssertNil(Q.Snapshot(mesh: solid, storage: .cpu([]), camera: matrix_identity_float4x4, eye: .zero, time: 0))
    }

    func testProjectionCancelsTemporalJitter() throws {
        let (mesh, points) = try fixture()
        let jitter = SIMD2<Float>(0.001, -0.0004)
        var projection = matrix_identity_float4x4
        projection.columns.3.x += 2 * jitter.x
        projection.columns.3.y -= 2 * jitter.y
        let frame = try XCTUnwrap(Q.Snapshot(mesh: mesh, storage: .cpu(points), camera: projection,
                                             eye: [0, 0, -1], rasterOffset: jitter, time: 1))
        let hit = try XCTUnwrap(frame.hit([0.5, 0.5]))
        XCTAssertLessThan(simd_distance(hit.position, [0, 0, 0.25]), 1e-6)
        XCTAssertLessThan(simd_distance(hit.screen, [0.5, 0.5]), 1e-6)
    }

    func testEffectTiersPreserveThePrimarySilhouetteWithoutStacking() throws {
        for actor in CompanionCharacter.allCases {
            for emotion in CompanionEmotion.allCases {
                func layers(_ intensity: Float) -> [EffectEmitter] {
                    EffectLibrary.emitters(for: [.init(id: 1, emotion: emotion, intensity: intensity)], character: actor)
                }
                let small = layers(0.32), middle = layers(0.62), peak = layers(1)
                XCTAssertEqual(small.count, 1, emotion.rawValue)
                let primary = try XCTUnwrap(small.first)
                XCTAssertEqual(primary.count, 1)
                XCTAssertLessThanOrEqual(primary.delay, 0.10)
                XCTAssertTrue(peak.contains { $0.shape == primary.shape })
                XCTAssertFalse(middle.isEmpty)
                XCTAssertLessThanOrEqual(middle.count, 3)
                XCTAssertLessThanOrEqual(middle.map(\.count).reduce(0,+), peak.map(\.count).reduce(0,+))
            }
        }
    }

    @MainActor func testActualSkinnedReadbackAndPerspectiveProjection() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              CompanionCharacter.installed.contains(.lumine) else { throw XCTSkip("Requires Metal and Lumine") }
        let root = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets"))
        let library = try await device.makeLibrary(source: CompanionStage.shaderSource(in: root) + Q.alphaSource, options: nil)
        XCTAssertNotNil(library.makeFunction(name: "companionTouchCoverage"))
        let asset = try YunaAsset(device: device, library: library, root: root, character: .lumine)
        let query = try XCTUnwrap(Q(asset: asset, folder: CompanionCharacter.lumine.folder(in: root), library: library))
        let eye = SIMD3<Float>(0, asset.eyeHeight, 1)
        let vp = CompanionStage.perspective(0.8, 0.6, 0.035, 11) *
            CompanionStage.viewAt(eye, [0, asset.eyeHeight, 0])
        var previous: Q.Anchor?
        for iteration in 0..<2 {
            let pose = asset.motion.update(dt: 1/30, phase: "speaking", emotion: "warm",
                visemes: ["V_Open": 0.5], energy: 0.5, animation: 3, facial: 3, reduced: false)
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertTrue(asset.deform(command: command, pose: pose.bones, expressions: pose.morphs,
                                       delta: 1/30, reset: iteration == 0, options: .preset(.medium)))
            query.capture(command, asset: asset, viewProjection: vp, eye: eye, time: Double(iteration))
            command.commit()
            for _ in 0..<500 {
                if query.time == Double(iteration) || command.status == .error { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(command.status, .completed, String(describing: command.error))
            XCTAssertEqual(query.time, Double(iteration))
            let hit = try XCTUnwrap(query.hit([0.5, 0.5]))
            XCTAssertLessThan(simd_distance(hit.screen, [0.5, 0.5]), 1e-4)
            XCTAssertEqual(hit.depth, eye.z - hit.position.z, accuracy: 1e-4)
            XCTAssertEqual(hit.weights.values.reduce(0, +), 1, accuracy: 0.001)
            if let previous { XCTAssertEqual(query.track(previous)?.time, Double(iteration)) }
            previous = hit.anchor
            if iteration == 0 {
                // The same touch should show different affect depending on
                // the last delivery. Additional frames must not replay it.
                for mood in [CompanionEmotion.fondness, .anger] {
                    let engine = CompanionTouchPerceptionEngine()
                    engine.haptics = false
                    engine.rememberDelivery(.init(emotion: mood, confidence: 0.9))
                    let size = SIMD2<Float>(400, 800)
                    engine.input(id: 1, phase: .began, point: hit.screen, size: size, time: 0, force: nil, radius: 10)
                    for time in [0.0, 0.52, 0.75] {
                        _ = engine.advance(time: time, size: size, query: query, phase: "idle",
                                           personality: .init(), reduced: false)
                        let event = engine.takeContactEmotion()
                        if time == 0.52 {
                            XCTAssertEqual(event?.emotion, mood == .anger ? .relaxation : .fondness)
                            XCTAssertEqual(event?.noEffect, mood == .anger)
                        } else { XCTAssertNil(event) }
                    }
                }
            }
        }
    }
}
