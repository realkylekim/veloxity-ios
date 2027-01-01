@preconcurrency import Metal
import Foundation
import simd

/// A single bounded dispatch evaluates the timeline in presentation time, culls
/// and sorts by camera depth. Geometry and the particle pool stay on the GPU.
/// All passes for this portrait are ordered on its existing tracked command queue.
@MainActor final class ParticleRenderer {
    private typealias V = SIMD4<Float>
    private typealias Point = SIMD3<Float>
    private struct Camera {
        var projection, head, chest: simd_float4x4
        var right, up, toward, lens, key, sky, screen, controls: V
    }
    private struct Emitter {
        var ids: SIMD4<UInt32>
        var position, spread, velocity, acceleration, timing, motion: V
        var start, end, material, curve: V
    }
    private struct HeartVertex {
        var position: V
        var normal: V
    }
    private enum SetupError: Error { case shader, resources }
    private static let capacity = 64
    private static let emitterLimit = 16
    private let update: MTLComputePipelineState
    private let draw: MTLRenderPipelineState
    private let pool: MTLBuffer
    private let mesh: MTLBuffer
    private let meshCount: Int
    private var packets: [Emitter] = []
    private var origins: [UInt32: Point] = [:]
    private var lastSeed: UInt32 = 0
    private var lastTime: Float = -.infinity

    private struct Programs: @unchecked Sendable {
        let update: MTLComputePipelineState
        let draw: MTLRenderPipelineState
    }
    private static var programs: Programs?

    /// The particle shaders are a library of their own. Compile it ahead.
    static func warm(_ device: MTLDevice, root: URL) async {
        guard programs?.draw.device.registryID != device.registryID else { return }
        let gpu = CompiledStage(value: device)
        programs = await Task.detached(priority: .userInitiated) { try? compile(gpu.value, root: root) }.value
    }

    nonisolated private static func compile(_ device: MTLDevice, root: URL) throws -> Programs {
        let source = try String(contentsOf: root.appendingPathComponent("CompanionParticles.metal.txt"), encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        guard let kernel = library.makeFunction(name: "emotionUpdate"),
              let vertex = library.makeFunction(name: "emotionGeometry"),
              let fragment = library.makeFunction(name: "emotionShading") else { throw SetupError.shader }
        let physics = MTLComputePipelineDescriptor()
        physics.label = "Companion particle update"
        physics.computeFunction = kernel
        let descriptor = MTLRenderPipelineDescriptor()
        #if DEBUG
        let validate = ProcessInfo.processInfo.arguments.contains("-companion-validate-effects")
        if validate {
            physics.shaderValidation = .enabled
            descriptor.shaderValidation = .enabled
        }
        #endif
        let update = try device.makeComputePipelineState(descriptor: physics, options: [], reflection: nil)
        descriptor.label = "Companion • Depth-sorted emotion geometry"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        // The avatar depth is read-only and compared in metres in the fragment.
        // This allows a soft intersection without writing transparent depth.
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = .rgba16Float
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let draw = try device.makeRenderPipelineState(descriptor: descriptor)
        #if DEBUG
        if validate {
            print("Companion shader validation — compute", update.shaderValidation.rawValue,
                  "render", draw.shaderValidation.rawValue)
        }
        #endif
        return Programs(update: update, draw: draw)
    }

    init(device: MTLDevice, root: URL) throws {
        let ready = Self.programs.flatMap { $0.draw.device.registryID == device.registryID ? $0 : nil }
        let programs = try ready ?? Self.compile(device, root: root)
        Self.programs = programs
        update = programs.update
        draw = programs.draw
        let vertices = Self.heartMesh()
        meshCount = vertices.count
        // Particle is eight 16-byte vectors, matching the shader's static_assert.
        guard let states = device.makeBuffer(length: Self.capacity * 128, options: .storageModePrivate),
              let heart = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<HeartVertex>.stride,
                                            options: .storageModeShared)
        else { throw SetupError.resources }
        pool = states
        mesh = heart
        pool.label = "Companion • Sorted particle pool"
        mesh.label = "Companion • Curved heart hull"
        packets.reserveCapacity(Self.emitterLimit)
    }

    /// Cross sections shrink towards the front and back poles. Normals follow
    /// the contour into the cleft, preserving a rounded highlight on each lobe.
    private static func heartMesh() -> [HeartVertex] {
        let slices = 40, stacks = 10
        func point(_ angle: Float, _ depth: Float) -> Point {
            let x = sin(angle), r = sin(depth)
            let y = 13*cos(angle) - 5*cos(2*angle) - 2*cos(3*angle) - cos(4*angle)
            return Point(x*x*x*r, (y / 16 + 0.16) * r, 0.54 * cos(depth))
        }
        func sample(_ i: Int, _ j: Int) -> HeartVertex {
            let angle = 2 * Float.pi * Float(i % slices) / Float(slices)
            let depth = Float.pi * Float(j) / Float(stacks)
            let p = point(angle, depth)
            let du = point(angle + 0.08, depth) - point(angle - 0.08, depth)
            let dv = point(angle, depth + 0.05) - point(angle, depth - 0.05)
            var n = cross(du, dv)
            if j == 0 || j == stacks { n = [0, 0, j == 0 ? 1 : -1] }
            return HeartVertex(position: V(p,1), normal: V(normalize(n),0))
        }
        var result = [HeartVertex]()
        for j in 0..<stacks {
            for i in 0..<slices {
                let a = sample(i,j), b = sample(i+1,j)
                let c = sample(i,j+1), d = sample(i+1,j+1)
                if j > 0 { result += [a,b,c] }
                if j < stacks - 1 { result += [b,d,c] }
            }
        }
        return result
    }

