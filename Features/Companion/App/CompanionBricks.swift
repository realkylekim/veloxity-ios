import Foundation
import simd
import OSLog

/// All ONNX work, including graph creation and teardown, is kept off the
/// display actor. A cancelled session never publishes into a newer one.
private actor BricksSession {
    private var graph: CompanionONNX?
    private var failed = false
    private let logger = Logger(subsystem:"xythera.chat", category:"MotionBricks")

    func release() { graph = nil }

    func prepare() -> Bool {
        if graph != nil { return true }
        guard !failed, let file = ModelFiles.shared.url("CompanionAssets/SOMA/mmm_v6_soma_mixed.onnx") else { return false }
        do {
            graph = try CompanionONNX(url:file)
            return true
        } catch {
            failed = true
            logger.error("SOMA unavailable: \(String(describing:error),privacy:.public)")
            return false
        }
    }

    func predict(_ request: CompanionSOMA.Request, using rig: CompanionSOMA) -> ([CompanionSOMA.Frame], Double)? {
        guard !Task.isCancelled, prepare(), let graph else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let all = CompanionONNX.Tensor(integers:Array(repeating:1,count:8),shape:[1,8])
            // Four context and four target samples. The fourth velocity in
            // each group has no successor. Six tokens give 18 usable frames.
            let outputs = try graph.run([
                "global_root_values": .init(request.global,shape:[1,8,5]),
                "local_root_values": .init(request.local,shape:[1,8,4]),
                "local_poses": .init(request.poses,shape:[1,8,267]),
                "has_global_root_values":all, "has_local_poses":all,
                "has_local_root_values":.init(integers:[1,1,1,0,1,1,1,0],shape:[1,8]),
                "allowed_pred_num_tokens":.init(integers:[1,0,0,0,0,0,0,0,0,0,0],shape:[1,11])
            ])
            guard let y = outputs["pred_global_motions"], y.shape == [1,64,366],
                  let n = outputs["pred_num_tokens"]?.integers.first, n == 6,
                  let frames = rig.decode(y.values,count:Int(n),request:request), frames.count == 18
            else { throw CompanionONNX.Failure.invalidPort }
            return (frames,(ProcessInfo.processInfo.systemUptime-start)*1000)
        } catch {
            // A malformed horizon must not permanently disable a valid graph.
            logger.error("Rejected SOMA motion: \(String(describing:error),privacy:.public)")
            return nil
        }
    }
}

/// Four measured poses → short, pose-constrained horizon. The live controller
/// does not wait on inference or play late predictions from a previous turn.
@MainActor final class CompanionBricks {
    typealias Matrix = simd_float4x4
    typealias Q = simd_quatf
    var garment = OpenANIGarment()
    private let codec: CompanionSOMA
    private let session = BricksSession()
    private let rest: [SIMD3<Float>]
    private let parents: [Int]
    private let index: [String:Int]
    private let hip: Int
    private let legs: Set<Int>
    private let arms: Set<Int>
    private let head: Set<Int>
    private var history: [[Matrix]] = []
    private var last: [Matrix]?
    private var previousStrokes: [MotionStroke] = []
    private static let interval = 1.0 / 30
    private static let horizon = 17.0 / 30
    private var sampleIn = interval
    private var time: Double = 0
    private var lastTick: Double?
    private var due: Double = 0
    private var latency = 0.075
    private var retryDelay = 0.2
    private var epoch = 0
    private(set) var busy = false
    private var active = false
    private var timeline = CompanionSOMA.Timeline()
    private var contextTime: Double?
    private var rawAngle: Float = 0
    private var residualStep: Float = 0
    private var rootStep: Float = 0
    var diagnostics: CompanionSOMA.Diagnostics {
        var result = timeline.diagnostics
        result.rawAngle = rawAngle
        result.residualStep = residualStep
        result.rootStep = rootStep
        return result
    }
    private var retiring = false
    private var hasSample = false
    private var boundaryTime: Double = 0
    private var boundaryRotations = [Q]()
    private var boundaryRoot = SIMD3<Float>.zero
    private var residual: [Q]
    private var root = SIMD3<Float>.zero
    private var wasSpeaking = false
    private var lastRevision = 0
    private var failures = false
    private var lastMotion: Double = 0
    private var checkIn: Double = 0
    private var constrained = false
    private(set) var predictions = 0
    private(set) var inferenceMS: Double = 0
    private(set) var isReady = false
    private(set) var contribution: Float = 0

