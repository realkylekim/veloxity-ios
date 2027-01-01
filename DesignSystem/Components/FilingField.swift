import MetalKit
import UIKit

/// Where one blade belongs in one picture. The layout matches `Goal` in `Filings.metal`.
struct FilingGoal {
    var place:SIMD4<Float>, way:SIMD4<Float>, tint:SIMD4<Float>
    init(_ at:SIMD3<Float>,_ way:SIMD3<Float>,length:Float,radius:Float,tint:SIMD3<Float>,shine:Float = 0.35) {
        place = SIMD4(at,length); self.way = SIMD4(simd_length(way) > 0.0001 ? simd_normalize(way) : SIMD3(0,1,0),radius); self.tint = SIMD4(tint,shine)
    }
}

/// Four pictures made of the same few thousand blades. `page` runs from 0 to 3 and may stop anywhere between.
final class FilingField:MTKView,MTKViewDelegate {
    private struct Grain { var place:SIMD4<Float>, speed:SIMD4<Float>, way:SIMD4<Float> }
    private struct Stage {
        var turn:simd_float4x4, finger:SIMD4<Float>, push:SIMD4<Float>, paper:SIMD4<Float>
        var size:SIMD2<Float>, heart:SIMD2<Float>, unit:Float, page:Float, step:Float, time:Float, count:UInt32, still:Float, gather:Float, burst:Float, ceiling:Float, floor:Float
    }
    private struct Kit { let device:MTLDevice, queue:MTLCommandQueue, move:MTLComputePipelineState, line:MTLRenderPipelineState, depth:MTLDepthStencilState }
    private static let kit:Kit? = {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary(),
              let move = library.makeFunction(name:"filingMove").flatMap({ try? device.makeComputePipelineState(function:$0) }) else { return nil }
        let set = MTLRenderPipelineDescriptor()
        set.vertexFunction = library.makeFunction(name:"filingVertex")
        set.fragmentFunction = library.makeFunction(name:"filingFragment")
        set.colorAttachments[0].pixelFormat = .bgra8Unorm
        set.depthAttachmentPixelFormat = .depth32Float
        set.rasterSampleCount = 4
        set.isAlphaToCoverageEnabled = true
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        guard let line = try? device.makeRenderPipelineState(descriptor:set), let state = device.makeDepthStencilState(descriptor:depth) else { return nil }
        return Kit(device:device,queue:queue,move:move,line:line,depth:state)
    }()

