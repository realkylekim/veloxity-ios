#if DEBUG
@preconcurrency import Metal
import Foundation
import simd

/// Auditions go through the live director, FK/IK, secondary solver and drawable.
/// Each frame is 1/30 s of simulation. CPU/GPU measurements are real elapsed ms.
/// Example: -companion-actions wave+smile+shiftWeight:2,spin:2.65,clap:2
@MainActor final class CompanionActionBench {
    struct Cue {
        let actions: [MotionAction]
        let frames: Int
    }

    static func parse(_ script: String) -> [Cue]? {
        let text = script == "all" ? MotionAction.allCases.map(\.rawValue).joined(separator: ",") : script
        var cues = [Cue]()
        for item in text.split(separator: ",", omittingEmptySubsequences: false) {
            let fields = item.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count <= 2 else { return nil }
            let names = fields[0].split(separator: "+", omittingEmptySubsequences: false)
            let actions = names.compactMap { MotionAction(rawValue: String($0)) }
            guard fields[0] == "idle" || (actions.count == names.count && actions.count <= 12) else { return nil }
            let natural = Double(actions.map(\.seconds).max() ?? 6) * 1.3 + 0.2
            guard let seconds = fields.count == 2 ? Double(fields[1]) : natural,
                  (1.0 / 30...60).contains(seconds) else { return nil }
            cues.append(.init(actions: actions, frames: Int((seconds * 30).rounded())))
        }
        return cues.isEmpty ? nil : cues
    }

    private let traceSkin: Bool
    private var skinReport: SkinReport?
    private let cues: [Cue]
    private let style: MotionStyle?
    private let directory: URL
    private let report: FileHandle
    private let stride: Int
    let frames: Int
    private var cue = 0
    private var start = 0
    private var revision = 0
    private var joint = [String: Int]()
    private var previous = [Sole?](repeating: nil, count: 2)
    private var lastWrists: [Point] = []
    private var footprint: Double = 0
    private var thermal = 0
    private var energySaving = false
    private let gestures = CompanionEMAGE()
    private let face = CompanionClaire()
    private var clipSeconds: Double = 0
    private var clock: Double = 0
    private var audioBegan: Int = 0
    private var measuringSpeech: Bool { clipSeconds > 0 && clock >= 0 && clock < clipSeconds }
    var audioPose: EMAGEPose? { measuringSpeech ? gestures.pose(at:clock) : nil }
    var speaking: Bool { measuringSpeech }
    func articulate(_ morphs: inout [String:Float]) {
        if measuringSpeech { face.apply(at:clock,dt:1/30,morphs:&morphs) }
    }

