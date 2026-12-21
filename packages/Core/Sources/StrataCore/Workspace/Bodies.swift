import EngineKit
import Foundation
import simd

/// Making one model of several, several of one, and swapping or simplifying a model's triangles. Each is one undo step.
extension Workspace {
    /// One model of several, where they are now. It takes the first one's name and settings, and everyone's support blockers and enforcers.
    @discardableResult
    public func merge(_ ids: [Int]) throws -> Int {
        let models = scene.models.filter { ids.contains($0.id) }
        guard models.count >= 2 else { throw Refusal("Merging needs at least two models.") }
        var vertices: [Float] = [], indices: [UInt32] = [], blockers: [Blocker] = [], enforcers: [Blocker] = []
        for m in models {
            let (v, ix) = m.placedTriangles(), base = UInt32(vertices.count / 3)
            vertices += v; indices += ix.map { $0 + base }
            blockers += m.blockers.map { Blocker(inModel: m.placement * $0.inModel) }
            enforcers += m.enforcers.map { Blocker(inModel: m.placement * $0.inModel) }
        }
        let mesh = Mesh(vertices: vertices, indices: indices), id = nextID
        nextID += 1
        step("Merge") { scene in
            // its triangles are already where they go on the bed
            var merged = Model(id: id, name: models[0].name, mesh: mesh)
            merged.move(by: mesh.bounds.min)
            merged.blockers = blockers.map { Blocker(inModel: merged.placement.inverse * $0.inModel) }
            merged.enforcers = enforcers.map { Blocker(inModel: merged.placement.inverse * $0.inModel) }
            merged.settings = models[0].settings
            // models that printed with other heads keep their colors, as painting
            merged.head = models[0].head
            if models.contains(where: { $0.head != merged.head || $0.paint != nil }) {
                var paint: [UInt8] = []
                let mine = UInt8(merged.head + 1)
                for m in models {
                    let own: UInt8 = m.head == merged.head ? 0 : UInt8(m.head + 1)
                    paint += (m.paint ?? Array(repeating: 0, count: m.mesh.triangleCount)).map { $0 == 0 ? own : $0 == mine ? 0 : $0 }
                }
                merged.paint = paint.contains { $0 != 0 } ? paint : nil
            }
            let at = scene.models.firstIndex { ids.contains($0.id) } ?? scene.models.count
            scene.models.removeAll { ids.contains($0.id) }
            scene.models.insert(merged, at: min(at, scene.models.count))
            scene.selection = [id]
        }
        return id
    }

    /// Each solid part that doesn't touch the others becomes its own model, where it was.
    @discardableResult
    public func split(_ id: Int) throws -> [Int] {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        let parts = Self.parts(of: m.mesh)
        guard parts.count > 1 else { throw Refusal("\(m.name) is one piece, so there's nothing to split.") }
        guard scene.models.count - 1 + parts.count <= Self.mostModels else { throw Refusal("That makes \(parts.count) models, and the bed holds \(Self.mostModels) at most.") }
        var ids: [Int] = []
        step("Split") { scene in
            var new: [Model] = []
            for (k, part) in parts.enumerated() {
                var p = m.with(mesh: part, id: nextID, name: "\(m.name) \(k + 1)", aligned: true)
                let b = p.bounds
                for kind in SupportBox.allCases {
                    p[keyPath: kind.boxes] = zip(m[keyPath: kind.boxes], m.bounds(kind))
                        .filter { _, bb in bb.min.x < b.max.x && bb.max.x > b.min.x && bb.min.y < b.max.y && bb.max.y > b.min.y && bb.min.z < b.max.z && bb.max.z > b.min.z }
                        .map { box, _ in Blocker(inModel: p.placement.inverse * m.placement * box.inModel) }
                }
                new.append(p); ids.append(nextID); nextID += 1
            }
            let at = scene.models.firstIndex { $0.id == id }!
            scene.models.replaceSubrange(at...at, with: new)
            scene.selection = Set(ids)
        }
        return ids
    }

    /// Other triangles for a model, like a newer version of the part. It keeps its turn, size, place and blockers.
    public func replace(_ id: Int, with mesh: Mesh, name: String) throws {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        guard mesh.triangleCount > 0, !mesh.bounds.isEmpty else { throw Refusal("\(name) has no triangles.") }
        step("Replace \(m.name)") { scene in
            let i = scene.models.firstIndex { $0.id == id }!
            scene.models[i] = m.with(mesh: mesh, id: id, name: name, aligned: false)
        }
    }

    /// Fewer triangles, keeping the shape as close as it can.
    public func simplify(_ id: Int, to triangles: Int) async throws {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        guard triangles >= 100 else { throw Refusal("Keep at least 100 triangles.") }
        guard triangles < m.mesh.triangleCount else { throw Refusal("\(m.name) has \(m.mesh.triangleCount) triangles already.") }
        let mesh = m.mesh
        let simpler = await Task.detached(priority: .userInitiated) { Simplify.mesh(mesh, to: triangles) }.value
        guard let now = scene[id], now.mesh === mesh else { throw Refusal("\(m.name) changed meanwhile, so it wasn't simplified.") }
        step("Simplify \(m.name)") { scene in
            let i = scene.models.firstIndex { $0.id == id }!
            scene.models[i] = now.with(mesh: simpler, id: id, name: now.name, aligned: true)
        }
    }

    /// The pieces of a mesh that share no corners.
    nonisolated static func parts(of mesh: Mesh) -> [Mesh] {
        let n = mesh.vertexCount, ix = mesh.indices
        var parent = Array(0..<n)
        func root(_ a: Int) -> Int { var a = a; while parent[a] != a { parent[a] = parent[parent[a]]; a = parent[a] }; return a }
        // corners in the same spot count as one, even if the file has them twice
        var same: [SIMD3<Float>: Int] = [:]
        mesh.vertices.withUnsafeBufferPointer { v in
            for i in 0..<n {
                let p = SIMD3(v[i * 3], v[i * 3 + 1], v[i * 3 + 2])
                if let o = same[p] { parent[root(i)] = root(o) } else { same[p] = i }
            }
        }
        for t in stride(from: 0, to: ix.count, by: 3) {
            let a = root(Int(ix[t])), b = root(Int(ix[t + 1])), c = root(Int(ix[t + 2]))
            parent[b] = a; parent[root(c)] = root(a)
        }
        var group: [Int: Int] = [:], triangles: [[Int]] = []
        for t in 0..<ix.count / 3 {
            let r = root(Int(ix[t * 3]))
            let g = group[r] ?? { let g = triangles.count; group[r] = g; triangles.append([]); return g }()
            triangles[g].append(t)
        }
        guard triangles.count > 1 else { return [mesh] }
        return triangles.map { list in
            var map: [UInt32: UInt32] = [:], vertices: [Float] = [], indices: [UInt32] = []
            vertices.reserveCapacity(list.count * 3); indices.reserveCapacity(list.count * 3)
            for t in list { for k in 0..<3 {
                let old = ix[t * 3 + k]
                if let new = map[old] { indices.append(new); continue }
                let new = UInt32(vertices.count / 3)
                map[old] = new; indices.append(new)
                vertices += mesh.vertices[Int(old) * 3..<Int(old) * 3 + 3]
            } }
            return Mesh(vertices: vertices, indices: indices)
        }
    }
}
