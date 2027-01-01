import Foundation
import simd

/// One look at the sky, and the picture of it in numbers that the graphics unit reads. It knows nothing of the app.
struct MeshLook {
    struct Sky { var through = matrix_identity_float4x4, eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), ahead = SIMD4<Float>(), me = SIMD4<Float>(), size = SIMD4<Float>(), wave = SIMD4<Float>(), day = SIMD4<Float>() }
    struct Thread { var a:SIMD4<Float>, b:SIMD4<Float>, tint:SIMD4<Float>, part:SIMD4<Float> }
    struct Craft { var place:SIMD4<Float>, tint:SIMD4<Float>, look:SIMD4<Float> }
    var yaw:Float = 0, pitch:Float = 0, zoom:Float = 1
    /// Where this device should appear, from the top and from the left, as parts of the view.
    var level:Float = 0.52, middle:Float = 0.5

    func sky(_ width:Float,_ height:Float,_ scale:Float,_ time:Float) -> Sky {
        var out = Sky()
        let open:Float = 0.36, wide = width / height
        // A narrow screen steps back until the first circle fits.
        let away = 1 + max(2,1.62 / max(0.42,wide)) / zoom
        // Revolve around this device's local vertical, not the globe's north pole. Dragging
        // can change the bearing without leaving the entire network behind the horizon.
        let me = MeshOrbits.me, east = SIMD3<Float>(1,0,0), north = simd_cross(me,east)
        let right = east * cos(yaw) + north * sin(yaw)
        let forward = north * cos(yaw) - east * sin(yaw)
        let tilt = min(asin(me.y) - 0.52 - pitch,acos(1 / away) - MeshOrbits.turn(1) - 0.015)
        let eye = (me * cos(tilt) - forward * sin(tilt)) * away
        let ahead0 = simd_normalize(me - eye)
        // The view leans so that the edge of the planet and the sky behind it are in the picture.
        let lean = (level - 0.5) * 2 * open + 0.0
        let up0 = simd_cross(right,ahead0), ahead = simd_normalize(ahead0 + up0 * lean), up = simd_cross(right,ahead)
        let view = simd_float4x4(rows:[SIMD4(right,-simd_dot(right,eye)),SIMD4(up,-simd_dot(up,eye)),SIMD4(-ahead,simd_dot(ahead,eye)),SIMD4(0,0,0,1)])
        let near:Float = 0.05, far:Float = max(20,away + 3)
        let lens = simd_float4x4(rows:[SIMD4(1 / (open * wide),0,-(middle * 2 - 1),0),SIMD4(0,1 / open,0,0),SIMD4(0,0,far / (near - far),far * near / (near - far)),SIMD4(0,0,-1,0)])
        out.through = lens * view; out.eye = SIMD4(eye,1); out.right = SIMD4(right,open * wide); out.up = SIMD4(up,open); out.ahead = SIMD4(ahead,0)
        out.ahead.w = middle * 2 - 1
        out.size = SIMD4(width,height,scale,time)
        return out
    }
    static func point(_ sky:Sky,_ p:SIMD3<Float>) -> SIMD3<Float> { let c = sky.through * SIMD4(p,1); return SIMD3((c.x / c.w * 0.5 + 0.5) * sky.size.x,(0.5 - c.y / c.w * 0.5) * sky.size.y,c.w) }

    /// Fade the entire route segment as either end crosses the limb or the viewport.
    /// Tags, taps and links use the same visibility test at every zoom level.
    static func visibility(_ sky:Sky,_ p:SIMD3<Float>) -> Float {
        let point = point(sky,p)
        guard point.z > 0.05, point.x.isFinite, point.y.isFinite else { return 0 }
        let edge = min(point.x,point.y,sky.size.x - point.x,sky.size.y - point.y)
        let eye = SIMD3(sky.eye.x,sky.eye.y,sky.eye.z)
        let facing = simd_dot(simd_normalize(p),simd_normalize(eye - p))
        return max(0,min(1,edge / max(1,sky.size.z * 18),(facing + 0.04) / 0.10))
    }

    static let white = SIMD3<Float>(1.0,0.90,0.83), ember = SIMD3<Float>(0.94,0.42,0.24), dusk = SIMD3<Float>(0.62,0.66,0.74)
    @MainActor static func threads(_ orbits:MeshOrbits,chosen:MeshAddress?,ways:[MeshAddress]?,sky:Sky? = nil) -> [Thread] {
        var out:[Thread] = []
        var visibility:[MeshAddress:Float] = [:]
        if let sky {
            visibility = orbits.bodies.mapValues { Self.visibility(sky,$0.way * MeshOrbits.ground) }
            visibility[orbits.center] = Self.visibility(sky,MeshOrbits.me * MeshOrbits.ground)
        }
        for steps in Set(orbits.bodies.values.compactMap(\.steps)).sorted() { out.append(.init(a:SIMD4(MeshOrbits.turn(steps),0,0,MeshOrbits.ground),b:.zero,tint:SIMD4(ember,0.17),part:SIMD4(0,1,1.1,3))) }
        let route = Set(zip(ways ?? [],(ways ?? []).dropFirst()).map { MeshOrbits.pair($0,$1) })
        for (from,to,kind) in orbits.links {
            guard let a = orbits.place(from), let b = orbits.place(to) else { continue }
            let show = min(orbits.bodies[from]?.show ?? 1,orbits.bodies[to]?.show ?? 1) * min(visibility[from] ?? 1,visibility[to] ?? 1), key = MeshOrbits.pair(from,to), warm = orbits.glow[key] ?? 0, on = route.contains(key)
            let tint = kind == .bluetooth ? dusk : kind == .multipeer ? ember : simd_mix(ember,white,SIMD3(repeating:0.55))
            out.append(.init(a:a,b:b,tint:SIMD4(tint,(chosen != nil && !on ? 0.20 : 0.42 + 0.75 * warm + (on ? 0.5 : 0)) * show),part:SIMD4(0,1,on ? 4.4 : 3.2,kind == .bluetooth ? 1 : 0)))
        }
        for light in orbits.lights {
            for leg in 0..<light.path.count - 1 {
                let t = light.t - Float(leg)
                guard t > 0, t < 1.28, let a = orbits.place(light.path[leg]), let b = orbits.place(light.path[leg + 1]) else { continue }
                let show = min(visibility[light.path[leg]] ?? 1,visibility[light.path[leg + 1]] ?? 1)
                let tint = light.sort == .mine ? white : light.sort == .toMe ? simd_mix(ember,white,SIMD3(repeating:0.75)) : ember
                out.append(.init(a:a,b:b,tint:SIMD4(tint,show * (1.1 + light.weight) * min(1,(1.28 - t) * 4)),part:SIMD4(max(0,t - 0.20 - 0.10 * light.weight),min(1,t),3.6 + 3.4 * light.weight,2)))
            }
        }
        return out
    }
}
