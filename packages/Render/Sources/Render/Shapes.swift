import Foundation
import simd

/// The handles' shapes, in points on screen, along z.
enum Shapes {
    typealias Triangles = (positions: [SIMD3<Float>], normals: [SIMD3<Float>])

    /// Goes around z. Every profile point is (radius, height).
    private static func lathe(_ profile: [(Float, Float)], _ out: inout Triangles, sides: Int = 20) {
        for k in 1..<profile.count {
            let (r0, z0) = profile[k - 1], (r1, z1) = profile[k], slope = normalize(SIMD2(z1 - z0, r0 - r1) + 1e-9)
            for i in 0..<sides {
                let a = Float(i) / Float(sides) * 2 * .pi, b = Float(i + 1) / Float(sides) * 2 * .pi
                func p(_ r: Float, _ z: Float, _ t: Float) -> SIMD3<Float> { SIMD3(r * cos(t), r * sin(t), z) }
                func n(_ t: Float) -> SIMD3<Float> { SIMD3(slope.x * cos(t), slope.x * sin(t), slope.y) }
                out.positions += [p(r0, z0, a), p(r0, z0, b), p(r1, z1, b), p(r0, z0, a), p(r1, z1, b), p(r1, z1, a)]
                out.normals += [n(a), n(b), n(b), n(a), n(b), n(a)]
            }
        }
    }
    static func arrow() -> Triangles { var t: Triangles = ([], []); lathe([(0, 14), (1.6, 14), (1.6, 88), (0, 88)], &t); return t }
    static func cone() -> Triangles { var t: Triangles = ([], []); lathe([(0, -8), (6.5, -8), (0, 12)], &t); return t }
    static func handleCube() -> Triangles {
        var t: Triangles = ([], [])
        let h: Float = 5.5
        for a in 0..<3 { for s: Float in [-1, 1] {
            var n = SIMD3<Float>.zero, u = n, v = n
            n[a] = s; u[(a + 1) % 3] = h; v[(a + 2) % 3] = h
            let c = n * h
            t.positions += [c - u - v, c + u - v, c + u + v, c - u - v, c + u + v, c - u + v]
            t.normals += Array(repeating: n, count: 6)
        } }
        return t
    }
    static func ring() -> Triangles {
        var t: Triangles = ([], [])
        let big = Float(Handles.ring), small: Float = 1.8, sides = 96, round = 8
        func p(_ i: Int, _ j: Int) -> (SIMD3<Float>, SIMD3<Float>) {
            let a = Float(i) / Float(sides) * 2 * .pi, b = Float(j) / Float(round) * 2 * .pi
            let n = SIMD3(cos(a) * cos(b), sin(a) * cos(b), sin(b))
            return (SIMD3(cos(a) * big, sin(a) * big, 0) + n * small, n)
        }
        for i in 0..<sides { for j in 0..<round {
            for (x, y) in [(i, j), (i + 1, j), (i + 1, j + 1), (i, j), (i + 1, j + 1), (i, j + 1)] { let q = p(x, y); t.positions.append(q.0); t.normals.append(q.1) }
        } }
        return t
    }
}
