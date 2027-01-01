import Foundation
import simd

/// Where everything stands on the ground. Each device keeps the distance it has in the network: one step away is close,
/// two steps are further out. They push each other apart and lean towards those they are connected to.
@MainActor final class MeshOrbits {
    struct Body {
        var way:SIMD3<Float>, speed = SIMD3<Float>.zero, show:Float = 0, steps:Int?, leaving = false
        var brightness:Float { steps == nil ? 0.32 : 1 }
    }
    struct Light { let path:[MeshAddress]; var t:Float; let weight:Float, sort:MeshFlow.Sort }
    nonisolated static let me = simd_normalize(SIMD3<Float>(0,0.80,0.60))
    /// People and their devices are on the ground, so everything here is. Just above it, so that nothing sinks in.
    nonisolated static let ground:Float = 1.003
    // Put the first hop on the inner ring, then fit increasingly distant hops toward the horizon.
    nonisolated static func turn(_ steps:Int) -> Float {
        0.30 + 0.48 * (1 - exp(-0.52 * Float(max(1,min(7,steps)) - 1)))
    }
    private(set) var bodies:[MeshAddress:Body] = [:]
    private(set) var lights:[Light] = []
    private(set) var links:[(MeshAddress,MeshAddress,MeshLinkKind)] = []
    private(set) var glow:[String:Float] = [:]
    private(set) var center:MeshAddress = ""
    private var waiting:[String:(MeshFlow,Int)] = [:], last:[String:Double] = [:], now = 0.0
    var still = false
    /// How warm the traffic is, from nothing to one.
    private(set) var warmth:Float = 0
    var busy:Bool { !lights.isEmpty || !waiting.isEmpty || warmth > 0.01 || bodies.values.contains { $0.leaving || abs($0.show - $0.brightness) > 0.01 || simd_length($0.speed) > 0.004 } }

    func set(_ map:MeshMap) {
        center = map.me
        for node in map.nodes.values.sorted(by:{ $0.id < $1.id }) {
            if var body = bodies[node.id] {
                if body.steps != node.steps { body.speed = .zero }
                body.steps = node.steps
                body.leaving = false
                bodies[node.id] = body
                continue
            }
            // Start on the real hop ring. A known device retains its bearing across address rotations.
            let angle = Self.seed(node.known ?? node.card?.id ?? node.id) * 2 * .pi
            let side = SIMD3<Float>(cos(angle),0.60 * sin(angle),-0.80 * sin(angle))
            let radius = Self.turn(node.steps ?? 7)
            var body = Body(way:Self.me * cos(radius) + side * sin(radius),steps:node.steps)
            if still { body.show = body.brightness }
            bodies[node.id] = body
        }
        for id in bodies.keys where map.nodes[id] == nil { bodies[id]!.leaving = true }
        var done:Set<String> = []; links = []
        for (far,kind) in map.links where map.nodes[far] != nil { links.append((map.me,far,kind)); done.insert(Self.pair(map.me,far)) }
        for node in map.nodes.values { for (far,kind) in node.near where far != map.me && map.nodes[far]?.near[node.id] != nil && done.insert(Self.pair(node.id,far)).inserted { links.append((node.id,far,kind)) } }
    }
    static func pair(_ a:String,_ b:String) -> String { a < b ? a + b : b + a }
    private static func seed(_ id:String) -> Float {
        let hash = id.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        return Float(hash >> 8) / Float(0xffffff)
    }
    /// Only this puts light on a line: bytes that were really sent.
    func add(_ flow:MeshFlow) {
        let key = flow.path.joined()
        if let old = waiting[key] { waiting[key] = (old.0,old.1 + flow.bytes) } else { waiting[key] = (flow,flow.bytes) }
    }
    func step(_ time:Double) {
        let dt = Float(min(0.05,time)); now += time
        // Traffic without a pause becomes a stream of lights, not one light for every packet.
        for (key,one) in waiting where now - (last[key] ?? -1) > 0.085 {
            waiting[key] = nil; last[key] = now
            guard one.0.path.count > 1, one.0.path.allSatisfy({ $0 == center || bodies[$0] != nil }), lights.count < 260 else { continue }
            let weight = min(1,0.32 + Float(log2(Double(max(64,one.1))) - 6) / 16)
            for at in 0..<one.0.path.count - 1 { glow[Self.pair(one.0.path[at],one.0.path[at + 1])] = 1 }
            warmth = min(1,warmth + weight * 0.16)
            if !still { lights.append(Light(path:one.0.path,t:0,weight:weight,sort:one.0.sort)) }
        }
        if last.count > 400 { last = last.filter { now - $0.value < 2 } }
        warmth *= exp(-dt * 0.9)
        for key in glow.keys { glow[key]! *= exp(-dt * 1.5); if glow[key]! < 0.01 { glow[key] = nil } }
        for at in lights.indices { lights[at].t += dt * 1.15 }
        lights.removeAll { $0.t > Float($0.path.count - 1) + 0.3 || $0.path.contains { $0 != center && bodies[$0] == nil } }

        let ids = bodies.keys.sorted()
        for id in ids {
            var body = bodies[id]!
            if body.leaving {
                body.show -= dt * (still ? 100 : 0.9)
                bodies[id] = body.show <= 0 ? nil : body; continue
            }
            body.show = still ? body.brightness : body.show + (body.brightness - body.show) * (1 - exp(-dt * 3.5))
            // A missing route has no hop count. Keep its last position until it returns or expires.
            guard let steps = body.steps else { body.speed = .zero; bodies[id] = body; continue }
            let way = body.way, goal = Self.turn(steps)
            let from = acos(max(-1,min(1,simd_dot(way,Self.me))))
            // Project the direction toward home onto this peer's tangent plane. Projecting the
            // displacement twice reverses the spring on the opposite hemisphere.
            let inward = Self.flat(Self.me,way)
            if still {
                body.speed = .zero
                let side = Self.flat(way,Self.me)
                if simd_length_squared(side) > 0 { body.way = Self.me * cos(goal) + side * sin(goal) }
                bodies[id] = body
                continue
            }
            var push = SIMD3<Float>.zero
            for other in ids where other != id { guard let there = bodies[other], !there.leaving, there.steps != nil else { continue }
                let gap = way - there.way, far = max(0.03,simd_length(gap)); if far < 0.9 { push += Self.flat(gap,way) * 0.055 / (far * far) } }
            for link in links { if link.0 == id, let there = bodies[link.1] { push += (there.way - way) * 0.9 } else if link.1 == id, let there = bodies[link.0] { push += (there.way - way) * 0.9 } }
            // Neighbours can move around their ring but cannot push each other off it.
            push -= way * simd_dot(push,way)
            push -= inward * simd_dot(push,inward)
            push += inward * (from - goal) * 20
            body.speed = (body.speed + push * dt) * exp(-dt * 7)
            let limit:Float = 0.55
            if simd_length(body.speed) > limit { body.speed *= limit / simd_length(body.speed) }
            body.way = simd_normalize(way + body.speed * dt)
            bodies[id] = body
        }
    }
    private static func flat(_ v:SIMD3<Float>,_ up:SIMD3<Float>) -> SIMD3<Float> { let w = v - up * simd_dot(v,up), l = simd_length(w); return l < 1e-4 ? .zero : w / l }
    func place(_ id:MeshAddress) -> SIMD4<Float>? { id == center ? SIMD4(Self.me,Self.ground) : bodies[id].map { SIMD4($0.way,Self.ground) } }
}
