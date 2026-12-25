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

/// What painting puts on a model.
public enum Brush: Sendable, Equatable {
    case head(Int), seam(Mark), supports(Mark)
    /// `clear` takes the painting away.
    public enum Mark: UInt8, Sendable, CaseIterable { case clear, here, avoid }

    var marks: WritableKeyPath<Model, [UInt8]?> { switch self { case .head: \.paint; case .seam: \.seam; case .supports: \.supportPaint } }
    /// Painting with the model's own head takes the painting away there.
    func value(on m: Model) -> UInt8 { switch self { case .head(let h): h == m.head ? 0 : UInt8(h + 1); case .seam(let k), .supports(let k): k.rawValue } }
    func title(_ name: String) -> String { switch self { case .head: "Paint \(name)"; case .seam: "Paint the Seam"; case .supports: "Paint Supports" } }
}

extension Workspace {
    /// Painting never makes a model bigger than this.
    static let mostPaintedTriangles = 1_500_000

    private func check(_ brush: Brush) throws {
        guard case .head(let head) = brush else { return }
        guard heads.indices.contains(head) else { throw Refusal("\(printer.name) has \(heads.count == 1 ? "one head" : "\(heads.count) heads"), not \(head + 1).") }
    }

    /// Paints part of a model, as one step: what's between two heights on the bed, what faces one way, the flat face at a point, what's
    /// within half a `width` of a line, or where several of those agree. Returns how many triangles changed.
    @discardableResult
    public func paint(_ id: Int, with brush: Brush, from: Double? = nil, to: Double? = nil, facing: Facing? = nil, within degrees: Double = 30,
                      faceAt point: SIMD3<Double>? = nil, along line: [SIMD3<Double>]? = nil, width: Double = 4) throws -> Int {
        guard var m = scene[id] else { throw Refusal("There's no model \(id).") }
        try check(brush)
        guard from != nil || to != nil || facing != nil || point != nil || line != nil else { throw Refusal("Say where: between two heights, the sides facing one way, a flat face, or along a line. To paint all of it, say all.") }
        if let from, let to, !(to > from) { throw Refusal("The top must be above the bottom.") }
        guard (1...90).contains(degrees) else { throw Refusal("The angle must be 1 to 90°.") }
        guard (0.4...100).contains(width) else { throw Refusal("The line must be 0.4 to 100 mm wide.") }
        guard line == nil || point == nil else { throw Refusal("Paint a flat face or along a line, not both.") }
        func words(_ p: SIMD3<Double>) -> String { "x \(short(p.x)) y \(short(p.y)) z \(short(p.z))" }
        if let p = m.firstOff(point.map { [$0] } ?? line ?? [], by: line == nil ? 0.5 : max(0.5, width / 2)) {
            guard let c = m.closest(to: p) else { throw Refusal("\(m.name) has no surface.") }
            throw Refusal("\(m.name) has no surface at \(words(p)). The closest is at \(words(c)), \(short(simd_distance(c, p))) mm away.")
        }
        // cut exactly at the heights, or a band would take whole sides with it
        m = m.cut(at: [from, to].compactMap { $0 })
        if line != nil { m = refined(m, detail: min(2, max(0.4, width / 4))) }
        let cosine = cos(degrees * .pi / 180)
        var chosen = from == nil && to == nil ? Array(0..<m.mesh.triangleCount) : m.triangles(from: from ?? -.infinity, to: to ?? .infinity)
        guard !chosen.isEmpty else { throw Refusal("Nothing of \(m.name) is between those heights. It goes from \(short(m.bounds.min.z)) to \(short(m.bounds.max.z)) mm above the bed.") }
        if let point, let face = m.flatFace(at: point) { let on = Set(face.triangles); chosen = chosen.filter(on.contains) }
        if let line { chosen = chosen.filter(m.near(line, width / 2)) }
        if let facing {
            let before = chosen.count
            chosen = chosen.filter { simd_dot(m.normal(ofTriangle: $0), facing.vector) >= cosine }
            if chosen.isEmpty, before > 0 { throw Refusal("No side of \(m.name) there faces \(facing.rawValue).") }
        }
        guard !chosen.isEmpty else { throw Refusal("Nothing of \(m.name) is in all of those places at once.") }
        return try paint(m, triangles: chosen, with: brush)
    }

