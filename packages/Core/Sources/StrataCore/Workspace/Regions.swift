import EngineKit
import Foundation
import simd

/// Closer than this, in mm, counts as the same height or the same plane. Finer than any printer, coarser than rounding.
private let hair = 1e-3

extension Mesh {
    /// The same shape, with its triangles cut exactly where these heights cross them, so each one is on one side. `height` turns a
    /// corner into its height on the bed: x, y and z times the first three, plus the last. Triangles that share an edge share its
    /// new corner, so no cracks open. `parents` says which old triangle each new one is part of.
    func cut(height: SIMD4<Double>, at levels: [Double]) -> (mesh: Mesh, parents: [Int]) {
        var v = vertices, t = indices, parents = Array(0..<triangleCount)
        func at(_ i: UInt32) -> SIMD3<Double> { let k = Int(i) * 3; return SIMD3(Double(v[k]), Double(v[k + 1]), Double(v[k + 2])) }
        for level in levels {
            let above = (0..<UInt32(v.count / 3)).map { i -> Double in
                let d = simd_dot(height, SIMD4(at(i), 1)) - level
                return abs(d) < hair ? 0 : d
            }
            var middles: [UInt64: UInt32] = [:], next: [UInt32] = [], nextParents: [Int] = []
            func middle(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                if let m = middles[key] { return m }
                // always from the lower end, so files that have a corner twice get the new one in the same spot twice
                let (low, high) = above[Int(a)] < 0 ? (a, b) : (b, a), p = at(low), q = at(high)
                let x = p + (q - p) * (above[Int(low)] / (above[Int(low)] - above[Int(high)])), m = UInt32(v.count / 3)
                v += [Float(x.x), Float(x.y), Float(x.z)]
                middles[key] = m
                return m
            }
            for i in stride(from: 0, to: t.count, by: 3) {
                var c = [t[i], t[i + 1], t[i + 2]]
                func side(_ k: Int) -> Int { let d = above[Int(c[k])]; return d > 0 ? 1 : d < 0 ? -1 : 0 }
                let sides = [side(0), side(1), side(2)]
                func put(_ p: UInt32...) { next += p; nextParents.append(parents[i / 3]) }
                guard sides.contains(1), sides.contains(-1) else { put(c[0], c[1], c[2]); continue }
                // turned so the first corner is on the height, or alone on its side
                let first = sides.firstIndex(of: 0) ?? (0..<3).first { k in sides.filter { $0 == sides[k] }.count == 1 }!
                c = [c[first], c[(first + 1) % 3], c[(first + 2) % 3]]
                if sides[first] == 0 {
                    let m = middle(c[1], c[2])
                    put(c[0], c[1], m); put(c[0], m, c[2])
                } else {
                    let m = middle(c[0], c[1]), n = middle(c[2], c[0])
                    put(c[0], m, n); put(m, c[1], c[2]); put(m, c[2], n)
                }
            }
            t = next; parents = nextParents
        }
        return (t.count == indices.count ? self : Mesh(vertices: v, indices: t), parents)
    }
}

extension Model {
    /// What turns a corner of the mesh into its height on the bed.
    private var heightRow: SIMD4<Double> { let r = placement.rows; return SIMD4(r[8], r[9], r[10], r[11]) }