    init?(index:[String:Int],rest:[SIMD3<Float>],parents:[Int]) {
        guard let codec = CompanionSOMA(index:index,rest:rest,parents:parents), let hip = index["Hip"] else { return nil }
        self.codec = codec
        self.index = index
        self.rest = rest
        self.parents = parents
        self.hip = hip
        legs = Set(["Thigh","Calf","Foot"].flatMap { [index["L_"+$0],index["R_"+$0]] }.compactMap { $0 })
        arms = Set(["Clavicle","Upperarm","Forearm","Hand"].flatMap { [index["L_"+$0],index["R_"+$0]] }.compactMap { $0 })
        head = Set(["Head","NeckTwist01","NeckTwist02"].compactMap { index[$0] })
        residual = Array(repeating:Q(real:1,imag:.zero),count:rest.count)
    }

    private func shedWeights() {
        // Serialize release against prepare. If an inference is in flight,
        // its completion services the release even after a view disappears.
        retiring = true
        guard isReady && !busy else { return }
        isReady = false
        busy = true
        Task { [weak self, session] in
            await session.release()
            self?.busy = false
        }
    }

    private func invalidate() {
        epoch &+= 1
        due = time
        timeline.flush()
        previousStrokes = []
        active = false
    }

    func reset() {
        invalidate()
        shedWeights()
        history.removeAll(keepingCapacity: true)
        last = nil
        lastTick = nil
        sampleIn = Self.interval
        lastMotion = time
        checkIn = time
        retryDelay = 0.2
        latency = 0.075
        wasSpeaking = false
        root = .zero
        hasSample = false
        boundaryRotations = []
        contextTime = nil
        rawAngle = 0
        residualStep = 0
        rootStep = 0
        for i in codec.mapped { residual[i] = Q(real:1,imag:.zero) }
        contribution = 0
    }

    /// Reconstruct a 30 Hz conditioning history from presentation times. The
    /// first palette is one sample, even if its display interval was long.
    func observe(_ palette:[Matrix],dt:Float) {
        guard active, dt.isFinite, dt > 0, dt <= 0.1, palette.count == rest.count else { return }
        defer { last = palette }
        guard let last else {
            history = [palette]
            contextTime = time
            sampleIn = Self.interval
            return
        }
        sampleIn -= Double(dt)
        while sampleIn <= 0 {
            var pose = palette
            let t = Float(max(0, min(1, 1 + sampleIn / Double(dt))))
            for i in codec.mapped {
                let point = SIMD4(rest[i],1)
                let origin = last[i]*point
                let q = simd_slerp(Q(last[i]),Q(palette[i]),t)
                pose[i] = Matrix(q)
                pose[i].columns.3 = origin + (palette[i]*point-origin)*t - SIMD4(q.act(rest[i]),0)
            }
            if history.count == 4 { history.removeFirst() }
            history.append(pose)
            contextTime = time + sampleIn
            sampleIn += Self.interval
        }
    }

    /// Solve sparse future constraints on independent effectors. These are
    /// conditioning frames, never directly displayed or committed to physics.
    private func goals(_ base:[Matrix],strokes:[MotionStroke],age:Float,dt:Float) -> [[Matrix]] {
        let feet = CompanionFootwork(index:index,rest:rest,parents:parents)
        let hands = CompanionGestureIK(index:index,rest:rest,parents:parents)
        hands.garment = garment
        let gaze = CompanionExpression(index:index,rest:rest,parents:parents)
        // Recover the director's eased gain and actual tempo. Reapplying a
        // linear envelope to an already fading weight sends the model a
        // false early stop. A new stroke uses the nominal pace for one frame.
        let envelope = MotionStroke.envelope
        let projected = strokes.map { s -> (MotionStroke, Float, Float) in
            let amplitude = envelope(s.progress)
            let peak = amplitude > 0 ? min(1, s.weight / amplitude) : 1
            var pace = 1 / s.action.seconds
            if dt > 0, let prior = previousStrokes.first(where: {
                $0.action == s.action && $0.side == s.side && $0.progress < s.progress
            }) {
                pace = min(1.6 * pace, max(0.55 * pace, (s.progress - prior.progress) / dt))
            }
            return (s, peak, pace)
        }
        var output: [[Matrix]] = []
        for i in [-12,-7,-3,0,1,2,3] {
            var pose = base
            let future = projected.compactMap { s, peak, pace -> MotionStroke? in
                let progress = s.progress + max(0, Float(17+i)/30 - age) * pace
                guard progress < 1 else { return nil }
                return .init(action:s.action,progress:progress,weight:envelope(progress)*peak,side:s.side,
                             settleSupport:s.settleSupport)
            }
            let dt: Float = i < 0 ? 0.095 : 1/30
            var morphs: [String:Float] = [:]
            feet.apply(future,dt:dt,locals:&pose)
            gaze.apply(future,dt:dt,gaze:nil,speaking:false,locals:&pose,morphs:&morphs)
            hands.apply(future,dt:dt,locals:&pose)
            if i >= 0 {
                for j in parents.indices where parents[j] >= 0 { pose[j] = pose[parents[j]] * pose[j] }
                output.append(pose)
            }
        }
        return output
    }

