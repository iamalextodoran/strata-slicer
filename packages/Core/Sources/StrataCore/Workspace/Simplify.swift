import EngineKit
import Foundation
import simd

/// Fewer triangles for nearly the same shape. Quadric edge collapse in rounds, after Sven Forstmann's Fast-Quadric-Mesh-Simplification
/// (MIT): each round joins the corners of edges whose error is under a limit that grows, so flat parts go first and edges and fine
/// detail last. Never flips a triangle over.
enum Simplify {
    static func mesh(_ mesh: Mesh, to target: Int) -> Mesh {
        var s = State(mesh)
        s.run(target: target)
        return s.result()
    }

    /// The error of moving a point off a set of planes: a symmetric 4×4 matrix, 10 numbers.
    struct Quadric {
        var m: (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        init() {}
        init(plane a: Double, _ b: Double, _ c: Double, _ d: Double) { m = (a * a, a * b, a * c, a * d, b * b, b * c, b * d, c * c, c * d, d * d) }
        static func + (x: Quadric, y: Quadric) -> Quadric {
            var q = Quadric(), a = x.m, b = y.m
            q.m = (a.0 + b.0, a.1 + b.1, a.2 + b.2, a.3 + b.3, a.4 + b.4, a.5 + b.5, a.6 + b.6, a.7 + b.7, a.8 + b.8, a.9 + b.9)
            return q
        }
        subscript(i: Int) -> Double {
            switch i { case 0: m.0; case 1: m.1; case 2: m.2; case 3: m.3; case 4: m.4; case 5: m.5; case 6: m.6; case 7: m.7; case 8: m.8; default: m.9 }
        }
        func det(_ a11: Int, _ a12: Int, _ a13: Int, _ a21: Int, _ a22: Int, _ a23: Int, _ a31: Int, _ a32: Int, _ a33: Int) -> Double {
            self[a11] * self[a22] * self[a33] + self[a13] * self[a21] * self[a32] + self[a12] * self[a23] * self[a31]
                - self[a13] * self[a22] * self[a31] - self[a11] * self[a23] * self[a32] - self[a12] * self[a21] * self[a33]
        }
        func error(_ p: SIMD3<Double>) -> Double {
            let x = p.x, y = p.y, z = p.z
            return m.0 * x * x + 2 * m.1 * x * y + 2 * m.2 * x * z + 2 * m.3 * x + m.4 * y * y + 2 * m.5 * y * z + 2 * m.6 * y + m.7 * z * z + 2 * m.8 * z + m.9
        }
    }

    struct State {
        // triangles
        var corners: [Int32] = []          // 3 each
        var errors: [Double] = []          // 4 each: the three edges, then the smallest
        var gone: [Bool] = [], dirty: [Bool] = []
        var normals: [SIMD3<Double>] = []
        // corners
        var points: [SIMD3<Double>] = []
        var quadrics: [Quadric] = []
        var first: [Int32] = [], count: [Int32] = []
        var border: [Bool] = []
        /// Which triangles use each corner: triangle × 3 + which of its corners.
        var refs: [Int32] = []

        init(_ mesh: Mesh) {
            // corners in the same spot are one, or edges between them would look like borders
            var same: [SIMD3<Float>: Int32] = [:], map = [Int32](repeating: 0, count: mesh.vertexCount)
            mesh.vertices.withUnsafeBufferPointer { v in
                for i in 0..<mesh.vertexCount {
                    let p = SIMD3(v[i * 3], v[i * 3 + 1], v[i * 3 + 2])
                    if let k = same[p] { map[i] = k } else { map[i] = Int32(points.count); same[p] = map[i]; points.append(SIMD3<Double>(p)) }
                }
            }
            corners.reserveCapacity(mesh.indices.count)
            for t in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = map[Int(mesh.indices[t])], b = map[Int(mesh.indices[t + 1])], c = map[Int(mesh.indices[t + 2])]
                if a != b && b != c && a != c { corners += [a, b, c] }
            }
            let n = corners.count / 3
            errors = [Double](repeating: 0, count: n * 4); gone = [Bool](repeating: false, count: n); dirty = gone
            normals = [SIMD3<Double>](repeating: .zero, count: n)
            quadrics = [Quadric](repeating: Quadric(), count: points.count)
            first = [Int32](repeating: 0, count: points.count); count = first; border = [Bool](repeating: false, count: points.count)
        }

