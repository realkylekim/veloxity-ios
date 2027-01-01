import Metal
import simd
import XCTest
@testable import Veloxity

final class CompanionForceTests: XCTestCase {
    private func contact(layer: Int = 6, body: CompanionBodyRegion = .hair,
                         drag: SIMD2<Float> = [0.01, 0], strength: Float = 1, reversed: Bool? = nil,
                         camera: simd_float4x4 = matrix_identity_float4x4) -> CompanionTouchForce {
        let anchor = CompanionSurfaceQuery.Anchor(mesh: UUID(), triangle: 0, barycentric: [1, 0, 0], reversed: reversed)
        let hit = CompanionSurfaceQuery.Hit(anchor: anchor, body: body, position: [0, 0, 0], normal: [0, 0, 1],
            screen: [0.5, 0.5], uv: .zero, depth: 1, vertices: [0, 1, 2], material: "test", kind: 12,
            layer: layer, region: 0, weights: [0: 1], guideWeights: [0: 1], guidePosition: [0: 1],
            joint: 0, jointName: "Head", time: 0)
        return CompanionTouchForce(hit: hit, drag: drag, velocity: [0, 80], strength: strength, active: true,
                                   viewProjection: camera, size: [400, 800])
    }

    func testContactUnprojectionRejectsInvalidDataAndRigidLayers() {
        let touch = contact(drag: [0.01, 0.015])
        XCTAssertEqual(touch.drag.x, 0.02, accuracy: 1e-6)
        XCTAssertEqual(touch.drag.y, -0.03, accuracy: 1e-6)
        XCTAssertEqual(touch.velocity.y, -0.2, accuracy: 1e-6)
        XCTAssertEqual(touch.drag.z, 0)
        XCTAssertLessThanOrEqual(simd_length(contact(drag: [10, 20]).drag), 0.05601)
        XCTAssertFalse(contact(strength: .nan).active)
        XCTAssertFalse(contact(camera: simd_float4x4(diagonal: .zero)).active)
        XCTAssertNil(contact(layer: 5, body: .cheek).profile)
        XCTAssertNil(contact(layer: 4, body: .accessory).profile)
        XCTAssertNil(contact(layer: 3, body: .torso).profile)
        XCTAssertNotNil(contact(layer: 7, body: .sleeve).profile)
        XCTAssertNotNil(contact(layer: 1, body: .skirt).profile)
    }

    func testTwoSidedContactPreservesVertexFacingWithoutReversingPressure() throws {
        for (layer, body) in [(6, CompanionBodyRegion.hair), (7, .sleeve)] {
            let front = contact(layer: layer, body: body, reversed: false)
            let back = contact(layer: layer, body: body, reversed: true)
            let profile = try XCTUnwrap(front.profile)
            let a = front.response(profile), b = back.response(profile)
            XCTAssertEqual(a.pull, b.pull)
            XCTAssertLessThan(b.pull.z, 0)
            XCTAssertGreaterThan(b.pull.x, 0)
            XCTAssertEqual(a.patchNormal, [0, 0, 1])
            XCTAssertEqual(simd_dot(b.patchNormal, [0, 0, -1]), 1, accuracy: 1e-6)
            XCTAssertEqual(contact(layer: layer, body: body).response(profile).patchNormal, a.patchNormal)
        }
    }

    func testPatchReturnsToRestAfterTrackingDisappears() {
        for rate in [30, 60, 90, 120] {
            var patch = CompanionContactSpring()
            let dt = 1 / Float(rate)
            for _ in 0..<rate {
                patch.step(target: [0.003, 0, 0], speed: .zero, pressure: 1, limit: 0.004, dt: dt)
            }
            XCTAssertEqual(patch.offset.x, 0.003, accuracy: 0.00001)
            patch.step(target: .zero, speed: .zero, pressure: 0, limit: 0.004, dt: dt)
            XCTAssertGreaterThan(patch.offset.x, 0)
            XCTAssertLessThan(patch.velocity.x, 0)
            for _ in 0..<rate {
                patch.step(target: .zero, speed: .zero, pressure: 0, limit: 0.004, dt: dt)
                XCTAssertLessThanOrEqual(simd_length(patch.offset), 0.004)
            }
            XCTAssertTrue(patch.settled)
        }
    }

    @MainActor func testGuideGripRespectsBindingsMaterialRootsAndRelease() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let file = try XCTUnwrap(Bundle.main.url(forResource: "YunaPhysics.metal", withExtension: "txt",
                                                subdirectory: "CompanionAssets"))
        let lib = try device.makeLibrary(source: String(contentsOf: file, encoding: .utf8), options: nil)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        func guide(x: Float, kind: Int) -> YunaGuide {
            let points = (0...5).map { SIMD3<Float>(x, Float(5 - $0) * 0.04, 0) }
            return YunaGuide(bone: 0, kind: kind, points: points, mobility: [0,0.2,0.4,0.6,0.8,1])
        }
        let solver = try YunaPhysics(device: device, library: lib,
            guides: [guide(x: 0, kind: 1), guide(x: 0.3, kind: 1), guide(x: 0.5, kind: 2)],
            names: ["test"], rest: [.zero])
        var options = CompanionOptions.preset(.cinematic)
        options.simHz = 60
        func run(_ frames: Int, reset: Bool = false) throws -> [SIMD4<Float>] {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            for i in 0..<frames {
                _ = try XCTUnwrap(solver.encode(command: command, bones: [matrix_identity_float4x4],
                                     delta: 1/60, reset: reset && i == 0, options: options))
            }
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            let values = solver.output.contents().assumingMemoryBound(to: SIMD4<Float>.self)
            return Array(UnsafeBufferPointer(start: values, count: 18))
        }
        solver.touches = [contact(reversed: true)]
        let grip = try run(20, reset: true)
        XCTAssertEqual(grip.first, .zero)
        XCTAssertGreaterThan(grip[5].x, 0.001)
        XCTAssertLessThan(grip[5].x, 0.03)
        XCTAssertTrue(grip[6...].allSatisfy { simd_length($0) < 1e-5 })
        XCTAssertEqual(solver.surfacePatches.count, 3)
        XCTAssertLessThan(solver.surfacePatches[1].z, 0)
        XCTAssertEqual(solver.surfacePatches[2], [0, 0, -1, 0])
        solver.touches = []
        XCTAssertGreaterThan(try run(1)[5].x, 0.0005)
        XCTAssertLessThan(simd_length(try run(120)[5]), 0.0001)
        XCTAssertTrue(solver.surfacePatches.isEmpty)
    }
}