    func advance(_ strokes:[MotionStroke],base:[Matrix],dt:Float,speaking:Bool,revision:Int,authorized:Bool) {
        guard dt.isFinite, dt >= 0, dt <= 0.1, base.count == rest.count else { reset(); return }
        let now = ProcessInfo.processInfo.systemUptime
        // Rendering can pause while a worker finishes a horizon. Do not resume
        // that horizon on a new clock or differentiate across the pause.
        if let lastTick, now - lastTick > Self.horizon {
            invalidate()
            history.removeAll(keepingCapacity: true)
            last = nil
        }
        lastTick = now
        time += Double(dt)
        let moving = authorized
        if lastRevision != revision || (wasSpeaking && !speaking) || (!moving && active) { invalidate() }
        lastRevision = revision
        wasSpeaking = speaking
        active = moving
        defer { previousStrokes = moving ? strokes : [] }
        if !moving {
            // Do not retain presentation history, prepare a graph or feed
            // old poses across an unbounded hold. Fuse finishes the release.
            if last != nil {
                history.removeAll(keepingCapacity: true)
                last = nil
                contextTime = nil
                sampleIn = Self.interval
            }
            if !retiring && time - lastMotion > 20 { shedWeights() }
            return
        }
        if time >= checkIn {
            let state = CompanionResources.sample()
            let reserve = isReady ? 320 : 920
            constrained = state.warning || state.thermal == .critical ||
                (state.headroomMB > 0 && state.headroomMB < reserve)
            checkIn = time + (constrained ? 4 : 0.8)
        }
        lastMotion = time
        if constrained {
            if active || timeline.end != nil { invalidate() }
            shedWeights()
            return
        }
        retiring = false
        guard !busy, !failures, time >= due else { return }
        if !isReady {
            busy = true
            Task { [weak self,session] in
                let ready = await session.prepare()
                guard let self else { return }
                self.busy = false
                self.isReady = ready
                self.failures = !ready
                if self.retiring { self.shedWeights() }
            }
            return
        }
        // advance precedes observe. Anchor the prediction at the newest
        // captured context frame, not the current or completion frame.
        guard history.count == 4, let start = contextTime else { return }
        let age = time - start
        guard age >= 0, age < 0.15, let input = codec.encode(history + goals(base, strokes:strokes, age:Float(age), dt:dt)) else { return }
        busy = true
        let issued = time
        Task { [weak self,epoch,session,codec] in
            let result = await session.predict(input,using:codec)
            guard let self else { return }
            self.busy = false
            if self.retiring { self.shedWeights(); return }
            guard epoch == self.epoch, self.active else { self.timeline.reject(); return }
            guard let (frames, ms) = result else {
                self.timeline.reject()
                self.due = self.time + self.retryDelay
                self.retryDelay = min(4, self.retryDelay * 2)
                return
            }
            self.retryDelay = 0.2
            self.inferenceMS = ms
            let elapsed = ProcessInfo.processInfo.systemUptime - now
            let delay = max(self.time - issued, elapsed)
            self.latency += 0.3 * (min(0.28, delay) - self.latency)
            // Reject stale completions in either simulation or wall time. Leave
            // at least three frames for the handoff and the tail of this clip.
            guard age + delay < Self.horizon - 0.10 else {
                self.timeline.reject()
                self.due = self.time + 0.10
                return
            }
            guard self.timeline.enqueue(frames, origin: start, now: self.time, joints: self.codec.mapped) else {
                self.due = self.time + 0.08
                return
            }
            // Budget one committed sample, the sub-frame time to the next
            // display tick and three full overlap intervals before the tail.
            let reserve = 5 * Self.interval + self.latency
            let cadence = max(0.28, 2 * self.latency)
            self.due = max(issued + cadence, start + Self.horizon - reserve)
            self.predictions += 1
        }
    }