    init?(look: String, arguments: [String] = ProcessInfo.processInfo.arguments) {
        func option(_ key: String) -> String? {
            guard let n = arguments.firstIndex(of: key), n+1 < arguments.count else { return nil }
            return arguments[n+1]
        }
        guard let script = option("-companion-actions") else { return nil }
        guard let entries = Self.parse(script) else {
            print("Invalid Companion action script")
            return nil
        }
        traceSkin = arguments.contains("-companion-joints")
        cues = entries
        style = option("-companion-action-style").flatMap(MotionStyle.init(rawValue:))
        let soak = min(86400, max(0, option("-companion-action-soak").flatMap(Int.init) ?? 0))
        frames = soak > 0 ? soak * 30 : cues.reduce(0) { $0 + $1.frames }
        // Sampling long scripts avoids a silent multi-GB dump of the drawable.
        stride = soak > 0 ? 0 : max(0, option("-companion-action-stride").flatMap(Int.init) ?? (frames > 900 ? 10 : 1))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Actions-" + look)
        let url = directory.appendingPathComponent("metrics.csv")
        let header = "frame,requested,active_action_side_progress_weight,neural,cpu_ms,L_contact,R_contact,reach_mm," +
            "L_floor_mm,R_floor_mm,L_slip_mm,R_slip_mm,hip_support_mm,wrist_head_mm,wrist_wrist_mm," +
            "wrist_travel_mm,finite,predictions,predict_ms,fusion_radians,emage,claire," +
            "timestamp_s,footprint_mib,thermal,low_power,max_local_rad_s,max_local_jerk,rejected_pose,gpu_ms,completed\n"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(header.utf8).write(to: url, options: .atomic)
            report = try FileHandle(forWritingTo: url)
            try report.seekToEnd()
        } catch {
            print("Companion action report unavailable", error)
            return nil
        }
        // Optional synthetic speech fixture, mono normalized Float32 LE.
        // Never taps a microphone, message history or production audio session.
        if let path = option("-companion-action-audio"),
           let data = try? Data(contentsOf: URL(fileURLWithPath:path), options:.mappedIfSafe),
           data.count % 4 == 0, (4800...5_760_000).contains(data.count) {
            let pcm = data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            if pcm.allSatisfy({ abs($0) <= 1.01 }) {
                clipSeconds = Double(pcm.count)/24000
                audioBegan = 24
                gestures.prepare(samples:pcm)
                face.append(pcm,sampleRate:24000,start:0,emotion:"warm",intensity:0.85)
            }
        }
        print("COMPANION_ACTIONS", directory.path, frames, "frames, capture stride", stride)
    }

    func snapshot(asset: YunaAsset, command: MTLCommandBuffer, index: Int) {
        guard traceSkin, index >= 0, index < frames else { return }
        if skinReport == nil {
            do {
                skinReport = try SkinReport(directory: directory, rest: asset.diagnosticRest,
                                            kinds: asset.rig.guides.map(\.kind))
            } catch {
                print("Companion deformation report unavailable", error)
                return
            }
        }
        skinReport?.observe(asset.diagnosticReadback(on: command), on: command, index: index)
    }

    func drive(_ context: inout MotionContext, index: Int) {
        clock = Double(index-audioBegan)/30
        guard index >= 0, index < frames else { return }
        if let style { context.style = style }
        if index >= start + cues[cue].frames {
            start += cues[cue].frames
            cue = (cue + 1) % cues.count
        }
        let actions = cues[cue].actions
        context.audition = !actions.isEmpty
        // Pure observation must not interrupt an autonomous move when the
        // idle segment repeats during an extended soak.
        if actions.isEmpty && cues.count == 1 { return }
        // The renderer supplies a fresh input snapshot every frame. Deliver the
        // same revision for a held gesture, even across repeated cues in a soak.
        if index == start {
            context.revision = max(context.revision, revision)
            context.cue(actions)
            revision = context.revision
        } else {
            context.requested = actions
            context.revision = revision
        }
    }

    private typealias Point = SIMD3<Float>
    private struct Sole {
        let toe, heel: Point
        let contact: Float
        var floor: Float { min(toe.y, heel.y) }
        var support: SIMD2<Float> {
            let p = abs(toe.y - heel.y) < 0.001 ? (toe + heel) * 0.5 : (toe.y < heel.y ? toe : heel)
            return [p.x, p.z]
        }

        // Allow heel rolls and in-place toe pivots. Empty means not planted
        // on both adjacent frames or a rig which has no corresponding leg.
        func slip(from old: Sole?) -> Float? {
            guard let old, min(contact, old.contact) >= 0.999 else { return nil }
            return min(distance(toe, old.toe), distance(heel, old.heel))
        }
    }

    func sample(_ motion: YunaMotion, rig: YunaRig, pose: [simd_float4x4], frame: MTLTexture,
                command: MTLCommandBuffer, index: Int, cpuMS: Double) {
        guard index >= 0, index < frames, rig.names.count == pose.count else { return }
        if stride > 0 && index % stride == 0 {
            let path = directory.appendingPathComponent(String(format: "%04d.jpg", index))
            CompanionFrameProof.capture(frame, on: command, url: path)
        }
        if joint.isEmpty {
            for (i, name) in rig.names.enumerated() {
                joint[name.hasPrefix("CC_Base_") ? String(name.dropFirst(8)) : name] = i
            }
        }
        func point(_ i: Int, offset: Point = .zero) -> Point {
            let p = pose[i] * SIMD4<Float>(rig.rest[i] + offset, 1)
            return [p.x, p.y, p.z]
        }
        func shoe(_ side: String, _ contact: Float) -> Sole? {
            guard let u = joint[side + "Thigh"], let l = joint[side + "Calf"], let f = joint[side + "Foot"] else { return nil }
            let rest = rig.rest
            let limb = distance(rest[u], rest[l]) + distance(rest[l], rest[f])
            let front = joint[side + "ToeBase"].map { rest[$0].z - rest[f].z } ?? (0.178 * limb)
            let sole = -max(rest[f].y, 0.03)
            return Sole(toe: point(f, offset: [0, sole, max(0.04, front)]),
                        heel: point(f, offset: [0, sole, -0.034 * limb]), contact: contact)
        }
        let feet = [shoe("L_", motion.contact.x), shoe("R_", motion.contact.y)]
        let bases = feet.compactMap { $0 }.filter { $0.contact >= 0.999 }.map(\.support)
        var balance: Float?
        if let hip = joint["Hip"], let a = bases.first, let b = bases.last {
            let p = point(hip)
            let r = SIMD2<Float>(p.x, p.z) - a
            let span = b - a
            let t = max(0, min(1, dot(r, span) / max(1e-8, length_squared(span))))
            balance = length(r - t * span)
        }
        let wrists = ["L_Hand", "R_Hand"].compactMap { joint[$0].map { point($0) } }
        let headGap = joint["Head"].flatMap { h in wrists.map { distance($0, point(h)) }.min() }
        let handGap = wrists.count == 2 ? distance(wrists[0], wrists[1]) : nil
        let travel = zip(wrists, lastWrists).map { distance($0, $1) }.max()
        lastWrists = wrists
        let finite = pose.allSatisfy { matrix in
            (0..<4).allSatisfy { column in (0..<4).allSatisfy { matrix[column][$0].isFinite } }
        }
        let active = motion.strokes.map {
            "\($0.action.rawValue)/\($0.side)/\($0.progress)/\($0.weight)"
        }.joined(separator: "+")
        let requested = cues[cue].actions.map(\.rawValue).joined(separator: "+")
        let measurements: [Float?] = [motion.reachError, feet[0]?.floor, feet[1]?.floor,
            feet[0]?.slip(from: previous[0]), feet[1]?.slip(from: previous[1]), balance, headGap, handGap, travel]
        previous = feet
        let mm = measurements.map { $0.map { String(1000 * $0) } ?? "" }.joined(separator: ",")
        let contact = motion.contact
        let wall = ProcessInfo.processInfo.systemUptime
        if index % 15 == 0 {
            let sample = CompanionResources.sample()
            footprint = sample.footprintMB ?? 0
            thermal = sample.thermal.rawValue
            energySaving = sample.lowPower
        }
        let prefix = "\(index),\(requested),\(active),\(motion.neuralReady),\(cpuMS),\(contact.x),\(contact.y),\(mm),\(finite),\(motion.predictions),\(motion.inferenceMS),\(motion.contribution)," +
            "\(gestures.predictions),\(face.predictions),\(wall),\(footprint),\(thermal),\(energySaving)," +
            "\(motion.stability.speed),\(motion.stability.jerk),\(motion.stability.rejected)"
        command.addCompletedHandler { [report] result in
            let elapsed = (result.gpuEndTime - result.gpuStartTime) * 1000
            let row = "\(prefix),\(elapsed > 0 ? String(elapsed) : ""),\(result.status == .completed)\n"
            do { try report.write(contentsOf: Data(row.utf8)) }
            catch { print("Could not write Companion action measurements", error) }
        }
    }
}

