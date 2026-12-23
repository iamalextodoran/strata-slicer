import EngineKit
import Foundation
import simd

extension Mesh {
    /// The same shape with no edge longer than `edge` mm, and at most `most` triangles. Every edge is split the same way in both
    /// triangles that share it, so no cracks open. `parents` says which old triangle each new one is part of.
    func refined(edge: Float, most: Int) -> (mesh: Mesh, parents: [Int]) {
        var v = vertices, t = indices, parents = Array(0..<triangleCount)
        let limit = edge * edge
        func at(_ i: UInt32) -> SIMD3<Float> { let k = Int(i) * 3; return SIMD3(v[k], v[k + 1], v[k + 2]) }
        func key(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }
        for _ in 0..<16 {
            var middles: [UInt64: UInt32] = [:]
            for i in stride(from: 0, to: t.count, by: 3) {
                for (a, b) in [(t[i], t[i + 1]), (t[i + 1], t[i + 2]), (t[i + 2], t[i])] where simd_length_squared(at(a) - at(b)) > limit && middles[key(a, b)] == nil {
                    let m = (at(a) + at(b)) / 2
                    middles[key(a, b)] = UInt32(v.count / 3)
                    v += [m.x, m.y, m.z]
                }
            }
            // each split edge adds a triangle: stop before there are too many
            if middles.isEmpty || t.count / 3 + middles.count * 2 > most {
                if !middles.isEmpty { v.removeLast(middles.count * 3) }
                break
            }
            var next: [UInt32] = [], nextParents: [Int] = []
            next.reserveCapacity(t.count * 2)
            for i in stride(from: 0, to: t.count, by: 3) {
                // turned so the split edges come first: a-b, then b-c, then c-a
                var c = [t[i], t[i + 1], t[i + 2]]
                var m = [middles[key(c[0], c[1])], middles[key(c[1], c[2])], middles[key(c[2], c[0])]]
                let n = m.compactMap { $0 }.count
                for _ in 0..<3 {
                    let fits = n == 1 ? m[0] != nil : n == 2 ? m[0] != nil && m[1] != nil : true
                    if fits { break }
                    c = [c[1], c[2], c[0]]; m = [m[1], m[2], m[0]]
                }
                let (a, b, cc) = (c[0], c[1], c[2])
                let parts: [[UInt32]] = switch n {
                case 0: [[a, b, cc]]
                case 1: [[a, m[0]!, cc], [m[0]!, b, cc]]
                case 2: [[m[0]!, b, m[1]!], [a, m[0]!, m[1]!], [a, m[1]!, cc]]
                default: [[a, m[0]!, m[2]!], [m[0]!, b, m[1]!], [m[2]!, m[1]!, cc], [m[0]!, m[1]!, m[2]!]]
                }
                for p in parts { next += p; nextParents.append(parents[i / 3]) }
            }
            t = next; parents = nextParents
        }
        return (t.count == indices.count ? self : Mesh(vertices: v, indices: t), parents)
    }
}

/// Which way a side faces, on the bed.
public enum Facing: String, Sendable, CaseIterable {
    case up, down, left, right, front, back
    public var vector: SIMD3<Double> {
        switch self { case .up: [0, 0, 1]; case .down: [0, 0, -1]; case .left: [-1, 0, 0]; case .right: [1, 0, 0]; case .front: [0, -1, 0]; case .back: [0, 1, 0] }
    }
}

extension Workspace {
    /// Painting never makes a model bigger than this.
    static let mostPaintedTriangles = 1_500_000

    /// Paints part of a model to print with another head, as one step: what's between two heights on the bed, what faces one way,
    /// or both. Returns how many triangles changed. Painting with the model's own head takes the painting away there.
    @discardableResult
    public func paint(_ id: Int, head: Int, from: Double? = nil, to: Double? = nil, facing: Facing? = nil, within degrees: Double = 30) throws -> Int {
        guard var m = scene[id] else { throw Refusal("There's no model \(id).") }
        guard heads.indices.contains(head) else { throw Refusal("\(printer.name) has \(heads.count == 1 ? "one head" : "\(heads.count) heads"), not \(head + 1).") }
        guard from != nil || to != nil || facing != nil else { throw Refusal("Say where: between two heights, the sides facing one way, or both. To paint all of it, print it with that head.") }
        if let from, let to, !(to > from) { throw Refusal("The top must be above the bottom.") }
        guard (1...90).contains(degrees) else { throw Refusal("The angle must be 1 to 90°.") }
        // cut exactly at the heights, or a band would take whole sides with it
        m = m.cut(at: [from, to].compactMap { $0 })
        let cosine = cos(degrees * .pi / 180)
        var chosen = m.triangles(from: from ?? -.infinity, to: to ?? .infinity)
        if let facing { chosen = chosen.filter { simd_dot(m.normal(ofTriangle: $0), facing.vector) >= cosine } }
        guard !chosen.isEmpty else {
            throw Refusal(facing == nil ? "Nothing of \(m.name) is between those heights. It goes from \(short(m.bounds.min.z)) to \(short(m.bounds.max.z)) mm above the bed." : "No side of \(m.name) there faces \(facing!.rawValue).")
        }
        return try paint(m, triangles: chosen, head: head, title: "Paint \(m.name)")
    }