        var triangleCount: Int { corners.count / 3 }

        mutating func run(target: Int) {
            var removed = 0
            let total = triangleCount
            var near0: [Bool] = [], near1: [Bool] = []
            for round in 0..<100 {
                if total - removed <= target { break }
                if round % 5 == 0 { update(round) }
                for t in 0..<triangleCount { dirty[t] = false }
                // grows each round, so the cheapest collapses happen first
                let limit = 0.000000001 * pow(Double(round + 3), 7)
                for t in 0..<triangleCount {
                    if errors[t * 4 + 3] > limit || gone[t] || dirty[t] { continue }
                    for j in 0..<3 where errors[t * 4 + j] < limit {
                        let i0 = Int(corners[t * 3 + j]), i1 = Int(corners[t * 3 + (j + 1) % 3])
                        if border[i0] != border[i1] { continue }
                        let (_, p) = cost(i0, i1)
                        near0 = [Bool](repeating: false, count: Int(count[i0])); near1 = [Bool](repeating: false, count: Int(count[i1]))
                        if flips(p, i0, i1, &near0) || flips(p, i1, i0, &near1) { continue }
                        points[i0] = p
                        quadrics[i0] = quadrics[i1] + quadrics[i0]
                        let start = refs.count
                        retarget(i0, from: i0, near0, &removed)
                        retarget(i0, from: i1, near1, &removed)
                        let n = refs.count - start
                        if n <= Int(count[i0]) {
                            // fits where its old list was
                            for k in 0..<n { refs[Int(first[i0]) + k] = refs[start + k] }
                            refs.removeLast(n)
                        } else {
                            first[i0] = Int32(start)
                        }
                        count[i0] = Int32(n)
                        break
                    }
                    if total - removed <= target { break }
                }
            }
            compact()
        }

        /// How much error joining two corners makes, and where the joined corner goes.
        func cost(_ a: Int, _ b: Int) -> (Double, SIMD3<Double>) {
            let q = quadrics[a] + quadrics[b], edge = border[a] && border[b]
            let det = q.det(0, 1, 2, 1, 4, 5, 2, 5, 7)
            if det != 0 && !edge {
                let p = SIMD3(-1 / det * q.det(1, 2, 3, 4, 5, 6, 5, 7, 8), 1 / det * q.det(0, 2, 3, 1, 5, 6, 2, 7, 8), -1 / det * q.det(0, 1, 3, 1, 4, 6, 2, 5, 8))
                return (q.error(p), p)
            }
            let p1 = points[a], p2 = points[b], p3 = (p1 + p2) / 2
            let e1 = q.error(p1), e2 = q.error(p2), e3 = q.error(p3), e = min(e1, e2, e3)
            return (e, e == e1 ? p1 : e == e2 ? p2 : p3)
        }

        /// Whether moving corner `a` to `p` would turn a triangle around it over. Marks the triangles that would vanish.
        func flips(_ p: SIMD3<Double>, _ a: Int, _ b: Int, _ vanish: inout [Bool]) -> Bool {
            for k in 0..<Int(count[a]) {
                let r = Int(refs[Int(first[a]) + k]), t = r / 3, s = r % 3
                if gone[t] { continue }
                let id1 = Int(corners[t * 3 + (s + 1) % 3]), id2 = Int(corners[t * 3 + (s + 2) % 3])
                if id1 == b || id2 == b { vanish[k] = true; continue }
                let d1 = simd_normalize(points[id1] - p), d2 = simd_normalize(points[id2] - p)
                if abs(simd_dot(d1, d2)) > 0.999 { return true }
                let n = simd_normalize(simd_cross(d1, d2))
                vanish[k] = false
                if simd_dot(n, normals[t]) < 0.2 { return true }
            }
            return false
        }

