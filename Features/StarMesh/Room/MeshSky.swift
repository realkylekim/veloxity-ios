import MetalKit
import SwiftUI

/// The planet on screen, with every device on its ground. It draws only while something is there to see, and slower when nothing moves.
final class MeshSky:MTKView,MTKViewDelegate,UIGestureRecognizerDelegate {
    let orbits = MeshOrbits()
    private let hub:MeshHub
    private var look = MeshLook(), sky = MeshLook.Sky()
    private var pipes:(back:MTLRenderPipelineState,line:MTLRenderPipelineState,craft:MTLRenderPipelineState)?
    private var queue:MTLCommandQueue?
    private var began = CACurrentMediaTime(), last = CACurrentMediaTime(), spin = CGPoint.zero, held = false, ember = Float(0)
    private var tags:[MeshAddress:MeshTag] = [:]
    var chosen:MeshAddress? { didSet { if chosen != oldValue { awaken() } } }
    var picked:(MeshAddress?)->Void = { _ in }
    /// The part of the view that panels leave free, from the top.
    var level:Float = 0.5 { didSet { if level != oldValue { awaken() } } }
    /// Where the camera stands for a page. The planet is one and the same under all of them; only the look at it changes.
    struct Scene:Equatable {
        var pitch:Float, zoom:Float, level:Float, veil:Float
        /// From above, as on the first page.
        static let home = Scene(pitch:0,zoom:1,level:0,veil:0)
        /// On the ground, with the edge of the planet ahead.
        static let ground = Scene(pitch:0.10,zoom:8.5,level:0.44,veil:1), post = Scene(pitch:0.02,zoom:6,level:0.42,veil:1)
        /// The planet has sunk and only its edge shines from below, or it is gone.
        static let low = Scene(pitch:-0.10,zoom:1.5,level:1.06,veil:0), gone = Scene(pitch:-0.10,zoom:1.5,level:1.75,veil:0)
        static func mix(_ a:Scene,_ b:Scene,_ t:Float) -> Scene { .init(pitch:a.pitch + (b.pitch - a.pitch) * t,zoom:exp(log(a.zoom) + (log(b.zoom) - log(a.zoom)) * t),level:a.level + (b.level - a.level) * t,veil:a.veil + (b.veil - a.veil) * t) }
    }
    private(set) var scene = Scene.home
    private var goal = Scene.home, flying = false, pace = SIMD4<Float>.zero, turnPace = Float(0), sun = Float(0), veil = Float(0), kept = (pitch:Float(0),zoom:Float(1),yaw:Float(0))
    /// How far the page on top is scrolled. The planet moves along with it.
    var scrolled:CGFloat = 0 { didSet { if scrolled != oldValue { awaken() } } }
    /// Letters on their way, each with how much of its time has run, and closed letters of others.
    var post:[(part:Float,given:Int,urgent:Bool)] = [], embers = 0
    private func whole(_ one:Scene) -> Scene { var one = one; if one == .home { one.level = level; one.pitch = kept.pitch; one.zoom = kept.zoom }; return one }
    func fly(_ to:Scene) {
        // The first page says where it wants to be seen from while the descent there has already begun.
        if to == .home, scene == .home, descent != nil { return }
        grab(); if scene == .home, to != .home, !flying { kept = (look.pitch,look.zoom,look.yaw) }
        scene = to; goal = to; flying = true; spin = .zero; scrolled = 0; awaken()
        if UIAccessibility.isReduceMotionEnabled { let end = whole(to); look.pitch = end.pitch; look.zoom = end.zoom; look.level = end.level; veil = end.veil }
    }
    /// The first look of the day: from far out in space down to the planet, in one long breath. A touch takes over at once.
    private var descent:(began:CFTimeInterval?,near:()->Void)?
    func land(_ near:@escaping ()->Void) {
        guard !UIAccessibility.isReduceMotionEnabled else { near(); return }
        descent = (nil,near); look.zoom = 0.09; look.pitch = 0.62; look.yaw = kept.yaw - 2.7; look.level = level; awaken()
    }
    private func descend(_ now:CFTimeInterval) {
        guard var fall = descent else { return }
        let began = fall.began ?? now; if fall.began == nil { fall.began = now; descent = fall }
        // Fast while there is nothing but night, and slower the nearer the ground comes.
        let t = Float(min(1,max(0,now - began - 0.3) / 3.2)), u = pow(t,1.4), s = 1 - pow(1 - u,3.4), turn = 1 - pow(1 - u,2.6)
        look.zoom = exp(log(0.09) * (1 - s)); look.pitch = 0.62 * (1 - turn); look.yaw = kept.yaw - 2.7 * (1 - turn)
        if t > 0.56 { fall.near(); descent?.near = {} }
        if t >= 1 { descent = nil }
    }
    private func grab() { if let fall = descent { descent = nil; fall.near() } }
    /// Between two scenes, led by a finger.
    func lead(_ from:Scene,_ to:Scene,_ part:CGFloat) { scene = to; goal = .mix(whole(from),whole(to),Float(part)); flying = true; awaken() }
    /// The middle of what is free, from the left. A strip at one side does not push the planet off center.
    var middle:Float = 0.5

