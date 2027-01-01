import Metal
import Foundation
import UIKit
import simd

/// Lighting in the portrait coordinate system. The key and backlight always
/// share the bright side of the projected aperture. RGB intensities are linear.
nonisolated enum CompanionStage {
    /// Let small shifts play out inside the frame. Track larger steps in the
    /// ground plane without feeding camera motion back into IK or steering.
    struct TravelCamera {
        private(set) var offset = SIMD2<Float>.zero

        mutating func advance(head: SIMD2<Float>?, width: Float, dt: Float) -> SIMD2<Float> {
            let free = SIMD2<Float>(0.05 * width, 0.08)
            let anchor = head ?? .zero
            let target = anchor - simd_clamp(anchor, -free, free)
            offset += (target - offset) * (1 - exp(-6 * dt))
            return offset
        }
    }

    static func shaderSource(in root: URL) throws -> String {
        try ["NativeCharacter", "YunaPhysics", "CompanionFur", "CompanionNPR", "CompanionHalloween", "CompanionWater", "CompanionRooms", "CompanionNights", "CompanionAir"].map {
            try String(contentsOf: root.appendingPathComponent($0 + ".metal.txt"), encoding: .utf8)
        }.joined(separator: "\n")
    }

    // Stored indices are stable, including the original four studio backdrops.
    static let backgrounds = ["goldenHour", "blueHour", "candlelight", "halloween",
                              "mist", "afterglow", "aurora", "rain"]

    static func perspective(_ fov:Float,_ aspect:Float,_ near:Float,_ far:Float) -> simd_float4x4 {
        let y=1/tan(fov*0.5),x=y/max(0.4,aspect),z=far/(near-far)
        return simd_float4x4(SIMD4(x,0,0,0),SIMD4(0,y,0,0),SIMD4(0,0,z,-1),SIMD4(0,0,near*z,0))
    }
    static func orthogonal(_ x:Float,_ y:Float,_ near:Float,_ far:Float) -> simd_float4x4 {
        let z=1/(near-far)
        return simd_float4x4(SIMD4(1/x,0,0,0),SIMD4(0,1/y,0,0),SIMD4(0,0,z,0),SIMD4(0,0,z*near,1))
    }
    static func viewAt(_ eye:SIMD3<Float>,_ target:SIMD3<Float>) -> simd_float4x4 {
        let z=simd_normalize(eye-target), x=simd_normalize(cross(SIMD3<Float>(0,1,0),z)), y=cross(z,x)
        return simd_transpose(simd_float4x4(SIMD4(x,-dot(x,eye)),SIMD4(y,-dot(y,eye)),SIMD4(z,-dot(z,eye)),SIMD4(0,0,0,1)))
    }

    static func lightSize(_ size: CGSize, detail: Int = 0, fine: Bool = false) -> (Int, Int) {
        // Flames and drops on glass are a few pixels across. Soft rooms are not.
        if fine {
            let factor = min(0.5, 1344 / max(1, size.width, size.height)) / (1 + 0.5 * CGFloat(min(2, max(0, detail))))
            return (max(1, Int((size.width * factor).rounded())), max(1, Int((size.height * factor).rounded())))
        }
        // The layered Gothic matte retains masonry edges even at conversation distance.
        let factor = min(0.25, 384 / max(1, size.width, size.height)) * (1 + 0.5 * CGFloat(min(2, max(0, detail))))
        return (max(1, Int((size.width * factor).rounded())), max(1, Int((size.height * factor).rounded())))
    }
}

/// Day and night cross over on the same curve as a change of scene.
nonisolated struct CompanionDaylight {
    private(set) var night: Float = -1
    private var start: Float = 0, end: Float = -1, progress: Float = 1

    mutating func advance(dark: Bool, delta: Float, reduced: Bool) -> Float {
        let target: Float = dark ? 1 : 0
        if end != target {
            // The first frame starts where the system already is.
            progress = end < 0 ? 1 : 0
            start = max(0, night)
            end = target
        }
        progress = min(1, progress + max(0, delta) / (reduced ? 0.18 : 1.4))
        let w = progress * progress * (3 - 2 * progress)
        night = progress == 1 ? end : start + (end - start) * w
        return night
    }
}