    /// The corners of each triangle on the bed, facing out.
    private func onBed(_ t: Int) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let p = placement
        func corner(_ k: Int) -> SIMD3<Double> { let i = Int(mesh.indices[t * 3 + k]) * 3; return p.apply(SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))) }
        return isMirrored ? (corner(0), corner(2), corner(1)) : (corner(0), corner(1), corner(2))
    }

    /// The same model with its triangles cut where these heights on the bed cross it, its painting kept.
    func cut(at heights: [Double]) -> Model {
        let (new, parents) = mesh.cut(height: heightRow, at: heights)
        guard new !== mesh else { return self }
        var m = with(mesh: new, id: id, name: name, aligned: true)
        m.paint = paint.map { old in parents.map { old[$0] } }
        return m
    }

    /// The triangles between two heights. `cut` first, or those that cross an end count by their middle. A flat side exactly at an
    /// end belongs to the solid it closes: a top at the upper end is in, one at the lower end isn't. For undersides it's the other way.
    func triangles(from: Double, to: Double) -> [Int] {
        (0..<mesh.triangleCount).filter { t in
            let (a, b, c) = onBed(t), low = min(a.z, b.z, c.z), high = max(a.z, b.z, c.z)
            for (end, isUpper) in [(from, false), (to, true)] where low > end - hair && high < end + hair {
                let up = simd_cross(b - a, c - a).z
                return isUpper ? up > 0 : up < 0
            }
            let middle = (a.z + b.z + c.z) / 3
            return middle > from && middle < to
        }
    }

    /// The flat face at a point on the bed: every triangle in the same plane that's connected to the one there. Where faces meet, the
    /// one that faces up the most. Also the closest point on the model, which says how far off the point was.
    func flatFace(at point: SIMD3<Double>) -> (triangles: [Int], closest: SIMD3<Double>)? {
        var best: (t: Int, distance: Double, closest: SIMD3<Double>, normal: SIMD3<Double>)?
        for t in 0..<mesh.triangleCount {
            let (a, b, c) = onBed(t), n = simd_cross(b - a, c - a), l = simd_length(n)
            guard l > 1e-9 else { continue }
            let q = Self.closest(to: point, a, b, c), d = simd_distance(q, point)
            if let now = best, d > now.distance + hair || (d > now.distance - hair && n.z / l <= now.normal.z) { continue }
            best = (t, d, q, n / l)
        }
        guard let best else { return nil }
        let depth = simd_dot(best.normal, best.closest)
        let inPlane = (0..<mesh.triangleCount).filter { t in
            let (a, b, c) = onBed(t), n = simd_cross(b - a, c - a), l = simd_length(n)
            guard [a, b, c].allSatisfy({ abs(simd_dot(best.normal, $0) - depth) < 0.02 }) else { return false }
            return l < 1e-9 || simd_dot(n, best.normal) > l * cos(.pi / 180)
        }
        // connected by a whole edge; corners in the same spot count as one, even if the file has them twice
        var spots: [SIMD3<Float>: Int] = [:], edges: [SIMD2<Int>: [Int]] = [:]
        func edgesOf(_ t: Int) -> [SIMD2<Int>] {
            let c = (0..<3).map { k -> Int in
                let i = Int(mesh.indices[t * 3 + k]) * 3, p = SIMD3(mesh.vertices[i], mesh.vertices[i + 1], mesh.vertices[i + 2])
                if let s = spots[p] { return s }
                spots[p] = spots.count
                return spots.count - 1
            }
            return [(c[0], c[1]), (c[1], c[2]), (c[2], c[0])].map { SIMD2(min($0, $1), max($0, $1)) }
        }
        for t in inPlane { for e in edgesOf(t) { edges[e, default: []].append(t) } }
        var found: Set<Int> = [best.t], next = [best.t]
        while let t = next.popLast() { for e in edgesOf(t) { for o in edges[e] ?? [] where found.insert(o).inserted { next.append(o) } } }
        return (found.sorted(), best.closest)
    }

    private static func closest(to p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let n = simd_cross(b - a, c - a), q = p - n * (simd_dot(p - a, n) / simd_length_squared(n))
        if [(a, b), (b, c), (c, a)].allSatisfy({ simd_dot(simd_cross($1 - $0, q - $0), n) >= 0 }) { return q }
        return [(a, b), (b, c), (c, a)].map { s, e -> SIMD3<Double> in
            let d = e - s, l = simd_length_squared(d)
            return l > 0 ? s + d * min(1, max(0, simd_dot(p - s, d) / l)) : s
        }.min { simd_distance_squared($0, p) < simd_distance_squared($1, p) }!
    }

    /// Where each head's painting starts and ends, in mm above the bed. Heads count from 1, like the painting does.
    var paintedHeights: [(head: Int, from: Double, to: Double)] {
        guard let paint else { return [] }
        var found: [UInt8: (Double, Double)] = [:]
        for (t, h) in paint.enumerated() where h != 0 {
            let (a, b, c) = onBed(t), old = found[h] ?? (.infinity, -.infinity)
            found[h] = (min(old.0, a.z, b.z, c.z), max(old.1, a.z, b.z, c.z))
        }
        return found.sorted { $0.key < $1.key }.map { (Int($0.key), $0.value.0, $0.value.1) }
    }

    /// Several parts as one model's painting. Each part prints with its own head, except where it's painted. nil if all of it is `head`.
    static func joinedPaint(head: Int, _ parts: [(head: Int, paint: [UInt8]?, triangles: Int)]) -> [UInt8]? {
        guard parts.contains(where: { $0.head != head || $0.paint != nil }) else { return nil }
        var paint: [UInt8] = []
        let mine = UInt8(head + 1)
        for p in parts {
            let own: UInt8 = p.head == head ? 0 : UInt8(p.head + 1)
            paint += (p.paint ?? Array(repeating: 0, count: p.triangles)).map { $0 == 0 ? own : $0 == mine ? 0 : $0 }
        }
        return paint.contains { $0 != 0 } ? paint : nil
    }
}
