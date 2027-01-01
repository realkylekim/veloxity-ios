import simd

/// A measured waist patch on one side of a rig. The skin weights keep the
/// patch attached between hip and spine as the rib cage counter-rotates.
struct CompanionHipContact: Sendable {
    typealias V = SIMD3<Float>
    let point: V
    let normal: V
    let influences: [(Int, Float)]
    let palmLength: Float
    let pad: Float

    static func measure(_ bytes: UnsafeRawBufferPointer?, names: [String], rest: [V]) -> [Self] {
        let names = names.map { $0.hasPrefix("CC_Base_") ? String($0.dropFirst(8)) : $0 }
        guard let hip = names.firstIndex(of: "Hip"), let spine = names.firstIndex(of: "Spine01"),
              rest.count == names.count else { return [] }
        let torso = Set(["Hip","Waist","Spine01","Spine02","Pelvis"].compactMap { names.firstIndex(of: $0) })
        let origin = rest[hip]
        let height = min(0.10, max(0.062, (rest[spine].y - origin.y) * 0.53))
        return ["L_", "R_"].compactMap { side -> Self? in
            guard let hand = names.firstIndex(of: side+"Hand"),
                  let mid = names.firstIndex(of: side+"Mid1") else { return nil }
            let sign: Float = side == "L_" ? 1 : -1
            let length = distance(rest[hand], rest[mid])
            let radius = min(0.019, max(0.011, 0.208 * length))
            var patch = origin + V(sign * height * 1.37, height, -0.02)
            var influences = [(hip, Float(1))]
            var flank = normalize(V(sign, 0.40, 0.11))
            var best: Float = -.infinity
            // Match YunaRest's six packed joint indices and half weights.
            // Reject arm, hair and rigid accessory vertices beside the waist.
            if let bytes, bytes.count.isMultiple(of: 84) {
                for base in stride(from: 0, to: bytes.count, by: 84) {
                    let p = V(bytes.loadUnaligned(fromByteOffset: base, as: Float.self),
                              bytes.loadUnaligned(fromByteOffset: base+4, as: Float.self),
                              bytes.loadUnaligned(fromByteOffset: base+8, as: Float.self))
                    let d = p - origin
                    guard d.x * sign > 0.045, d.x * sign < 0.185,
                          abs(d.y - height) < 0.018, abs(d.z + 0.018) < 0.046 else { continue }
                    let score = d.x * sign - 0.88 * abs(d.y - height) - 0.63 * abs(d.z + 0.018)
                    guard score > best else { continue }
                    var weights: [(Int,Float)] = []
                    var total: Float = 0
                    for slot in 0..<6 {
                        let bone = Int(bytes[base + 32 + slot])
                        let w = Float(bytes.loadUnaligned(fromByteOffset: base+40+2*slot, as: Float16.self))
                        if torso.contains(bone), w > 0 { weights.append((bone,w)); total += w }
                    }
                    guard total >= 0.65 else { continue }
                    // Use the skinned surface normal, constrained to the anatomical
                    // flank so a seam or a projecting belt cannot flip the wrist.
                    let n = V(bytes.loadUnaligned(fromByteOffset: base+12, as: Float.self),
                              bytes.loadUnaligned(fromByteOffset: base+16, as: Float.self),
                              bytes.loadUnaligned(fromByteOffset: base+20, as: Float.self))
                    let reference = normalize(V(sign, 0.40, 0.11))
                    flank = dot(n,reference) > 0.6 && length_squared(n) < 1.3
                        ? normalize(reference + 0.60 * n) : reference
                    patch = p
                    influences = weights.map { ($0.0, $0.1 / total) }
                    best = score
                }
            }
            return Self(point: patch, normal: flank, influences: influences, palmLength: length * 0.58, pad: radius)
        }
    }

    func posed(_ world: (Int) -> simd_float4x4) -> (point: V, normal: V) {
        var p = SIMD4<Float>.zero, n = SIMD4<Float>.zero
        for (i, w) in influences {
            let m = world(i)
            p += (m * SIMD4(point, 1)) * w
            n += (m * SIMD4(normal, 0)) * w
        }
        return (V(p.x,p.y,p.z), normalize(V(n.x,n.y,n.z)))
    }
}