    private static func comic(_ shape: EffectShape) -> Bool {
        switch shape {
        case .anger,.exclamation,.question,.ellipsis,.sleepy,.impact,.sweat,.streak: true
        default: false
        }
    }

    func encode(_ command: MTLCommandBuffer, emitters: [EffectEmitter], frame: NativePortraitRenderer.Frame,
                anchors: EffectAnchors, color: MTLTexture, depth: MTLTexture, background: MTLTexture,
                settings: CompanionEffectsSettings, quality: Int, lowPower: Bool, reduced: Bool) {
        guard !emitters.isEmpty, settings.style != .off, settings.density > 0 else {
            origins.removeAll(keepingCapacity: true)
            lastTime = -.infinity
            return
        }
        let tier = min(lowPower ? 1 : 3, max(0, quality))
        let cap = reduced ? 2 : [6, 12, 24, Self.capacity][tier]
        let style: Float
        switch settings.style {
        case .off: return
        case .subtle: style = 0.58
        case .balanced: style = 1
        case .expressive: style = 1.16
        case .cinematic: style = 1.36
        }
        let density = Float(settings.density) * style * [0.37,0.57,0.82,1][tier]
        let amplitude = reduced ? 0 : Float(settings.motionAmplitude)
        let glow = min(1.5,Float(settings.glow) * style) * (reduced ? 0.28 : 1)
        let head = Point(frame.head.x, frame.head.y, frame.head.z)
        let toward = -normalize(Point(frame.viewProjection.columns.0.w, frame.viewProjection.columns.1.w,
                                      frame.viewProjection.columns.2.w))
        let right = normalize(cross(Point(0,1,0),toward))
        let up = cross(toward,right)
        packets.removeAll(keepingCapacity: true)
        var total = 0, vertices = 6
        var signature: UInt32 = 2166136261 ^ UInt32(tier)
        // The library supplies emitters in descending priority. Do not spend
        // the last slot on delayed or already retired accents.
        if origins.count > 2 * Self.emitterLimit {
            origins = origins.filter { key, _ in emitters.contains { $0.seed == key } }
        }
        for e in emitters {
            if total == cap || packets.count == Self.emitterLimit { break }
            guard e.age.isFinite, e.lifetime > 0, e.count > 0, e.fade > 0,
                  settings.comicSymbols || !Self.comic(e.shape) else { continue }
            var position = e.offset
            if e.space == .world {
                let origin = origins[e.seed] ?? head
                origins[e.seed] = origin
                position += origin
            }
            // The first and last births stay aligned to the expressive beats,
            // even when a quality change thins a cascade. A unique symbol or
            // hero mesh is never duplicated by the density slider.
            let scaled = e.count == 1 ? 1 : max(1, Int((Float(e.count) * min(1.5,density)).rounded()))
            let count = min(cap - total, scaled)
            let interval = count > 1 ? e.interval * Float(e.count - 1) / Float(count - 1) : 0
            let age = e.age - e.delay
            guard age >= 0, age < e.lifetime + interval * Float(count-1) else { continue }
            let ids = SIMD4(e.shape.rawValue, e.space.rawValue, e.blend.rawValue, e.seed)
            let timing = V(age, e.lifetime, interval, Float(count))
            let motion = V(e.noise, e.orbit, e.radial, e.fade * min(1,style))
            var accel = e.acceleration
            accel.y -= e.gravity
            packets.append(Emitter(ids: ids, position: V(position,e.size), spread: V(e.spread, e.rotation),
                                   velocity: V(e.velocity, e.spin), acceleration: V(accel, e.strength),
                                   timing: timing, motion: motion, start: e.startColor, end: e.endColor,
                                   material: e.material, curve: e.curve))
            if e.shape == .ribbon { vertices = max(vertices, 48) }
            if tier > 0 && e.shape.rawValue <= EffectShape.jellyHeart.rawValue { vertices = meshCount + 6 }
            signature = (signature ^ e.seed ^ (ids.x << 8) ^ UInt32(count)) &* 16777619
            total += count
        }
        guard total > 0 else { lastTime = -.infinity; return }
        let lamp = Point(frame.keyPosition.x,frame.keyPosition.y,frame.keyPosition.z)
        var camera = Camera(projection: frame.viewProjection, head: anchors.head, chest: anchors.chest,
                            right: V(right,0), up: V(up,0), toward: V(toward,0),
                            lens: V(frame.camera.x, frame.camera.y, frame.camera.z, frame.surfaceOptions.x),
                            key: V(normalize(lamp-head),frame.keyColor.w), sky: frame.windowColor,
                            screen: V(1/Float(color.width), 1/Float(color.height), amplitude, glow),
                            controls: V(Float(total),Float(packets.count),Float(tier),reduced ? 1 : 0))
        let render = MTLRenderPassDescriptor()
        render.colorAttachments[0].texture = color
        render.colorAttachments[0].loadAction = .load
        render.colorAttachments[0].storeAction = .store
        let compute = MTLComputePassDescriptor()
        let age = packets[0].timing.x
        let cadence: Float = [24,30,60,120][tier]
        let refresh = signature != lastSeed || age < lastTime || age - lastTime >= 1/cadence - 0.001
        #if DEBUG
        let measured = instrument(command, compute: compute, render: render, count: total, refresh: refresh)
        #endif
        if refresh {
            guard let kernel = command.makeComputeCommandEncoder(descriptor: compute) else { return }
            kernel.label = "Companion • Particle trajectories and sort"
            kernel.setComputePipelineState(update)
            kernel.setBytes(&camera,length:MemoryLayout<Camera>.stride,index:0)
            packets.withUnsafeBytes { bytes in
                kernel.setBytes(bytes.baseAddress!,length:bytes.count,index:1)
            }
            kernel.setBuffer(pool,offset:0,index:2)
            kernel.dispatchThreadgroups(MTLSize(width:1,height:1,depth:1),
                                        threadsPerThreadgroup:MTLSize(width:Self.capacity,height:1,depth:1))
            kernel.endEncoding()
            lastTime = age
            lastSeed = signature
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: render) else { return }
        encoder.label = "Companion • Premultiplied HDR emotion pass"
        encoder.setRenderPipelineState(draw)
        encoder.setVertexBytes(&camera,length:MemoryLayout<Camera>.stride,index:0)
        encoder.setVertexBuffer(pool,offset:0,index:1)
        encoder.setVertexBuffer(mesh,offset:0,index:2)
        encoder.setFragmentBytes(&camera,length:MemoryLayout<Camera>.stride,index:0)
        encoder.setFragmentTexture(depth,index:0)
        encoder.setFragmentTexture(background,index:1)
        encoder.drawPrimitives(type:.triangle, vertexStart:0, vertexCount:vertices, instanceCount:total)
        encoder.endEncoding()
        #if DEBUG
        if !measured && debugTiming != nil { debugTiming?(0,total) }
        #endif
    }