    /// Paints all of a model, as one step. With a head, it then simply prints with that one, so no other has to be ready for it.
    @discardableResult
    public func paintAll(_ id: Int, with brush: Brush) throws -> Int {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        try check(brush)
        guard case .head(let head) = brush else { return try paint(m, triangles: Array(0..<m.mesh.triangleCount), with: brush) }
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
    func paint(_ m: Model, triangles: [Int], with brush: Brush) throws -> Int {
        var m = m
        let value = brush.value(on: m)
        var paint = m[keyPath: brush.marks] ?? Array(repeating: 0, count: m.mesh.triangleCount)
        var changed = 0
        for t in triangles where paint.indices.contains(t) && paint[t] != value { paint[t] = value; changed += 1 }
        guard changed > 0 else { return 0 }
        m[keyPath: brush.marks] = paint.contains { $0 != 0 } ? paint : nil
        let all: [Head]? = if case .head = brush { heads } else { nil }, done = m
        step(brush.title(m.name)) { scene in
            if let all { scene.heads = all }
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
        new.keepPaint(of: m, parents: parents)
        return new
    }

    // MARK: the brush

    /// Starts painting a model with the brush: one undo step, until `endDrag`. Makes its triangles small enough for a round brush first.
    public func beginStroke(on id: Int, with brush: Brush, radius: Double) throws {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        if case .head = brush, heads.count < 2 { throw Refusal("Painting colors needs a printer with several heads.") }
        try check(brush)
        beginDrag(brush.title(m.name))
        let fine = refined(m, detail: min(2, max(0.4, radius / 2)))
        if fine.mesh !== m.mesh { dragChange { s in if let i = s.models.firstIndex(where: { $0.id == id }) { s.models[i] = fine } } }
    }
    /// Paints every triangle whose middle is within `radius` mm of a point on the bed.
    public func stroke(on id: Int, at point: SIMD3<Double>, with brush: Brush, radius: Double) {
        guard isDragging, let m = scene[id] else { return }
        let value = brush.value(on: m), marks = brush.marks
        // into the mesh's own millimeters, where a ball of `radius` fits in a box of `reach`
        let inverse = m.shape.inverse, center = m.mesh.bounds.center, local = inverse * (point - m.middle) + center
        let reach = radius * max(simd_length(inverse.columns.0), simd_length(inverse.columns.1), simd_length(inverse.columns.2)) * 1.8
        let v = m.mesh.vertices, ix = m.mesh.indices, r2 = radius * radius
        var paint = m[keyPath: marks] ?? Array(repeating: 0, count: m.mesh.triangleCount), changed = false
        for t in 0..<ix.count / 3 where paint[t] != value {
            let a = Int(ix[t * 3]) * 3, b = Int(ix[t * 3 + 1]) * 3, c = Int(ix[t * 3 + 2]) * 3
            let mid = SIMD3<Double>(Double(v[a] + v[b] + v[c]), Double(v[a + 1] + v[b + 1] + v[c + 1]), Double(v[a + 2] + v[b + 2] + v[c + 2])) / 3
            guard abs(mid.x - local.x) < reach, abs(mid.y - local.y) < reach, abs(mid.z - local.z) < reach else { continue }
            guard simd_length_squared(m.shape * (mid - center) + m.middle - point) <= r2 else { continue }
            paint[t] = value; changed = true
        }
        guard changed else { return }
        let done = paint.contains { $0 != 0 } ? paint : nil
        dragChange { s in if let i = s.models.firstIndex(where: { $0.id == id }) { s.models[i][keyPath: marks] = done } }
    }

    public func isPainted(_ id: Int, by brush: Brush) -> Bool { scene[id]?[keyPath: brush.marks] != nil }
    /// Takes the painting away.
    public func clearPaint(_ ids: [Int]? = nil, of brush: Brush = .head(0)) throws {
        let ids = ids ?? Array(scene.selection)
        guard !ids.isEmpty else { throw Refusal("Pick a model first.") }
        for id in ids where scene[id] == nil { throw Refusal("There's no model \(id).") }
        step("Clear Painting") { scene in
            for i in scene.models.indices where ids.contains(scene.models[i].id) { scene.models[i][keyPath: brush.marks] = nil }
        }
    }
}

/// With a head, as it was before there were other kinds.
extension Workspace {
    @discardableResult public func paint(_ id: Int, head: Int, from: Double? = nil, to: Double? = nil, facing: Facing? = nil, within degrees: Double = 30) throws -> Int {
        try paint(id, with: .head(head), from: from, to: to, facing: facing, within: degrees)
    }
    @discardableResult public func paint(_ id: Int, head: Int, faceAt point: SIMD3<Double>) throws -> Int { try paint(id, with: .head(head), faceAt: point) }
    @discardableResult public func paintAll(_ id: Int, head: Int) throws -> Int { try paintAll(id, with: .head(head)) }
}