/// GPU callbacks run off the main actor. Serialize the report and retain only
/// two immutable snapshots, with no waitUntilCompleted in the render loop.
private nonisolated final class SkinReport: @unchecked Sendable {
    private let lock = NSLock()
    private let file: FileHandle
    private let rest: MTLBuffer
    private let kinds: [Int]
    private var lastIndex = -1
    private var previous, older: MTLBuffer?

    init(directory: URL, rest: MTLBuffer, kinds: [Int]) throws {
        self.rest = rest
        self.kinds = kinds
        let url = directory.appendingPathComponent("isolation_skin.csv")
        let header = "frame,family,count,finite,bad_index,max_mm,mean_mm,peak_index,reversals,max_reversal_mm,reversal_index,max_offset_mm,mean_offset_mm,completed\n"
        try Data(header.utf8).write(to: url, options: .atomic)
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
    }

    func observe(_ copy: MTLBuffer?, on command: MTLCommandBuffer, index: Int) {
        command.addCompletedHandler { [self] result in
            lock.withLock {
                let valid = result.status == .completed ? copy : nil
                if index != lastIndex + 1 { older = nil; previous = nil }
                let rows = valid.map { measure($0, index: index) } ?? "\(index),missing,,,,,,,,,,,,false\n"
                older = previous
                previous = valid
                lastIndex = index
                do { try file.write(contentsOf: Data(rows.utf8)) }
                catch { print("Companion deformation report write failed", error) }
            }
        }
    }

    private struct Stats {
        var count = 0, finite = 0, bad = -1, peak = -1, reversal = -1
        var steps = 0, flips = 0
        var total: Float = 0, maximum: Float = 0, reversed: Float = 0
        var offset: Float = 0, maximumOffset: Float = 0

        func row(_ index: Int, family: String) -> String {
            let mean = total / Float(max(steps,1))
            let meanOffset = offset / Float(max(finite,1))
            return "\(index),\(family),\(count),\(finite),\(bad),\(maximum),\(mean),\(peak),\(flips),\(reversed),\(reversal),\(maximumOffset),\(meanOffset),true\n"
        }
    }

    // Float4 guide offsets, then packed 36-byte SurfacePoints. Use scalar
    // loads for the packed triples (SIMD3 would impose 16-byte alignment).
    private func measure(_ buffer: MTLBuffer, index: Int) -> String {
        let now = buffer.contents().assumingMemoryBound(to: Float.self)
        let last = previous?.contents().assumingMemoryBound(to: Float.self)
        let prior = older?.contents().assumingMemoryBound(to: Float.self)
        let bind = rest.contents().assumingMemoryBound(to: Float.self)
        let surfaces = kinds.count * 6 * 4
        // Process surface vertices as one contiguous span and guides in
        // groups of six. Avoid per-vertex Array writeback in -Onone builds.
        func scan(_ range: Range<Int>, skin: Bool, stats: inout Stats) {
            stats.count += range.count
            var i = range.lowerBound
            while i < range.upperBound {
                let k = skin ? surfaces + i*9 : i*4
                defer { i += 1 }
                let x = now[k], y = now[k+1], z = now[k+2]
                guard x.isFinite, y.isFinite, z.isFinite, now[k+3].isFinite,
                      !skin || (now[k+4].isFinite && now[k+5].isFinite && now[k+6].isFinite &&
                                now[k+7].isFinite && now[k+8].isFinite) else {
                    if stats.bad < 0 { stats.bad = i }
                    continue
                }
                stats.finite += 1
                let ox = skin ? x-bind[i*21] : x
                let oy = skin ? y-bind[i*21+1] : y
                let oz = skin ? z-bind[i*21+2] : z
                let offset = sqrtf(ox*ox+oy*oy+oz*oz)*1000
                if offset > stats.maximumOffset { stats.maximumOffset = offset }
                stats.offset += offset
                guard let last else { continue }
                let dx = x-last[k], dy = y-last[k+1], dz = z-last[k+2]
                let mm = sqrtf(dx*dx+dy*dy+dz*dz)*1000
                guard mm.isFinite else { continue }
                stats.steps += 1
                stats.total += mm
                if mm > stats.maximum {
                    stats.maximum = mm
                    stats.peak = i
                }
                guard mm > 0.1, let prior else { continue }
                let a = last[k]-prior[k], b = last[k+1]-prior[k+1], c = last[k+2]-prior[k+2]
                guard dx*a+dy*b+dz*c < 0, a*a+b*b+c*c > 1e-8 else { continue }
                stats.flips += 1
                let change = sqrtf((dx-a)*(dx-a)+(dy-b)*(dy-b)+(dz-c)*(dz-c))*1000
                if change > stats.reversed {
                    stats.reversed = change
                    stats.reversal = i
                }
            }
        }
        var stats = [Stats](repeating: Stats(), count: 4)
        scan(0..<(rest.length/84), skin: true, stats: &stats[0])
        for (i,kind) in kinds.enumerated() {
            scan((i*6)..<(i*6+6), skin: false, stats: &stats[1+kind])
        }
        return zip(stats,["skin","tissue","hair","fabric"]).map { $0.row(index,family:$1) }.joined()
    }
}
#endif