    #if DEBUG
    var debugTiming: ((Double, Int) -> Void)?
    private var samples: MTLCounterSampleBuffer?
    private var unavailable = false
    private var measuring = false
    private var measuredAt: TimeInterval = -.infinity

    /// Timestamp the effect encoders only. Calibrate GPU ticks against paired
    /// host timestamps. A device without counters reports no duration.
    private func instrument(_ command: MTLCommandBuffer, compute: MTLComputePassDescriptor,
                            render: MTLRenderPassDescriptor, count: Int, refresh: Bool) -> Bool {
        guard debugTiming != nil, !unavailable else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard !measuring, refresh, now - measuredAt > 0.25 else { return true }
        let device = command.device
        if samples == nil {
            guard device.supportsCounterSampling(.atStageBoundary),
                  let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue })
            else { unavailable = true; return false }
            let descriptor = MTLCounterSampleBufferDescriptor()
            descriptor.counterSet = set
            descriptor.sampleCount = 6
            descriptor.storageMode = .shared
            samples = try? device.makeCounterSampleBuffer(descriptor: descriptor)
        }
        guard let samples else { unavailable = true; return false }
        let c = compute.sampleBufferAttachments[0]!
        c.sampleBuffer = samples
        c.startOfEncoderSampleIndex = 0
        c.endOfEncoderSampleIndex = 1
        let r = render.sampleBufferAttachments[0]!
        r.sampleBuffer = samples
        r.startOfVertexSampleIndex = 2
        r.endOfVertexSampleIndex = 3
        r.startOfFragmentSampleIndex = 4
        r.endOfFragmentSampleIndex = 5
        let start = device.sampleTimestamps()
        measuring = true
        measuredAt = now
        command.addCompletedHandler { [weak self] result in
            let end = result.device.sampleTimestamps()
            let values = (try? samples.resolveCounterRange(0..<6))?.withUnsafeBytes {
                Array($0.bindMemory(to: UInt64.self))
            } ?? []
            var ms: Double = 0
            if values.count == 6, end.gpu > start.gpu, end.cpu > start.cpu,
               values[5] > values[0], values[5] < UInt64.max {
                var tb = mach_timebase_info_data_t()
                mach_timebase_info(&tb)
                let ns = Double(end.cpu - start.cpu) * Double(tb.numer) / Double(tb.denom)
                ms = (Double(values[5] - values[0]) / Double(end.gpu - start.gpu)) * ns / 1e6
            }
            DispatchQueue.main.async { [weak self,ms] in
                self?.measuring = false
                self?.debugTiming?(ms,count)
            }
        }
        return true
    }
    #endif
}