    /// Blend relative to the rig's current goals, keeping commanded hand
    /// contacts, gaze and sole constraints authoritative at their peaks.
    func fuse(_ strokes:[MotionStroke],dt:Float,pose:inout [Matrix]) -> CompanionSOMA.Frame? {
        guard dt.isFinite, dt >= 0, dt <= 0.1, pose.count == rest.count else { return nil }
        // Always finish the bounded release of a prior forecast. Once at
        // rest there is no sample, joint scan or skeleton write to perform.
        guard active || hasSample || !boundaryRotations.isEmpty || contribution > 0 || length_squared(root) > 1e-7 else { return nil }
        let sample = timeline.play(at: time, joints: codec.mapped)
        // Only on acquisition or loss of the stream. A new forecast while
        // the stream is running is handled exclusively by Timeline.
        if hasSample != (sample != nil) {
            boundaryTime = time
            boundaryRoot = root
            boundaryRotations = residual
            hasSample = sample != nil
        }
        let u = Float(min(1, max(0, (time - boundaryTime) / (5 * Self.interval))))
        let bridge = boundaryRotations.isEmpty ? 1 : u*u*u*(10+u*(-15+6*u))
        if bridge >= 1 && !boundaryRotations.isEmpty { boundaryRotations.removeAll() }
        let identity = Q(real:1,imag:.zero)
        rawAngle = 0
        residualStep = 0
        var hand: Float = 0, gaze: Float = 0
        for s in strokes {
            if s.action.region == .hands || s.action == .jump || s.action == .dance {
                hand = max(hand,s.weight * (s.action.fullReach ? 1 : 0.7))
            }
            if s.action.region == .head { gaze = max(gaze,s.weight) }
        }
        contribution = 0
        var offset = SIMD3<Float>.zero
        if let sample {
            let anchor = pose[hip] * SIMD4(rest[hip],1)
            offset = sample.offset - (SIMD3(anchor.x,anchor.y,anchor.z)-rest[hip])
            offset *= 0.68 * min(1,0.038/max(length(offset),0.0001))
        }
        if bridge < 1 { offset = boundaryRoot + (offset-boundaryRoot)*bridge }
        let shift = offset-root
        let step = shift * min(1, 0.30 * dt / max(length(shift),0.00001))
        rootStep = length(step)
        root += step
        // Inference supplies a local pose at this presentation timestamp.
        // Compute the correction against this frame's procedural pose once.
        // Bound its slew, without the former per-horizon gain reset or phase lag.
        for i in codec.mapped where !legs.contains(i) {
            var target = identity
            if let sample {
                var delta = simd_normalize(Q(pose[i]).inverse * sample.rotations[i])
                if delta.real < 0 { delta = Q(vector:-delta.vector) }
                rawAngle = max(rawAngle, delta.angle)
                let arm = arms.contains(i)
                let limit: Float = arm ? 0.48 : i == hip ? 0.19 : 0.24
                let weight: Float = arm ? 0.9*(1-hand) : head.contains(i) ? 0.8*(1-gaze) : 0.86
                target = simd_slerp(identity,delta,weight * min(1,limit/max(delta.angle,0.0001)))
            }
            if bridge < 1 { target = simd_slerp(boundaryRotations[i],target,bridge) }
            let distance = (residual[i].inverse * target).angle
            let speed: Float = arms.contains(i) ? 3.2 : 1.9
            let mix = min(1, speed * dt / max(distance,0.00001))
            residualStep = max(residualStep, distance * mix)
            residual[i] = simd_slerp(residual[i],target,mix)
            let q = residual[i]
            guard q.angle > 0.00005 else { continue }
            contribution = max(contribution,q.angle)
            var m = Matrix(q)
            m.columns.3 = SIMD4(rest[i]-q.act(rest[i]),1)
            pose[i] *= m
        }
        guard sample != nil || contribution > 0 || length_squared(root) > 0.0000001 else { return nil }
        // Only Footwork resolves the legs. Its pole hints are absolute local
        // rotations, never an additional deformation of the procedural chain.
        var hints = pose.map(Q.init)
        for i in legs { hints[i] = sample?.rotations[i] ?? identity }
        return .init(rotations:hints, offset:root, contact:sample?.contact ?? .zero)
    }
}
