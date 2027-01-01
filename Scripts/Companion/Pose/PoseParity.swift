import Foundation
import simd

@main struct PoseParity {
    struct Skeleton: Decodable {
        let names: [String]
        let parents: [Int]
        let rest: [SIMD3<Float>]
    }

    @MainActor static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let rig = try JSONDecoder().decode(Skeleton.self, from: Data(contentsOf: url))
        let ids = Dictionary(uniqueKeysWithValues: rig.names.enumerated().map { (String($0.element.dropFirst(8)), $0.offset) })
        var adapter = OpenANIRetarget(index: ids, parents: rig.parents, rest: rig.rest, morphs: [])
        let input = FileHandle.standardInput.readDataToEndOfFile().withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let clock = OpenANIPoseBuffer()
        let row = Array(input.prefix(370))
        precondition(clock.configure(offsets: Array(repeating: 0, count: 183), faceChannels: OpenANIFace.channels,
                                     rest: Array(repeating: row, count: 4).flatMap { $0 }))
        precondition(input.count.isMultiple(of: 12 * 370))
        for window in 0..<(input.count / 4440) {
            let a = window * 4440
            precondition(clock.append(startFrame: window * 12, body: Array(input[a..<(a+4440)]),
                                      face: Array(repeating: 0, count: 624)))
            for t in 0..<12 {
                let sample = clock.sample(time: Double(window * 12 + t) / 30)!
                var pose = Array(repeating: matrix_identity_float4x4, count: rig.names.count)
                // Settle the startup crossfade before comparing the first frame.
                for _ in 0..<(window == 0 && t == 0 ? 15 : 1) {
                    adapter.advance(sample, dt: 1/60, driveBody: true, driveFace: false)
                    adapter.compose(dt: 1/60, authoredStride: false, locals: &pose)
                }
                var output: [Float] = [sample.displacement.x, sample.displacement.y, sample.displacement.z]
                for local in sample.local {
                    let q = local.vector
                    output.append(contentsOf: [q.x,q.y,q.z,q.w])
                }
                for matrix in pose {
                    let q = simd_quatf(matrix).vector
                    output.append(contentsOf: [q.x,q.y,q.z,q.w])
                }
                output.withUnsafeBytes { FileHandle.standardOutput.write(Data($0)) }
            }
            clock.bodyHistory!.withUnsafeBytes { FileHandle.standardOutput.write(Data($0)) }
        }
    }
}