    /// Paints the flat face at a point on the bed, as one step. Returns how many triangles changed.
    @discardableResult
    public func paint(_ id: Int, head: Int, faceAt point: SIMD3<Double>) throws -> Int {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        guard heads.indices.contains(head) else { throw Refusal("\(printer.name) has \(heads.count == 1 ? "one head" : "\(heads.count) heads"), not \(head + 1).") }
        func words(_ p: SIMD3<Double>) -> String { "x \(short(p.x)) y \(short(p.y)) z \(short(p.z))" }
        guard let face = m.flatFace(at: point) else { throw Refusal("\(m.name) has no surface.") }
        let off = simd_distance(face.closest, point)
        guard off <= 0.5 else { throw Refusal("\(m.name) has no surface at \(words(point)). The closest is at \(words(face.closest)), \(short(off)) mm away.") }
        return try paint(m, triangles: face.triangles, head: head, title: "Paint \(m.name)")
    }

    /// Paints all of a model, as one step. It then simply prints with that head, so no other head has to be ready for it.
    @discardableResult
    public func paintAll(_ id: Int, head: Int) throws -> Int {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        guard heads.indices.contains(head) else { throw Refusal("\(printer.name) has \(heads.count == 1 ? "one head" : "\(heads.count) heads"), not \(head + 1).") }
        guard m.head != head || m.paint != nil else { return 0 }
        let all = heads
        step("Paint \(m.name)") { scene in
            scene.heads = all
            for i in scene.models.indices where scene.models[i].id == id { scene.models[i].head = head; scene.models[i].paint = nil }
        }
        return m.mesh.triangleCount
    }

    /// Paints these triangles of a model (as it is, or refined first), as one step. For the brush and for `paint`.
    @discardableResult
    func paint(_ m: Model, triangles: [Int], head: Int, title: String) throws -> Int {
        var m = m
        let value: UInt8 = head == m.head ? 0 : UInt8(head + 1)
        var paint = m.paint ?? Array(repeating: 0, count: m.mesh.triangleCount)
        var changed = 0
        for t in triangles where paint.indices.contains(t) && paint[t] != value { paint[t] = value; changed += 1 }
        guard changed > 0 else { return 0 }
        m.paint = paint.contains { $0 != 0 } ? paint : nil
        let all = heads, done = m
        step(title) { scene in
            scene.heads = all
            if let i = scene.models.firstIndex(where: { $0.id == done.id }) { scene.models[i] = done }
        }
        return changed
    }

    /// The model with small enough triangles, its painting kept. The same model if they already are.
    func refined(_ m: Model, detail: Double) -> Model {
        // the mesh is stretched on the bed: refine it finer by as much
        let stretch = max(simd_length(m.shape.columns.0), simd_length(m.shape.columns.1), simd_length(m.shape.columns.2), 1e-6)
        let (mesh, parents) = m.mesh.refined(edge: Float(detail / stretch), most: Self.mostPaintedTriangles)
        guard mesh !== m.mesh else { return m }
        var new = m.with(mesh: mesh, id: m.id, name: m.name, aligned: true)
        new.paint = m.paint.map { old in parents.map { old[$0] } }
        return new
    }

    // MARK: the brush

    /// Starts painting a model with the brush: one undo step, until `endDrag`. Makes its triangles small enough for a round brush first.
    public func beginStroke(on id: Int, head: Int, radius: Double) throws {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        guard heads.count > 1, heads.indices.contains(head) else { throw Refusal("Painting needs a printer with several heads.") }
        beginDrag("Paint \(m.name)")
        let fine = refined(m, detail: min(2, max(0.4, radius / 2)))
        if fine.mesh !== m.mesh { dragChange { s in if let i = s.models.firstIndex(where: { $0.id == id }) { s.models[i] = fine } } }
    }
    /// Paints every triangle whose middle is within `radius` mm of a point on the bed.
    public func stroke(on id: Int, at point: SIMD3<Double>, head: Int, radius: Double) {
        guard isDragging, let m = scene[id] else { return }
        let value: UInt8 = head == m.head ? 0 : UInt8(head + 1)
        // into the mesh's own millimeters, where a ball of `radius` fits in a box of `reach`
        let inverse = m.shape.inverse, center = m.mesh.bounds.center, local = inverse * (point - m.middle) + center
        let reach = radius * max(simd_length(inverse.columns.0), simd_length(inverse.columns.1), simd_length(inverse.columns.2)) * 1.8
        let v = m.mesh.vertices, ix = m.mesh.indices, r2 = radius * radius
        var paint = m.paint ?? Array(repeating: 0, count: m.mesh.triangleCount), changed = false
        for t in 0..<ix.count / 3 where paint[t] != value {
            let a = Int(ix[t * 3]) * 3, b = Int(ix[t * 3 + 1]) * 3, c = Int(ix[t * 3 + 2]) * 3
            let mid = SIMD3<Double>(Double(v[a] + v[b] + v[c]), Double(v[a + 1] + v[b + 1] + v[c + 1]), Double(v[a + 2] + v[b + 2] + v[c + 2])) / 3
            guard abs(mid.x - local.x) < reach, abs(mid.y - local.y) < reach, abs(mid.z - local.z) < reach else { continue }
            guard simd_length_squared(m.shape * (mid - center) + m.middle - point) <= r2 else { continue }
            paint[t] = value; changed = true
        }
        guard changed else { return }
        let done = paint.contains { $0 != 0 } ? paint : nil
        dragChange { s in if let i = s.models.firstIndex(where: { $0.id == id }) { s.models[i].paint = done } }
    }

    /// Takes the painting away.
    public func clearPaint(_ ids: [Int]? = nil) throws {
        let ids = ids ?? Array(scene.selection)
        guard !ids.isEmpty else { throw Refusal("Pick a model first.") }
        for id in ids where scene[id] == nil { throw Refusal("There's no model \(id).") }
        step("Clear Painting") { scene in
            for i in scene.models.indices where ids.contains(scene.models[i].id) { scene.models[i].paint = nil }
        }
    }
}
