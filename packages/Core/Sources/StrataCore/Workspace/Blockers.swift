import EngineKit
import Foundation
import simd

/// A box on a model in which supports don't grow, or, as an enforcer, do.
public struct Blocker: Sendable, Equatable, Codable {
    /// Takes a 1 mm cube around 0 to where the box is among the model's own triangles, so it sticks to the model.
    public var inModel: Placement

    /// The same cube for every blocker, so the engine and the 3D view load it once.
    public static let cube: Mesh = {
        let b = Mesh.box(1, 1, 1)
        return Mesh(id: UUID(uuidString: "00000000-0000-4000-8000-0000000b10c4")!, vertices: b.vertices.map { $0 - 0.5 }, indices: b.indices)
    }()
}

/// The two kinds of box that steer supports.
public enum SupportBox: String, Sendable, CaseIterable, Codable {
    case blocker, enforcer
    var boxes: WritableKeyPath<Model, [Blocker]> { self == .blocker ? \.blockers : \.enforcers }
    public var name: String { self == .blocker ? "support blocker" : "support enforcer" }
    var stepName: (add: String, remove: String) { self == .blocker ? ("Block Supports", "Remove Support Blockers") : ("Add Supports Here", "Remove Support Enforcers") }
}

extension Model {
    /// Each box of this kind, placed on the bed.
    public func placed(_ kind: SupportBox) -> [PlacedMesh] { self[keyPath: kind.boxes].map { PlacedMesh(mesh: Blocker.cube, placement: placement * $0.inModel) } }
    /// The box around each one on the bed.
    public func bounds(_ kind: SupportBox) -> [Box] { placed(kind).map { $0.placement.bounds(of: Blocker.cube) } }
    public var placedBlockers: [PlacedMesh] { placed(.blocker) }
    public var blockerBounds: [Box] { bounds(.blocker) }

    /// A blocker that is this box on the bed now.
    func blocker(_ box: Box) -> Blocker {
        let c = box.center, d = box.size
        return Blocker(inModel: placement.inverse * Placement(rows: [d.x, 0, 0, c.x, 0, d.y, 0, c.y, 0, 0, d.z, c.z]))
    }
}

extension Workspace {
    /// Replaces a model's boxes of one kind with these, as they stand on the bed, as one undo step. Boxes must touch the model.
    public func setBoxes(_ boxes: [Box], kind: SupportBox = .blocker, on id: Int) throws {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        for b in boxes {
            guard b.size.min() >= 0.5, b.size.max() <= 1000, b.size.x.isFinite, b.size.y.isFinite, b.size.z.isFinite else {
                throw Refusal("A \(kind.name) must be 0.5 to 1000 mm along each side.")
            }
            let mb = m.bounds
            guard b.min.x < mb.max.x, b.max.x > mb.min.x, b.min.y < mb.max.y, b.max.y > mb.min.y, b.min.z < mb.max.z, b.max.z > mb.min.z else {
                throw Refusal("A \(kind.name) must touch \(m.name), which spans x \(short(mb.min.x))–\(short(mb.max.x)), y \(short(mb.min.y))–\(short(mb.max.y)), z \(short(mb.min.z))–\(short(mb.max.z)) mm.")
            }
        }
        guard boxes.count <= 50 else { throw Refusal("A model can have 50 \(kind.name)s at most.") }
        try step(boxes.isEmpty ? kind.stepName.remove : kind.stepName.add) { scene in
            guard let i = scene.models.firstIndex(where: { $0.id == id }) else { return }
            scene.models[i][keyPath: kind.boxes] = boxes.map { scene.models[i].blocker($0) }
        }
    }
    public func setBlockers(_ boxes: [Box], on id: Int) throws { try setBoxes(boxes, kind: .blocker, on: id) }

    /// A cube around a spot on a model's surface.
    public func addBox(_ kind: SupportBox = .blocker, at point: SIMD3<Double>, size: Double = 10, on id: Int) throws {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        let h = size / 2
        var box = Box(min: point - h, max: point + h)
        box.min.z = max(box.min.z, 0)
        try setBoxes(m.bounds(kind) + [box], kind: kind, on: id)
    }
    public func addBlocker(at point: SIMD3<Double>, size: Double = 10, on id: Int) throws { try addBox(.blocker, at: point, size: size, on: id) }

    /// From every model, as one undo step.
    public func removeAllBoxes(_ kind: SupportBox = .blocker) throws {
        guard scene.models.contains(where: { !$0[keyPath: kind.boxes].isEmpty }) else { throw Refusal("There are no \(kind.name)s.") }
        step(kind.stepName.remove) { scene in for i in scene.models.indices { scene.models[i][keyPath: kind.boxes] = [] } }
    }
    public func removeAllBlockers() throws { try removeAllBoxes(.blocker) }

    public func removeBox(_ kind: SupportBox = .blocker, _ index: Int, on id: Int) throws {
        guard let m = scene[id], m[keyPath: kind.boxes].indices.contains(index) else { throw Refusal("There's no such \(kind.name).") }
        var boxes = m.bounds(kind)
        boxes.remove(at: index)
        try setBoxes(boxes, kind: kind, on: id)
    }
    public func removeBlocker(_ index: Int, on id: Int) throws { try removeBox(.blocker, index, on: id) }
}

extension Placement {
    static func * (a: Placement, b: Placement) -> Placement { Placement(a.matrix * b.matrix) }
    var inverse: Placement { Placement(matrix.inverse) }
    var matrix: simd_double4x4 {
        let r = rows
        return simd_double4x4(rows: [SIMD4(r[0], r[1], r[2], r[3]), SIMD4(r[4], r[5], r[6], r[7]), SIMD4(r[8], r[9], r[10], r[11]), SIMD4(0, 0, 0, 1)])
    }
    init(_ m: simd_double4x4) {
        let t = m.transpose
        self.init(rows: [t.columns.0, t.columns.1, t.columns.2].flatMap { [$0.x, $0.y, $0.z, $0.w] })
    }
}
