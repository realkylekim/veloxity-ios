import Foundation
import simd

/// Ordered cuts through the production composer. The release renderer always
/// reaches .physics. Debug isolates whole layers without changing their gains.
enum CompanionMotionLayer: Int, CaseIterable, Comparable {
    case still, idle, breath, gaze, face, motion, ik, hair, physics
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    static var selected: Self {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-companion-actions"), let i = args.firstIndex(of: "-companion-isolate"),
           args.indices.contains(i+1), let cut = allCases.first(where: { String(describing: $0) == args[i+1] }) {
            return cut
        }
        #endif
        return .physics
    }
}

#if DEBUG
/// Store snapshots, not finite differences with mixed sample intervals.
/// Avatar/diagnose_motion.py resolves the hierarchy and derives angular and
/// linear kinematics. Each local snapshot is the pose *after* its named writer.
@MainActor final class CompanionPoseTrace {
    enum Stage: String, CaseIterable {
        case base, head, face, residual, audio, target, retarget, neural, expression, contact, hands, limits, legs, gaze, submit
    }
    private let output: FileHandle
    private var block: [Float] = []
    private let count: Int
    private var clock: Double = 0
    private var frame = 0
    private let stop: Int
    private let bytesPerFrame: Int
    private var enabled = true

    init?(look: String, rig: YunaRig, stop: Int) {
        guard ProcessInfo.processInfo.arguments.contains("-companion-joints"), stop > 0 else { return nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Actions-"+look)
        let file = root.appendingPathComponent("joints.f32")
        let attributes = ["frame","time","dt","queued","lead_ms","age_ms","generation",
                          "rejected","underruns","seam_rad","seam_m","raw_rad","correction_rad","root_m","invalid_knots"]
        let info: [String:Any] = ["format":1, "names":rig.names, "parents":rig.parents,
                                 "rest":rig.rest.map { [$0.x,$0.y,$0.z] },
                                 "layers":Stage.allCases.map(\.rawValue), "header":attributes,
                                 "isolation":String(describing: CompanionMotionLayer.selected)]
        count = rig.names.count
        bytesPerFrame = 4 * (attributes.count + count * Stage.allCases.count * 7)
        // Bound diagnostic storage. The soak rows continue even when pose
        // capture reaches its limit. No dialogue or audio enters this file.
        self.stop = min(stop, (256 * 1024 * 1024) / bytesPerFrame)
        do {
            try JSONSerialization.data(withJSONObject:info, options:.sortedKeys)
                .write(to:root.appendingPathComponent("joints.json"), options:.atomic)
            try Data().write(to:file, options:.atomic)
            output = try FileHandle(forWritingTo:file)
            block.reserveCapacity(bytesPerFrame/4)
        } catch { print("Companion joint capture failed", error); return nil }
    }

    func begin(_ dt: Float) {
        guard enabled else { return }
        block.removeAll(keepingCapacity:true)
        clock += Double(dt)
        block.append(contentsOf:[Float(frame), Float(clock), dt])
        block.append(contentsOf:repeatElement(Float.zero,count:12))
    }

    func mark(_ stage: Stage, _ locals: [simd_float4x4]) {
        guard enabled else { return }
        assert(locals.count == count && block.count == 15 + Stage.allCases.firstIndex(of:stage)! * count * 7)
        for m in locals {
            let q = simd_quatf(m).vector
            block.append(contentsOf:[q.x,q.y,q.z,q.w,m.columns.3.x,m.columns.3.y,m.columns.3.z])
        }
    }

    func end(_ stats: CompanionSOMA.Diagnostics?) {
        guard enabled else { return }
        if let d = stats {
            block.replaceSubrange(3..<15, with:[Float(d.queued), Float(d.leadMS), Float(d.ageMS), Float(d.generation),
                Float(d.rejected), Float(d.underruns), d.seamAngle, d.seamDistance, d.rawAngle, d.residualStep, d.rootStep, Float(d.invalidKnots)])
        }
        assert(block.count * 4 == bytesPerFrame)
        do {
            try block.withUnsafeBytes { try output.write(contentsOf: Data($0)) }
            frame += 1
            if frame >= stop { enabled = false; try output.close() }
        } catch { enabled = false; print("Companion trace stopped",error) }
    }
}
#endif
