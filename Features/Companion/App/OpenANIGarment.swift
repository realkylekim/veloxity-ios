import simd

/// The OpenANI-1 player profile (openani/garment.py). Metres relative to the
/// hips. Packed PMX bind space has +X to the character's left. The model's
/// across-shoulder axis runs from the left shoulder to the right.
struct OpenANIGarment: Sendable {
    private static let rowCount = 18
    private static let step: Float = 0.04
    private static let bottom: Float = -0.64
    private static let diagonal: Float = 0.70710678
    private static let empty: [Float] = [10,-10,10,-10,-10,-10,-10,-10]
    private(set) var values = Array(repeating: empty, count: rowCount).flatMap { $0 }
    private(set) var present = false
    private(set) var waist: [CompanionHipContact] = []

    init() {}

    init(guides: [YunaGuide], names: [String], rest: [SIMD3<Float>],
         vertices: UnsafeRawBufferPointer? = nil) {
        guard let hip = names.firstIndex(where: { $0 == "CC_Base_Hip" || $0 == "Hip" }),
              rest.indices.contains(hip) else { return }
        waist = CompanionHipContact.measure(vertices, names: names, rest: rest)
        let origin = rest[hip]
        let skirt = guides.map { $0.kind == 2 && ($0.role == "skirt" || $0.role == "dress") }
        guard skirt.contains(true) else { return }

        // Intersect authored guide segments with every crossed slab. This
        // keeps sparse hems continuous between mesh rings and across LODs.
        for (i, guide) in guides.enumerated() where skirt[i] {
            for (p, q) in zip(guide.points, guide.points.dropFirst()) {
                let a = p - origin, b = q - origin
                guard length_squared(a) < 16, length_squared(b) < 16 else { continue }
                let dy = b.y - a.y
                for row in 0..<Self.rowCount {
                    let low = Self.bottom + Float(row) * Self.step
                    let high = low + Self.step
                    guard max(a.y, b.y) >= low, min(a.y, b.y) < high else { continue }
                    if abs(dy) < 1e-7 {
                        include(a, row)
                        include(b, row)
                    } else {
                        include(a + (b - a) * min(1, max(0, (low - a.y) / dy)), row)
                        include(a + (b - a) * min(1, max(0, (high - a.y) / dy)), row)
                    }
                }
            }
        }
        // The skirt's outer surface can extend past the guide centre lines.
        // Read only positive skirt bindings in the YunaRest stream. Bows,
        // sleeves, and legs in the same material must not enlarge the skirt.
        guard let vertices, vertices.count.isMultiple(of: 84) else { return }
        for base in stride(from: 0, to: vertices.count, by: 84) {
            let y = vertices.loadUnaligned(fromByteOffset: base + 4, as: Float.self) - origin.y
            let band = (y - Self.bottom) / Self.step
            guard band >= 0, band < Float(Self.rowCount) else { continue }
            for slot in 0..<4 {
                let id = Int(vertices.loadUnaligned(fromByteOffset: base + 56 + slot * 2, as: UInt16.self))
                guard skirt.indices.contains(id), skirt[id],
                      vertices.loadUnaligned(fromByteOffset: base + 64 + slot * 2, as: Float16.self) > 0 else { continue }
                let x = vertices.loadUnaligned(fromByteOffset: base, as: Float.self) - origin.x
                let z = vertices.loadUnaligned(fromByteOffset: base + 8, as: Float.self) - origin.z
                if x*x + z*z < 4 { include([x, y, z], Int(band)) }
                break
            }
        }
    }

    private mutating func include(_ p: SIMD3<Float>, _ row: Int) {
        // Bound measured skirt bounds to realistic hip-level clearance so
        // wide floating capes, ribbons, or flared dress tails do not inflate
        // the arm-avoidance volume into an A-pose hull.
        let x = min(0.20, max(-0.20, -p.x))
        let z = min(0.16, max(-0.20, p.z))
        let i = 8 * row
        let d = Self.diagonal
        values[i] = min(values[i], x)
        values[i+1] = max(values[i+1], x)
        values[i+2] = min(values[i+2], z)
        values[i+3] = max(values[i+3], z)
        values[i+4] = max(values[i+4], min(0.22, (x + z) * d))
        values[i+5] = max(values[i+5], min(0.22, (x - z) * d))
        values[i+6] = max(values[i+6], min(0.22, (-x + z) * d))
        values[i+7] = max(values[i+7], min(0.22, (-x - z) * d))
        present = true
    }

    /// Reference for checking the ML Program's garment.describe preprocessing.
    var descriptor: [Float] {
        var result = [Float](repeating: 0, count: Self.rowCount * 9)
        for row in 0..<Self.rowCount where values[8*row+1] >= values[8*row] {
            result[row] = 1
            for i in 8*row..<(8*row+8) { result[Self.rowCount + i] = 3 * values[i] }
        }
        return result
    }

    /// The 18 training bands are discrete. For the displayed hand, overlap
    /// neighbouring bands continuously and blend the normals at a corner.
    /// The model still receives its original 18 x 8 profile, unmodified.
    func correction(_ point: SIMD3<Float>, side: Float) -> SIMD3<Float> {
        guard present, length_squared(point) < 16 else { return .zero }
        let x = point.x * side, z = point.z, d = Self.diagonal
        let band = (point.y - Self.bottom) / Self.step
        guard band > -0.5, band < Float(Self.rowCount) + 0.5 else { return .zero }
        let row = Int(floor(band))
        let first = max(0, row - 1), last = min(Self.rowCount - 1, row + 1)
        var result = SIMD3<Float>.zero
        var depth: Float = 0
        for row in first...last {
            let i = row * 8
            guard values[i+1] >= values[i] else { continue }
            let diagonal = i + (side > 0 ? 6 : 4)
            let across = x - (side > 0 ? -values[i] : values[i+1])
            let back = values[i+2] - z, front = z - values[i+3]
            let plus = (x + z) * d - values[diagonal]
            let minus = (x - z) * d - values[diagonal+1]
            let gap = max(across, back, front, plus, minus)
            guard gap < 0.012 else { continue }
            func ramp(_ x: Float) -> Float {
                let t = min(1, max(0, x))
                return t * t * (3 - 2 * t)
            }
            func weight(_ g: Float) -> Float { ramp(1 + (g - gap) / 0.014) }
            let overlap = ramp((1 - abs(band - Float(row) - 0.5)) * 2)
            let demand = (0.012 - gap) * overlap
            guard demand > 0 else { continue }
            let a = weight(plus) * d, b = weight(minus) * d
            let vector = SIMD3<Float>(side * (weight(across) + a + b), 0, weight(front) - weight(back) + a - b)
            let normal = length_squared(vector) > 1e-8 ? normalize(vector) : SIMD3(side,0,0)
            // Adjacent bands can exchange dominance without rotating the
            // projection by 45 degrees in one tick.
            let blend = depth == 0 ? 1 : ramp(0.5 + (demand - depth) / 0.012)
            let axis = result + (normal - result) * blend
            result = length_squared(axis) > 1e-8 ? normalize(axis) : normal
            depth = max(demand, depth)
        }
        return result * depth
    }
}