    init(_ hub:MeshHub) {
        self.hub = hub
        super.init(frame:.zero,device:MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm; framebufferOnly = true; delegate = self; preferredFramesPerSecond = 60; backgroundColor = .black
        if let device, let library = device.makeDefaultLibrary() {
            queue = device.makeCommandQueue()
            func pipe(_ vertex:String,_ fragment:String,_ blend:Bool) throws -> MTLRenderPipelineState {
                let shape = MTLRenderPipelineDescriptor()
                shape.vertexFunction = library.makeFunction(name:vertex); shape.fragmentFunction = library.makeFunction(name:fragment)
                let color = shape.colorAttachments[0]!; color.pixelFormat = .bgra8Unorm
                if blend { color.isBlendingEnabled = true; color.sourceRGBBlendFactor = .one; color.destinationRGBBlendFactor = .oneMinusSourceAlpha; color.sourceAlphaBlendFactor = .zero; color.destinationAlphaBlendFactor = .one }
                return try device.makeRenderPipelineState(descriptor:shape)
            }
            pipes = try? (pipe("skyFull","skyBack",false),pipe("skyLine","skyLineInk",true),pipe("skyCraft","skyCraftInk",true))
        }
        let pan = UIPanGestureRecognizer(target:self,action:#selector(drag)); pan.delegate = self; addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target:self,action:#selector(pinched)); addGestureRecognizer(pinch)
        addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapped)))
    }
    required init(coder:NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        isPaused = window == nil
        if window != nil { hub.onFlow = { [weak self] flow in self?.orbits.add(flow); self?.awaken() }; refresh(); watch() } else { hub.onFlow = { _ in } }
    }
    /// It looks again by itself whenever the network or the tunnel has changed.
    private func watch() {
        withObservationTracking { _ = (hub.map,hub.people,hub.running,hub.ports,StarMesh.shared.gate.state,StarMesh.shared.gate.report.exits.count) } onChange:{ [weak self] in Task { @MainActor in guard let self, self.window != nil else { return }; self.refresh(); self.watch() } }
    }
    func refresh() {
        orbits.still = UIAccessibility.isReduceMotionEnabled
        orbits.set(hub.map); awaken()
        for id in tags.keys where hub.map.nodes[id] == nil { tags.removeValue(forKey:id)?.removeFromSuperview() }
        for node in hub.map.nodes.values {
            let tag = tags[node.id] ?? { let made = MeshTag(); made.addAction(UIAction { [weak self] _ in self?.picked(node.id) },for:.touchUpInside); addSubview(made); tags[node.id] = made; return made }()
            tag.show(MeshNames.title(hub,node),MeshNames.detail(node))
        }
    }
    private func awaken() { preferredFramesPerSecond = 60; if window != nil { isPaused = false } }

    // MARK: Touch

    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool { !(gesture is UIPanGestureRecognizer) || touch.location(in:self).x > PageReturnPan.edge }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        awaken()
        let move = pan.translation(in:self); pan.setTranslation(.zero,in:self)
        held = pan.state == .began || pan.state == .changed; if held { grab(); flying = false; pace = .zero; turnPace = 0 }
        turn(Float(move.x) * -0.0052,scene == .home ? Float(move.y) * 0.0042 : 0)
        if pan.state == .ended, !UIAccessibility.isReduceMotionEnabled {
            let speed = pan.velocity(in:self)
            spin = CGPoint(x:max(-3,min(3,speed.x * -0.0052)),y:scene == .home ? max(-1.4,min(1.4,speed.y * 0.0042)) : 0)
        } else { spin = .zero }
    }
    private func turn(_ x:Float,_ y:Float) { look.yaw += x; let stiff:Float = (look.pitch > 0.75 && y > 0) || (look.pitch < -0.35 && y < 0) ? 0.25 : 1; look.pitch = max(-0.5,min(0.95,look.pitch + y * stiff)) }
    @objc private func pinched(_ pinch:UIPinchGestureRecognizer) { guard scene == .home else { return }; grab(); flying = false; pace = .zero; turnPace = 0; spin = .zero; awaken(); look.zoom = max(0.6,min(2.6,look.zoom * Float(pinch.scale))); pinch.scale = 1 }
    @objc private func tapped(_ tap:UITapGestureRecognizer) {
        let at = tap.location(in:self)
        let near = orbits.bodies.compactMap { id,body -> (MeshAddress,CGFloat)? in
            guard !body.leaving, body.show > 0.15, let p = point(body.way * MeshOrbits.ground) else { return nil }
            return (id,hypot(p.x - at.x,p.y - at.y))
        }.min { $0.1 < $1.1 }
        picked(near.flatMap { $0.1 < 44 ? $0.0 : nil })
    }
    private func point(_ p:SIMD3<Float>) -> CGPoint? {
        guard sky.size.x > 0, sky.size.y > 0, MeshLook.visibility(sky,p) > 0.2 else { return nil }
        let c = MeshLook.point(sky,p)
        return CGPoint(x:CGFloat(c.x / sky.size.x) * bounds.width,y:CGFloat(c.y / sky.size.y) * bounds.height)
    }

    // MARK: Drawing

    func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize) {}
    func draw(in view:MTKView) {
        let now = CACurrentMediaTime(), dt = min(0.1,now - last); last = now
        orbits.step(dt)
        if descent != nil { descend(now) }
        else if flying {
            let end = goal == .home ? whole(.home) : goal, w:Float = 6.4, t = Float(min(dt,1 / 30))
            func step(_ x:inout Float,_ v:inout Float,_ to:Float) { v += (w * w * (to - x) - 2 * w * v) * t; x += v * t }
            var wide = log(look.zoom); step(&look.pitch,&pace.x,end.pitch); step(&wide,&pace.y,log(end.zoom)); look.zoom = exp(wide); step(&look.level,&pace.z,end.level); step(&veil,&pace.w,end.veil)
            let target = goal == .home || scene == .home ? kept.yaw : 0
            let nearest = target + ((look.yaw - target) / (2 * .pi)).rounded() * 2 * .pi
            step(&look.yaw,&turnPace,nearest)
            if abs(end.pitch - look.pitch) + abs(log(end.zoom) - wide) + abs(end.level - look.level) + abs(end.veil - veil) < 0.002, simd_length(pace) + abs(turnPace) < 0.004 { flying = false; pace = .zero; turnPace = 0 }
        } else if !held {
            turn(Float(spin.x * dt),Float(spin.y * dt)); spin.x *= exp(-dt * 2.4); spin.y *= exp(-dt * 2.4)
            // It settles back to a level view, never to another side.
            if look.pitch > 0.75 { look.pitch += (0.75 - look.pitch) * Float(1 - exp(-dt * 5)) }; if look.pitch < -0.35 { look.pitch += (-0.35 - look.pitch) * Float(1 - exp(-dt * 5)) }
        }
        let on:Float = hub.running ? 1 : 0; ember += (on - ember) * Float(1 - exp(-dt * 2.2)); if !flying { look.level += ((scene == .home ? level : scene.level) - look.level) * Float(1 - exp(-dt * 6)) }; look.middle += (middle - look.middle) * Float(1 - exp(-dt * 6))
        guard let pipes, let buffer = queue?.makeCommandBuffer(), let pass = currentRenderPassDescriptor, let drawable = currentDrawable, drawableSize.width > 0, drawableSize.height > 0 else { return }
        var seen = look; let rise = Float(scrolled / max(1,bounds.height)); seen.level -= rise
        sky = seen.sky(Float(drawableSize.width),Float(drawableSize.height),Float(contentScaleFactor),Float((now - began).truncatingRemainder(dividingBy:3600)))
        sky.me = SIMD4(MeshOrbits.me,ember)
        // The wave goes out only while a radio is really looking for others.
        let looking = hub.running && hub.ports.values.contains(.looking) && !orbits.still
        sky.wave = SIMD4(Float(((now - began) / 4.2).truncatingRemainder(dividingBy:1)),looking ? ember : 0,orbits.warmth,orbits.still ? 1 : 0)
        // While the internet comes from somewhere else, the way there stays lit.
        let tunnel = StarMesh.shared.gate.state, up:Float = tunnel == .on ? 1 : 0
        sun += (up - sun) * Float(1 - exp(-dt * 1.6)); sky.day = SIMD4(sun,veil,0.40 - rise,0.66 - rise)
        let gate = StarMesh.shared.gate.report.exits.first(where:\.main).map { [hub.map.me] + $0.path.dropFirst() }, exit = chosen == nil ? gate : nil
        var threads = MeshLook.threads(orbits,chosen:chosen,ways:chosen.flatMap { hub.map.ways[$0] } ?? exit,sky:sky)
        var crafts:[MeshLook.Craft] = orbits.bodies.sorted { $0.key < $1.key }.map { id,body in
            let node = hub.map.nodes[id], known = node.flatMap { hub.person(at:$0) }?.trusted == true
            return .init(place:SIMD4(body.way * MeshOrbits.ground,40),tint:SIMD4(known ? MeshLook.ember : MeshLook.white * 0.78,body.show * (chosen == nil || chosen == id ? 1 : 0.55)),
                         look:SIMD4(node?.exit == nil ? 0 : 1,node?.gives.share == true ? 1 : 0,node?.gives.mind.isEmpty == false ? 1 : 0,chosen == id ? 1 : 0))
        }
        crafts.append(.init(place:SIMD4(MeshOrbits.me * MeshOrbits.ground,44),tint:SIMD4(MeshLook.ember,0.25 + 0.75 * ember),look:SIMD4(-9,0,0,0)))
        if scene == .post { mail(&threads,&crafts) }
        if let device, let pen = buffer.makeRenderCommandEncoder(descriptor:pass) {
            var sky = sky, steps:Float = 48
            pen.setVertexBytes(&sky,length:MemoryLayout<MeshLook.Sky>.size,index:0); pen.setFragmentBytes(&sky,length:MemoryLayout<MeshLook.Sky>.size,index:0)
            pen.setRenderPipelineState(pipes.back); pen.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            if !threads.isEmpty, let lines = device.makeBuffer(bytes:threads,length:threads.count * MemoryLayout<MeshLook.Thread>.stride) {
                pen.setRenderPipelineState(pipes.line); pen.setVertexBuffer(lines,offset:0,index:1); pen.setVertexBytes(&steps,length:4,index:2)
                pen.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:98,instanceCount:threads.count)
            }
            if let bodies = device.makeBuffer(bytes:crafts,length:crafts.count * MemoryLayout<MeshLook.Craft>.stride) { pen.setRenderPipelineState(pipes.craft); pen.setVertexBuffer(bodies,offset:0,index:1); pen.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:crafts.count) }
            pen.endEncoding()
        }
        buffer.present(drawable); buffer.commit()
        placeTags()
        let quiet = !held && !flying && descent == nil && abs(up - sun) < 0.01 && !orbits.busy && abs(spin.x) + abs(spin.y) < 0.01 && abs(ember - on) < 0.01
        if quiet { preferredFramesPerSecond = looking ? 30 : 12; if scene == .gone { isPaused = true } }
    }
    /// Every letter is an arc to someone out of reach. Its light stands where its time does, with a spark for each device that carries a copy.
    private func mail(_ threads:inout [MeshLook.Thread],_ crafts:inout [MeshLook.Craft]) {
        let me = MeshOrbits.me, back = SIMD3<Float>(0,0.6,-0.8), right = SIMD3<Float>(1,0,0), high = MeshOrbits.ground
        for n in 0..<min(48,embers) { let a = Float(n) * 2.39996, r = 0.030 + 0.0075 * Float(n).squareRoot(), round:SIMD3<Float> = right * cos(a) + back * sin(a); crafts.append(.init(place:SIMD4(simd_normalize(me + round * r) * high,9),tint:SIMD4(MeshLook.ember,0.8),look:SIMD4(-9,0,0,0))) }
        let shown = post.prefix(7)
        for (n,one) in shown.enumerated() {
            let side:Float = shown.count == 1 ? 0.55 : -1.15 + 2.3 * Float(n) / Float(shown.count - 1), far:Float = 0.36 + 0.07 * Float((n * 2) % 3)
            let way:SIMD3<Float> = back * cos(side) + right * sin(side), to:SIMD3<Float> = me * cos(far) + way * sin(far), t:Float = max(0.04,min(0.97,one.part))
            threads.append(.init(a:SIMD4(me,high),b:SIMD4(to,high),tint:SIMD4(MeshLook.ember,0.34),part:SIMD4(0,1,2.4,0)))
            threads.append(.init(a:SIMD4(me,high),b:SIMD4(to,high),tint:SIMD4(MeshLook.white,1.3),part:SIMD4(0,t,one.urgent ? 6.4 : 4.6,2)))
            crafts.append(.init(place:SIMD4(to * high,26),tint:SIMD4(MeshLook.white,0.30),look:SIMD4(0,0,0,0)))
            let on:SIMD3<Float> = me * sin((1 - t) * far) + to * sin(t * far), up:Float = high + sin(t * .pi) * far * 0.24, at:SIMD3<Float> = simd_normalize(on) * up
            for k in 0..<min(9,one.given) { let a = Float(k) / Float(min(9,one.given)) * 2 * .pi; let round:SIMD3<Float> = right * cos(a) + me * sin(a); crafts.append(.init(place:SIMD4(at + round * 0.022,8),tint:SIMD4(MeshLook.white,0.9),look:SIMD4(-9,0,0,0))) }
        }
    }
    private func placeTags() {
        var reserved:[CGRect] = []
        if let home = point(MeshOrbits.me * MeshOrbits.ground) { reserved.append(CGRect(x:home.x - 21,y:home.y - 21,width:42,height:42)) }
        let ids = tags.keys.sorted { a,b in a == b ? false : a == chosen || (b != chosen && a < b) }
        for id in ids {
            guard let tag = tags[id] else { continue }
            guard let body = orbits.bodies[id], let at = point(body.way * MeshOrbits.ground) else { tag.alpha = 0; continue }
            let width = tag.bounds.width
            let x = max(width / 2 + 8,min(bounds.width - width / 2 - 8,at.x))
            let below = CGRect(x:x - width / 2,y:at.y + 11,width:width,height:30)
            let above = below.offsetBy(dx:0,dy:-52)
            let options = at.y > bounds.height * 0.61 ? [above,below] : [below,above]
            guard let frame = options.first(where:{ box in
                box.minY > safeAreaInsets.top && box.maxY < bounds.height && !reserved.contains(where:box.intersects)
            }) else { tag.alpha = 0; continue }
            reserved.append(frame)
            tag.alpha = CGFloat(body.show) * (chosen == nil || chosen == id ? 1 : 0.4)
            tag.center = CGPoint(x:frame.midX,y:frame.midY)
        }
    }
}
/// The name under a device.
private final class MeshTag:UIButton {
    override init(frame:CGRect) { super.init(frame:frame); titleLabel?.font = .face(ofSize:13,weight:.medium); setTitleColor(UIColor(white:1,alpha:0.92),for:.normal); layer.shadowOpacity = 0.9; layer.shadowRadius = 4; layer.shadowOffset = .zero }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ title:String,_ detail:String) { if currentTitle != title { UIView.performWithoutAnimation { setTitle(title,for:.normal); layoutIfNeeded() }; bounds = CGRect(x:0,y:0,width:min(150,intrinsicContentSize.width + 12),height:30) }; accessibilityLabel = title; accessibilityValue = detail }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { alpha > 0.2 && bounds.insetBy(dx:-8,dy:-8).contains(point) }
}
@MainActor enum MeshNames {
    static func title(_ hub:MeshHub,_ node:MeshMap.Node) -> String { hub.person(at:node)?.title ?? node.card?.name ?? meshText("Hidden node") }
    static func detail(_ node:MeshMap.Node) -> String {
        guard let steps = node.steps else { return meshText("No way there right now") }
        return steps == 1 ? meshText("Connected directly") : meshText("%lld steps away",steps)
    }
    static func name(_ kind:MeshLinkKind) -> String { switch kind { case .wifi,.loop: "Wi-Fi"; case .multipeer: "Multipeer"; case .bluetooth: "Bluetooth" } }
    static func size(_ bytes:Int64) -> String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
}
/// The opening in a page through which the planet below it can be touched.
struct MeshSkyView:UIViewRepresentable {
    @Binding var chosen:MeshAddress?
    var level:Double?, middle:Double = 0.5
    var post:[(part:Float,given:Int,urgent:Bool)] = [], held = 0
    @Environment(\.meshWay) private var way
    func makeUIView(context:Context) -> Opening { Opening() }
    func updateUIView(_ view:Opening,context:Context) {
        view.sky = way.sky
        let chosen = $chosen, now = chosen.wrappedValue
        view.apply = { sky in
            if let level { sky.level = Float(level) }; sky.middle = Float(middle); sky.post = post; sky.embers = held; sky.chosen = now
            sky.picked = { id in TouchFeedback.shared.play(.detent); withAnimation(.snappy(duration:0.3)) { chosen.wrappedValue = id } }
        }
    }
    /// Only the page that is on screen has a say, and touches here belong to the planet.
    final class Opening:UIView {
        weak var sky:MeshSky?
        var apply:(MeshSky)->Void = { _ in } { didSet { if window != nil, let sky { apply(sky) } } }
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil, let sky { apply(sky) } }
        override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? { guard bounds.contains(point), let sky, sky.window != nil else { return nil }; return sky.hitTest(convert(point,to:sky),with:event) }
    }
}
