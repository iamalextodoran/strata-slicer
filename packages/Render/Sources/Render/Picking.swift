import EngineKit
import Foundation
import simd

public struct Hit: Sendable { public var triangle: Int; public var distance: Double }

/// The first triangle a ray meets. Goes through all of them, on all cores: 1 million takes a few milliseconds.
public func pick(_ mesh: Mesh, _ placement: Placement, _ ray: Ray) -> Hit? {
    // turn the ray around instead of every corner
    let r = placement.rows
    let m = simd_double4x4(rows: [SIMD4(r[0], r[1], r[2], r[3]), SIMD4(r[4], r[5], r[6], r[7]), SIMD4(r[8], r[9], r[10], r[11]), SIMD4(0, 0, 0, 1)])
    guard abs(m.determinant) > 1e-18 else { return nil }
    let inverse = m.inverse, o4 = inverse * SIMD4(ray.origin, 1), d4 = inverse * SIMD4(ray.direction, 0)
    let o = SIMD3(o4.x, o4.y, o4.z), d = SIMD3(d4.x, d4.y, d4.z)

    let a = (mesh.bounds.min - 1e-6 - o) / d, b = (mesh.bounds.max + 1e-6 - o) / d
    guard simd_reduce_max(simd_min(a, b)) <= simd_reduce_min(simd_max(a, b)) else { return nil }

    let count = mesh.triangleCount, parts = count > 50_000 ? 16 : 1
    var best = [Hit](repeating: Hit(triangle: -1, distance: .infinity), count: parts)
    mesh.vertices.withUnsafeBufferPointer { v in mesh.indices.withUnsafeBufferPointer { ix in best.withUnsafeMutableBufferPointer { best in
        nonisolated(unsafe) let v = v, ix = ix, best = best
        DispatchQueue.concurrentPerform(iterations: parts) { p in
            var near = Hit(triangle: -1, distance: .infinity)
            func corner(_ k: Int) -> SIMD3<Double> { let i = Int(ix[k]) * 3; return SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) }
            for t in count * p / parts..<count * (p + 1) / parts {
                let a = corner(t * 3), e1 = corner(t * 3 + 1) - a, e2 = corner(t * 3 + 2) - a
                let q = cross(d, e2), det = dot(e1, q)
                if abs(det) < 1e-18 { continue }
                let s = o - a, u = dot(s, q) / det
                if u < 0 || u > 1 { continue }
                let w = cross(s, e1), f = dot(d, w) / det
                if f < 0 || u + f > 1 { continue }
                let z = dot(e2, w) / det
                if z > 0 && z < near.distance { near = Hit(triangle: t, distance: z) }
            }
            best[p] = near
        }
    } } }
    return best.min { $0.distance < $1.distance }.flatMap { $0.triangle >= 0 ? $0 : nil }
}


/// How far along a ray it meets a placed 1 mm cube around 0, if it does.
public func pickBox(_ placement: Placement, _ ray: Ray) -> Double? {
    let r = placement.rows
    let m = simd_double4x4(rows: [SIMD4(r[0], r[1], r[2], r[3]), SIMD4(r[4], r[5], r[6], r[7]), SIMD4(r[8], r[9], r[10], r[11]), SIMD4(0, 0, 0, 1)])
    guard abs(m.determinant) > 1e-18 else { return nil }
    let inverse = m.inverse, o4 = inverse * SIMD4(ray.origin, 1), d4 = inverse * SIMD4(ray.direction, 0)
    let o = SIMD3(o4.x, o4.y, o4.z), d = SIMD3(d4.x, d4.y, d4.z)
    let a = (SIMD3(repeating: -0.5) - o) / d, b = (SIMD3(repeating: 0.5) - o) / d
    let near = simd_reduce_max(simd_min(a, b)), far = simd_reduce_min(simd_max(a, b))
    // the same parameter on both sides, since the direction was turned with the ray
    guard near <= far, far > 0 else { return nil }
    return max(near, 0)
}