/// The light rig and the background share one curve. Interruptions start
/// from the currently visible mixture, including partial fades.
nonisolated struct CompanionMoodTransition {
    private var start = SIMD8<Float>.zero
    private var end = SIMD8<Float>.zero
    private var current = SIMD8<Float>.zero
    private var progress: Float = 1

    mutating func advance(to scene: Int, delta: Float, reduced: Bool) -> SIMD8<Float> {
        var target = SIMD8<Float>.zero
        target[CompanionStage.backgrounds.indices.contains(scene) ? scene : 0] = 1
        if end != target {
            start = current
            progress = end == .zero ? 1 : 0
            end = target
        }
        progress = min(1, progress + max(0, delta) / (reduced ? 0.18 : 0.86))
        let w = progress * progress * (3 - 2 * progress)
        current = progress == 1 ? end : start * (1 - w) + end * w
        return current
    }
}

/// One metered orbit camera drives the existing Metal view, including the settings preview.
/// X is the vertical span at the subject plane in metres, Y and Z are orbit angles in radians.
@MainActor final class CompanionLens: NSObject, UIGestureRecognizerDelegate {
    enum Shot: String, CaseIterable {
        case portrait, waist, medium, full
        static let home: Shot = .medium
        var span: Float {
            switch self {
            case .portrait: 0.56
            case .waist: 0.98
            case .medium: 1.34
            case .full: 2.29
            }
        }
    }
    typealias Vector = SIMD3<Float>
    weak var surface: CompanionGlassInteraction?
    var didAdjust: (() -> Void)?
    var didTouch: (() -> Void)?
    var didReset: (() -> Void)?
    var editing = false
    var reduced = false
    private var anchor: Float = 1
    private var velocity = Vector.zero
    private var goal = Vector(Shot.home.span,0,0)
    private var current = Vector(Shot.home.span,0,0)
    var motionSpan: Float { current.x }
    var gazeTarget: SIMD2<Float>? {
        guard dragging || abs(current.y) > 0.045 || abs(current.z) > 0.012 else { return nil }
        return simd_clamp(SIMD2(current.y * 1.8, current.z * 3.5), SIMD2(repeating:-1), SIMD2(repeating:1))
    }
    private var dragging = false
    private var pinching = false
    private var destination = Vector(Shot.home.span,0,0)
    var moving: Bool { dragging || pinching || simd_length_squared(destination-current) > 0.0000001 ||
        simd_length_squared(velocity) > 0.000001 }