        /// Points the triangles of corner `from` at corner `to`, and drops the ones that vanished.
        mutating func retarget(_ to: Int, from: Int, _ vanish: [Bool], _ removed: inout Int) {
            for k in 0..<Int(count[from]) {
                let r = Int(refs[Int(first[from]) + k]), t = r / 3, s = r % 3
                if gone[t] { continue }
                if vanish[k] { gone[t] = true; removed += 1; continue }
                corners[t * 3 + s] = Int32(to)
                dirty[t] = true
                for j in 0..<3 { errors[t * 4 + j] = cost(Int(corners[t * 3 + j]), Int(corners[t * 3 + (j + 1) % 3])).0 }
                errors[t * 4 + 3] = min(errors[t * 4], errors[t * 4 + 1], errors[t * 4 + 2])
                refs.append(Int32(r))
            }
        }

        /// Drops vanished triangles and lists again which triangles use each corner. The first time, also measures everything.
        mutating func update(_ round: Int) {
            if round > 0 {
                var keep = 0
                for t in 0..<triangleCount where !gone[t] {
                    for k in 0..<3 { corners[keep * 3 + k] = corners[t * 3 + k] }
                    for k in 0..<4 { errors[keep * 4 + k] = errors[t * 4 + k] }
                    normals[keep] = normals[t]; keep += 1
                }
                corners.removeLast(corners.count - keep * 3); errors.removeLast(errors.count - keep * 4); normals.removeLast(normals.count - keep)
                gone = [Bool](repeating: false, count: keep); dirty = gone
            }
            for i in points.indices { first[i] = 0; count[i] = 0 }
            for c in corners { count[Int(c)] += 1 }
            var start: Int32 = 0
            for i in points.indices { first[i] = start; start += count[i]; count[i] = 0 }
            refs = [Int32](repeating: 0, count: corners.count)
            for t in 0..<triangleCount { for j in 0..<3 {
                let v = Int(corners[t * 3 + j])
                refs[Int(first[v] + count[v])] = Int32(t * 3 + j); count[v] += 1
            } }
            guard round == 0 else { return }

            // a border edge belongs to one triangle only
            var seen: [Int: Int32] = [:]
            for i in points.indices {
                seen.removeAll(keepingCapacity: true)
                for k in 0..<Int(count[i]) {
                    let t = Int(refs[Int(first[i]) + k]) / 3
                    for j in 0..<3 { let v = Int(corners[t * 3 + j]); if v != i { seen[v, default: 0] += 1 } }
                }
                for (v, n) in seen where n == 1 { border[i] = true; border[v] = true }
            }
            for t in 0..<triangleCount {
                let p0 = points[Int(corners[t * 3])], p1 = points[Int(corners[t * 3 + 1])], p2 = points[Int(corners[t * 3 + 2])]
                let c = simd_cross(p1 - p0, p2 - p0), l = simd_length(c), n = l > 0 ? c / l : SIMD3(0, 0, 1)
                normals[t] = n
                let q = Quadric(plane: n.x, n.y, n.z, -simd_dot(n, p0))
                for j in 0..<3 { quadrics[Int(corners[t * 3 + j])] = quadrics[Int(corners[t * 3 + j])] + q }
            }
            for t in 0..<triangleCount {
                for j in 0..<3 { errors[t * 4 + j] = cost(Int(corners[t * 3 + j]), Int(corners[t * 3 + (j + 1) % 3])).0 }
                errors[t * 4 + 3] = min(errors[t * 4], errors[t * 4 + 1], errors[t * 4 + 2])
            }
        }

        mutating func compact() {
            var keep: [Int32] = []
            keep.reserveCapacity(corners.count)
            for t in 0..<triangleCount where !gone[t] { keep += corners[t * 3..<t * 3 + 3] }
            corners = keep
        }

        func result() -> Mesh {
            var map = [Int32](repeating: -1, count: points.count), vertices: [Float] = [], indices: [UInt32] = []
            indices.reserveCapacity(corners.count)
            for c in corners {
                if map[Int(c)] < 0 { map[Int(c)] = Int32(vertices.count / 3); let p = points[Int(c)]; vertices += [Float(p.x), Float(p.y), Float(p.z)] }
                indices.append(UInt32(map[Int(c)]))
            }
            return Mesh(vertices: vertices, indices: indices)
        }
    }
}