    static let count = 8400
    var page:CGFloat = 0 { didSet { if still { setNeedsDisplay() } } }
    /// The middle of the picture, and half of the room it has.
    var heart = CGPoint.zero, reach:CGFloat = 150
    /// Blades fade out above and below this.
    var room:ClosedRange<CGFloat> = -100...10_000
    /// How the picture is turned when it rests, and how fast it goes round.
    private let poses:[(tilt:Float,turn:Float,spin:Float)]
    var lean = CGPoint.zero
    private var grains:MTLBuffer?, goals:MTLBuffer?
    private var clock:CFTimeInterval = 0, time:Float = 0, spun:Float = 0, gather:Float = 0, blast:Float = 0
    private var finger = SIMD4<Float>(0,0,0,0), push = SIMD4<Float>(0,0,0,0), pressed = false, eased = CGPoint.zero
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }

    init?(poses:[(tilt:Float,turn:Float,spin:Float)]) {
        guard let kit = Self.kit else { return nil }
        self.poses = poses
        super.init(frame:.zero,device:kit.device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        sampleCount = 4
        preferredFramesPerSecond = 60
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        var seed:UInt64 = 11
        func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
        // They come in from all around.
        let start = (0..<Self.count).map { _ -> Grain in
            let angle = random() * 2 * .pi, far = 1.7 + random() * 1.6, up = (random() - 0.5) * 3
            return Grain(place:SIMD4(cos(angle) * far,up,sin(angle) * far * 0.7,0),speed:SIMD4(-sin(angle) * 1.8,0,cos(angle) * 1.8,0),way:SIMD4(cos(angle),0,sin(angle),random()))
        }
        grains = kit.device.makeBuffer(bytes:start,length:MemoryLayout<Grain>.stride * Self.count)
        update()
        NotificationCenter.default.addObserver(self,selector:#selector(update),name:UIAccessibility.reduceMotionStatusDidChangeNotification,object:nil)
    }
    required init(coder:NSCoder) { fatalError() }
    @objc private func update() { isPaused = still; enableSetNeedsDisplay = still; setNeedsDisplay() }

    /// Each picture has to use every blade. They are matched by their place around the middle, so a change looks like a turn.
    func set(_ pictures:[[FilingGoal]]) {
        guard pictures.count == 4, pictures.allSatisfy({ $0.count == Self.count }) else { return assertionFailure("Every picture uses every blade") }
        func key(_ goal:FilingGoal) -> Float { atan2(goal.place.y,goal.place.x) + simd_length(SIMD2(goal.place.x,goal.place.y)) * 0.35 }
        let all = pictures.flatMap { $0.map { (key($0),$0) }.sorted { $0.0 < $1.0 }.map(\.1) }
        goals = device?.makeBuffer(bytes:all,length:MemoryLayout<FilingGoal>.stride * all.count)
        setNeedsDisplay()
    }
    func touch(_ point:CGPoint?) {
        guard !still else { return }
        guard let point, reach > 0 else { pressed = false; return }
        let next = SIMD3(Float((point.x - heart.x) / reach),Float((heart.y - point.y) / reach),0.35)
        if pressed { push += SIMD4((next - SIMD3(finger.x,finger.y,finger.z)) * 5,0) }
        finger = SIMD4(next,finger.w)
        pressed = true
    }
    func leave() { blast = 1 }

    func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize) { setNeedsDisplay() }
    func draw(in view:MTKView) {
        guard let kit = Self.kit, let grains, let goals, bounds.width > 0, let command = kit.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime(), step = Float(min(1 / 30,max(1 / 240,now - clock)))
        clock = now; time += step
        gather = min(1,gather + step * 0.9)
        finger.w += ((pressed ? 1 : 0) - finger.w) * min(1,step * 8)
        push *= exp(-step * 7)
        eased.x += (lean.x - eased.x) * CGFloat(min(1,step * 4)); eased.y += (lean.y - eased.y) * CGFloat(min(1,step * 4))
        let at = min(2,Int(page)), part = Float(page) - Float(at), blend = part * part * (3 - 2 * part), a = poses[at], b = poses[at + 1]
        let spin = a.spin + (b.spin - a.spin) * blend
        // A picture that has a front comes back to it.
        spun = spin > 0.01 ? spun + spin * step : spun * exp(-step * 2.4)
        if abs(spun) > .pi * 2 { spun -= .pi * 2 }
        let sway = still ? 0 : sin(time * 0.55) * 0.13 * (1 - min(1,spin * 4))
        let turn = a.turn + (b.turn - a.turn) * blend + (still ? 0 : spun) + sway + Float(eased.x) * 0.4, tilt = a.tilt + (b.tilt - a.tilt) * blend + Float(eased.y) * 0.3
        let matrix = simd_float4x4(simd_quatf(angle:tilt,axis:SIMD3(1,0,0)) * simd_quatf(angle:turn,axis:SIMD3(0,1,0)))
        var r:CGFloat = 0, g:CGFloat = 0, bl:CGFloat = 0, al:CGFloat = 0
        TideTheme.paper.color.resolvedColor(with:traitCollection).getRed(&r,green:&g,blue:&bl,alpha:&al)
        clearColor = MTLClearColorMake(r,g,bl,1)
        var stage = Stage(turn:matrix,finger:finger,push:push,paper:SIMD4(Float(r),Float(g),Float(bl),1),size:SIMD2(Float(bounds.width),Float(bounds.height)),heart:SIMD2(Float(heart.x),Float(heart.y)),
                          unit:Float(reach),page:Float(min(3,max(0,page))),step:step,time:time,count:UInt32(Self.count),still:still ? 1 : 0,gather:gather * gather * (1 - blast),burst:blast,
                          ceiling:Float(room.lowerBound),floor:Float(room.upperBound))
        if let work = command.makeComputeCommandEncoder() {
            work.setComputePipelineState(kit.move)
            work.setBuffer(grains,offset:0,index:0); work.setBuffer(goals,offset:0,index:1); work.setBytes(&stage,length:MemoryLayout<Stage>.stride,index:2)
            work.dispatchThreads(MTLSize(width:Self.count,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:min(256,kit.move.maxTotalThreadsPerThreadgroup),height:1,depth:1))
            work.endEncoding()
        }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let line = command.makeRenderCommandEncoder(descriptor:pass) else { command.commit(); return }
        line.setRenderPipelineState(kit.line)
        line.setDepthStencilState(kit.depth)
        line.setVertexBuffer(grains,offset:0,index:0); line.setVertexBuffer(goals,offset:0,index:1)
        line.setVertexBytes(&stage,length:MemoryLayout<Stage>.stride,index:2)
        line.setFragmentBytes(&stage,length:MemoryLayout<Stage>.stride,index:2)
        line.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:Self.count)
        line.endEncoding()
        command.present(drawable)
        command.commit()
    }
}