    func install(on view: UIView) {
        view.isUserInteractionEnabled = true
        view.isMultipleTouchEnabled = true
        let pan = UIPanGestureRecognizer(target:self, action:#selector(orbit(_:)))
        pan.maximumNumberOfTouches = 1
        let zoom = UIPinchGestureRecognizer(target:self, action:#selector(magnify(_:)))
        let twice = UITapGestureRecognizer(target:self, action:#selector(home))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target:self, action:#selector(wake))
        once.require(toFail: twice)
        for gesture in [pan, zoom, twice, once] {
            gesture.delegate = self
            view.addGestureRecognizer(gesture)
        }
    }

    // A pan starting on real geometry belongs to that surface. A background
    // pan or a deliberate two-finger zoom retains the existing camera controls.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if recognizer is UIPinchGestureRecognizer { return true }
        if recognizer is UIPanGestureRecognizer || (recognizer as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 {
            return surface?.owns(touch.location(in: recognizer.view)) != true
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let zoom = gestureRecognizer as? UIPinchGestureRecognizer,
              zoom.numberOfTouches == 2, let view = zoom.view, let surface else { return true }
        let a = zoom.location(ofTouch: 0, in: view), b = zoom.location(ofTouch: 1, in: view)
        // Two anchored fingers belong to the mesh, even on distant sleeves.
        // Start with at least one finger on the background to zoom.
        return !surface.owns(a) || !surface.owns(b)
    }

    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                     shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer
    }

    func compose(_ shot: Shot) {
        velocity = .zero
        goal = Vector(shot.span,0,0)
        didTouch?()
    }
    @objc private func wake() { didTouch?() }
    @objc private func home() { compose(.home); didReset?() }
    private func bound() {
        let next = simd_clamp(goal, Vector(0.49,-0.79,-0.14), Vector(2.45,0.79,0.14))
        for i in 0..<3 where next[i] != goal[i] { velocity[i] = 0 }
        goal = next
    }
    @objc private func magnify(_ sender: UIPinchGestureRecognizer) {
        if sender.state == .began {
            anchor = goal.x
            velocity = .zero
            pinching = true
            surface?.setZooming(true)
            didAdjust?(); wake()
        }
        let scale = max(0.1,Float(sender.scale))
        goal.x = anchor / scale
        if sender.state != .changed && sender.state != .began {
            pinching = false
            surface?.setZooming(false)
            if sender.state == .ended && !reduced {
                velocity.x = max(-1.5,min(1.5,-goal.x * Float(sender.velocity) / scale))
            }
        }
        bound()
    }
    @objc private func orbit(_ sender: UIPanGestureRecognizer) {
        guard let view = sender.view else { return }
        if sender.state == .began {
            velocity = .zero
            dragging = true
            didAdjust?(); wake()
        }
        let shift = sender.translation(in:view)
        sender.setTranslation(.zero,in:view)
        let sx = Float(1.44 / max(280,min(view.bounds.width,740)))
        let sy = Float(0.48 / max(350,view.bounds.height))
        if !pinching {
            goal.y -= Float(shift.x) * sx
            goal.z += Float(shift.y) * sy
        }
        if sender.state != .changed && sender.state != .began {
            dragging = false
            if sender.state == .ended && !reduced && !pinching {
                let v = sender.velocity(in:view)
                velocity.y = max(-2,min(2,-Float(v.x)*sx))
                velocity.z = max(-0.4,min(0.4,Float(v.y)*sy))
            }
        }
        bound()
    }

    static func avatarViewport(size: Int, span: Float, aspect: Float, center: SIMD2<Float>) -> MTLViewport {
        let extent = Double(size)
        let ratio = max(0.01, Double(aspect))
        let h = extent * max(1, 1 / ratio, Double(span / 0.34))
        let w = max(extent, h * ratio)
        func origin(_ scale: Double, _ focus: Float) -> Double {
            min(0, max(extent - scale, extent / 2 - scale * Double(focus)))
        }
        return MTLViewport(originX: origin(w, center.x), originY: origin(h, center.y),
                           width: w, height: h, znear: 0, zfar: 1)
    }

    func advance(_ dt: Float, aspect: Float, selecting: Bool, inspecting: Bool, headWidth: Float = 0,
                 crownToEyes: Float = 0) -> Vector {
        let dt = dt.isFinite ? min(0.1, max(0, dt)) : 0
        let decay = exp(-10 * dt)
        velocity = reduced ? .zero : velocity
        goal += velocity * ((1 - decay) / 10)
        velocity *= decay
        bound()
        destination = selecting ? Vector(Shot.home.span,0.055,0) : goal
        if editing || inspecting {
            // Long ears and high hair ornaments change the space above the
            // eyes. Keep the jaw inside the exposed part of a portrait preview.
            let inspectorSpan = max(0.75, min(1.28, (crownToEyes + 0.12) / 0.34))
            destination.x = editing ? 0.85 : inspectorSpan
        }
        // Tall split windows need extra lateral clearance for the hands.
        if aspect < 0.45 { destination.x *= min(1.19,0.45/max(aspect,0.27)) }
        if aspect > 0.65 && !inspecting && !editing {
            // Larger viewports can trade a little leg room for face detail.
            let amount = min(1, (aspect - 0.65) / 0.45)
            destination.x *= 1 - amount * 0.085 * max(0, 1 - abs(destination.x - 1.34) / 0.66)
        }
        destination.x = max(destination.x, headWidth / max(0.23, aspect))
        current += (destination - current) * (reduced ? 1 : 1-exp(-(dragging || pinching ? 36 : 9)*dt))
        return current
    }
}

#if DEBUG
extension CompanionStage {
    // Compile every PSO independently. Tiny reference shaders distinguish
    // failures in instrumentation from binding errors in the scene itself.
    static func validationFailures(_ device: MTLDevice, root: URL) throws -> [String] {
        var failures = [String]()
        var transcript = ""
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("CompanionPSO.log")
        func trace(_ entry: String) {
            print("Stage validation", entry)
            transcript += entry + "\n"
            try? transcript.write(to: log, atomically: true, encoding: .utf8)
        }
        trace("begin \(device.name)")
        let requested = ProcessInfo.processInfo.environment["MTL_SHADER_VALIDATION"] == "1"
        func report(_ name: String, _ state: MTLShaderValidation) {
            trace(name + (state == .enabled ? " instrumented" : " compile only"))
            if requested && state != .enabled {
                failures.append(name + " did not receive requested instrumentation")
            }
        }
        let control = try device.makeLibrary(source: """
            #include <metal_stdlib>
            using namespace metal;
            vertex float4 probeVertex(uint i [[vertex_id]]) { return float4(i, 0, 0, 1); }
            fragment half4 probeUnbound() { return half4(1.h); }
            fragment half4 probeConstant(constant float4 &p [[buffer(0)]]) { return half4(p); }
            kernel void probeWrite(device uint *p [[buffer(0)]], uint i [[thread_position_in_grid]]) { p[i] = i; }
            """, options: nil)
        trace("control library compiled")
        let source = try CompanionStage.shaderSource(in: root) + CompanionSurfaceQuery.alphaSource
        let library = try device.makeLibrary(source: source, options: nil)
        let direct = try device.makeLibrary(source: "#define COMPANION_DIRECT_TEXTURES 1\n" + source, options: nil)
        let particles = try device.makeLibrary(source: String(contentsOf:
            root.appendingPathComponent("CompanionParticles.metal.txt"), encoding: .utf8), options: nil)
        trace("scene, direct and particle libraries compiled")
        func draw(_ library: MTLLibrary, _ vs: String, _ fs: String, _ color: MTLPixelFormat,
                  depth: Bool = false, blend: Bool = false, variant: String = "") {
            let name = fs + variant
            do {
                trace("render " + name)
                let d = MTLRenderPipelineDescriptor()
                d.label = name
                // An explicit environment request must exercise the same
                // descriptor path used by the live renderer.
                if !requested { d.shaderValidation = .enabled }
                d.vertexFunction = library.makeFunction(name: vs)
                d.fragmentFunction = library.makeFunction(name: fs)
                d.depthAttachmentPixelFormat = depth ? .depth32Float : .invalid
                d.colorAttachments[0].pixelFormat = color
                if blend {
                    d.colorAttachments[0].isBlendingEnabled = true
                    d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                    d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                trace(name + " render descriptor ready")
                let state = try device.makeRenderPipelineState(descriptor: d)
                trace(name + " pipeline compiled")
                report(name, state.shaderValidation)
            } catch {
                let message = "\(name) failed. \(error)"
                trace(message)
                failures.append(message)
            }
        }
        draw(library, "companionInkVertex", "companionAnimeFragment", .rgba16Float, depth: true, blend: true)
        draw(direct, "companionInkVertex", "companionAnimeFragment", .rgba16Float, depth: true, blend: true, variant: " direct")
        draw(library, "companionPortraitVertex", "companionVisibilityFragment", .rgba8Unorm, depth: true)
        draw(library, "companionShadowVertex", "companionCutoutShadow", .invalid, depth: true)
        draw(library, "companionCompositeVertex", "companionRimFragment", .rgba8Unorm)
        draw(library, "companionCompositeVertex", "companionCompositeFragment", .bgra8Unorm)
        draw(library, "companionCompositeVertex", "companionWindowLight", .rgba16Float)
        draw(library, "companionCompositeVertex", "companionSceneCard", .rgba8Unorm)
        draw(library, "companionCompositeVertex", "yunaTemporal", .rgba16Float)
        draw(library, "companionFurVertex", "companionFurFragment", .rgba16Float, depth: true, blend: true)
        draw(particles, "emotionGeometry", "emotionShading", .rgba16Float, blend: true)
        for name in ["companionPrefilterStage", "companionDockMeter", "yunaGuidePredictV4", "yunaGuideStepV3",
                     "yunaGuideSampleV3", "yunaSkin", "companionTouchCoverage", "emotionUpdate", "probeWrite"] {
            do {
                trace("compute " + name)
                let d = MTLComputePipelineDescriptor()
                d.label = name
                // An explicit environment request must exercise the same
                // descriptor path used by the live renderer.
                if !requested { d.shaderValidation = .enabled }
                d.computeFunction = (name == "emotionUpdate" ? particles : name == "probeWrite" ? control : library).makeFunction(name: name)
                trace(name + " compute descriptor ready")
                let state = try device.makeComputePipelineState(descriptor: d, options: [], reflection: nil)
                trace(name + " pipeline compiled")
                report(name, state.shaderValidation)
            } catch {
                let message = "\(name) failed. \(error)"
                trace(message)
                failures.append(message)
            }
        }
        draw(control, "probeVertex", "probeConstant", .rgba16Float)
        draw(control, "probeVertex", "probeUnbound", .rgba16Float)
        trace("end, failures \(failures.count)")
        return failures
    }
}
#endif
