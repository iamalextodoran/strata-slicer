import EngineKit
import Foundation
import simd

public enum Axis: Int, Sendable, CaseIterable, Codable {
    case x, y, z
    public var name: String { ["x", "y", "z"][rawValue] }
    public var vector: SIMD3<Double> { var v = SIMD3<Double>.zero; v[rawValue] = 1; return v }
    public init?(_ name: String) { guard let a = Self.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }; self = a }
}

/// One model on the bed. Moving, turning and resizing only change `shape` and `middle`, never the triangles.
public struct Model: Identifiable, Sendable, Equatable {
    public let id: Int
    public var name: String
    public let mesh: Mesh
    /// Turns, stretches and mirrors the mesh around its middle.
    public private(set) var shape: simd_double3x3
    /// Where the mesh's middle sits, in mm from the bed's front-left corner.
    public private(set) var middle: SIMD3<Double>
    /// The box around it on the bed.
    public private(set) var bounds: Box
    /// Where supports don't grow. They move, turn and stretch with the model.
    public internal(set) var blockers: [Blocker] = []
    /// Where supports grow even if nothing else needs them. With supports off, the only places they do.
    public internal(set) var enforcers: [Blocker] = []
    /// Only what's different from the print's settings, for this model alone.
    public internal(set) var settings = PrintSettings()
    /// The head it prints with, from 0.
    public internal(set) var head = 0
    /// Painted triangles, a byte for each: 0 for the model's own head, otherwise the head counting from 1. nil if nothing is painted.
    public internal(set) var paint: [UInt8]?
    /// Where the seam goes, a byte for each triangle: 1 here, 2 not here. nil if nothing is painted.
    public internal(set) var seam: [UInt8]?
    /// The same for supports. 1 grows them even with supports off.
    public internal(set) var supportPaint: [UInt8]?
    /// Whether it gets supports even if they're off.
    public var asksForSupports: Bool { !enforcers.isEmpty || supportPaint?.contains(1) == true }
    static var paints: [WritableKeyPath<Model, [UInt8]?>] { [\.paint, \.seam, \.supportPaint] }

    /// The painting of a model with other triangles. `parents`: which old triangle each one here is part of, or nil for a new face.
    mutating func keepPaint(of old: Model, parents: [Int?]) {
        for p in Self.paints { self[keyPath: p] = Self.painted(old[keyPath: p].map { all in parents.map { $0.map { all[$0] } ?? 0 } }, count: mesh.triangleCount) }
    }
    /// nil if nothing is painted, or if it doesn't fit.
    static func painted(_ p: [UInt8]?, count: Int, most: UInt8 = .max) -> [UInt8]? { p?.count == count && p!.contains { $0 != 0 } && p!.allSatisfy { $0 <= most } ? p : nil }

    /// A new model, standing on the bed's front-left corner.
    public init(id: Int, name: String, mesh: Mesh) {
        self.id = id; self.name = name; self.mesh = mesh
        shape = matrix_identity_double3x3
        middle = mesh.bounds.size / 2
        bounds = Box(min: .zero, max: mesh.bounds.size)
    }

    /// Put back as it was, from Strata's own copy.
    init(id: Int, name: String, mesh: Mesh, shape: simd_double3x3, middle: SIMD3<Double>, blockers: [Blocker], enforcers: [Blocker] = [], settings: PrintSettings = .init(),
         head: Int = 0, paint: [UInt8]? = nil, seam: [UInt8]? = nil, supportPaint: [UInt8]? = nil) {
        self.init(id: id, name: name, mesh: mesh)
        self.shape = shape; self.middle = middle; self.blockers = blockers; self.enforcers = enforcers; self.settings = settings
        self.head = max(0, head); self.paint = Self.painted(paint, count: mesh.triangleCount)
        self.seam = Self.painted(seam, count: mesh.triangleCount, most: 2); self.supportPaint = Self.painted(supportPaint, count: mesh.triangleCount, most: 2)
        bounds = placement.fastBounds(of: mesh)
    }

    public static func == (a: Model, b: Model) -> Bool {
        a.id == b.id && a.name == b.name && a.mesh === b.mesh && a.shape == b.shape && a.middle == b.middle && a.blockers == b.blockers && a.enforcers == b.enforcers && a.settings == b.settings && a.head == b.head && a.paint == b.paint && a.seam == b.seam && a.supportPaint == b.supportPaint
    }

    func copy(id: Int, name: String) -> Model {
        var m = Model(id: id, name: name, mesh: mesh)
        m.shape = shape; m.middle = middle; m.bounds = bounds; m.blockers = blockers; m.enforcers = enforcers; m.settings = settings
        m.head = head; m.paint = paint; m.seam = seam; m.supportPaint = supportPaint
        return m
    }

    /// The same turn and stretch on other triangles. `aligned`: their coordinates line up with these (a part of this mesh, or a simpler
    /// one), so it stays exactly where it was. Otherwise its middle stays and it stands as high as this one did.
    func with(mesh new: Mesh, id: Int, name: String, aligned: Bool) -> Model {
        var m = Model(id: id, name: name, mesh: new)
        m.shape = shape; m.blockers = blockers; m.enforcers = enforcers; m.settings = settings
        m.head = head          // painting is on triangles these don't have
        m.middle = aligned ? middle + shape * (new.bounds.center - mesh.bounds.center) : middle
        m.bounds = m.placement.fastBounds(of: new)
        if !aligned { m.move(by: SIMD3(0, 0, bounds.min.z - m.bounds.min.z)) }
        return m
    }

    /// The triangles as they are on the bed.
    func placedTriangles() -> (vertices: [Float], indices: [UInt32]) {
        let r = placement.rows, v = mesh.vertices
        var out = [Float](repeating: 0, count: v.count)
        for i in stride(from: 0, to: v.count, by: 3) {
            let x = Double(v[i]), y = Double(v[i + 1]), z = Double(v[i + 2])
            out[i] = Float(r[0] * x + r[1] * y + r[2] * z + r[3]); out[i + 1] = Float(r[4] * x + r[5] * y + r[6] * z + r[7]); out[i + 2] = Float(r[8] * x + r[9] * y + r[10] * z + r[11])
        }
        var ix = mesh.indices
        if isMirrored { for t in stride(from: 0, to: ix.count, by: 3) { ix.swapAt(t + 1, t + 2) } }       // still facing out
        return (out, ix)
    }

    /// The engine knows it by this. Always the same for the same model, so a second slice can reuse work.
    var objectID: UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012x", id))! }

    /// Ready for the engine and the 3D view.
    public var placement: Placement {
        let t = middle - shape * mesh.bounds.center, r = shape.transpose.columns
        return Placement(rows: [r.0.x, r.0.y, r.0.z, t.x, r.1.x, r.1.y, r.1.z, t.y, r.2.x, r.2.y, r.2.z, t.z])
    }

    public var size: SIMD3<Double> { bounds.size }
    /// The middle of its box, and how high its lowest point is above the bed.
    public var position: SIMD3<Double> { SIMD3(bounds.center.x, bounds.center.y, bounds.min.z) }
    public var isMirrored: Bool { shape.determinant < 0 }

    /// How much it's stretched along each axis of the bed. 1 is the size in the file.
    public var scale: SIMD3<Double> {
        let r = shape.transpose.columns
        return SIMD3(length(r.0), length(r.1), length(r.2))
    }

    /// The turn alone, without stretching. A mirrored model keeps its mirroring.
    var turn: simd_double3x3 {
        var r = shape
        for _ in 0..<60 {
            let next = (r + r.inverse.transpose) * 0.5
            if (next - r).largest < 1e-14 { return next }
            r = next
        }
        return r
    }

    /// The turn without mirroring. A mirrored model counts as mirrored along x, then turned.
    var plainTurn: simd_double3x3 { isMirrored ? turn * simd_double3x3(diagonal: SIMD3(-1, 1, 1)) : turn }

    /// Degrees around x, then y, then z.
    public var rotation: SIMD3<Double> {
        let m = plainTurn.transpose.columns                       // rows
        let y = asin(max(-1, min(1, -m.2.x)))
        let angles = abs(m.2.x) < 0.999999
            ? SIMD3(atan2(m.2.y, m.2.z), y, atan2(m.1.x, m.0.x))
            : SIMD3(atan2(-m.1.z, m.1.y), y, 0)
        return angles * 180 / .pi
    }

    // MARK: changes

    mutating func move(by d: SIMD3<Double>) {
        middle += d
        bounds = Box(min: bounds.min + d, max: bounds.max + d)
    }

    /// Keeps its place on the bed and how high it stands.
    mutating func reshape(_ new: simd_double3x3) {
        let bottom = bounds.min.z
        // sin 180° isn't quite 0; without this a flat side ends up a hair off
        shape = simd_double3x3(columns: (new.columns.0.tidy, new.columns.1.tidy, new.columns.2.tidy))
        bounds = placement.fastBounds(of: mesh)
        move(by: SIMD3(0, 0, bottom - bounds.min.z))
    }

    /// The direction a triangle faces on the bed, pointing out of the model.
    public func normal(ofTriangle t: Int) -> SIMD3<Double> {
        func v(_ k: Int) -> SIMD3<Double> {
            let i = Int(mesh.indices[t * 3 + k]) * 3
            return shape * SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
        }
        let a = v(0), n = cross(v(1) - a, v(2) - a) * (isMirrored ? -1 : 1), l = length(n)
        return l > 0 ? n / l : SIMD3(0, 0, 1)
    }
}

extension simd_double3x3 {
    var largest: Double { [columns.0, columns.1, columns.2].map { simd_reduce_max(abs($0)) }.max()! }
    static func turn(_ axis: SIMD3<Double>, degrees: Double) -> simd_double3x3 {
        simd_double3x3(simd_quatd(angle: degrees * .pi / 180, axis: normalize(axis)))
    }
    /// The shortest turn from one direction to another.
    static func turn(from a: SIMD3<Double>, to b: SIMD3<Double>) -> simd_double3x3 {
        let c = cross(a, b), d = dot(a, b)
        if length(c) < 1e-9 {
            if d > 0 { return matrix_identity_double3x3 }
            return .turn(abs(a.x) < 0.9 ? cross(a, SIMD3(1, 0, 0)) : cross(a, SIMD3(0, 1, 0)), degrees: 180)
        }
        return .turn(c, degrees: atan2(length(c), d) * 180 / .pi)
    }
}

private extension SIMD3<Double> {
    var tidy: SIMD3<Double> { SIMD3(abs(x) < 1e-13 ? 0 : x, abs(y) < 1e-13 ? 0 : y, abs(z) < 1e-13 ? 0 : z) }
}

extension Placement {
    /// The same as `bounds(of:)`, but quick enough to do while dragging.
    func fastBounds(of mesh: Mesh) -> Box {
        if mesh.bounds.isEmpty { return .empty }
        let c0 = SIMD3(rows[0], rows[4], rows[8]), c1 = SIMD3(rows[1], rows[5], rows[9]), c2 = SIMD3(rows[2], rows[6], rows[10]), t = SIMD3(rows[3], rows[7], rows[11])
        return mesh.vertices.withUnsafeBufferPointer { v in
            let count = v.count / 3, parts = count > 100_000 ? 8 : 1
            var boxes = [Box](repeating: .empty, count: parts)
            boxes.withUnsafeMutableBufferPointer { boxes in
                nonisolated(unsafe) let out = boxes
                nonisolated(unsafe) let v = v
                DispatchQueue.concurrentPerform(iterations: parts) { p in
                    var low = SIMD3<Double>(repeating: .infinity), high = -low
                    for i in count * p / parts..<count * (p + 1) / parts {
                        let w = c0 * Double(v[i * 3]) + c1 * Double(v[i * 3 + 1]) + c2 * Double(v[i * 3 + 2])
                        low = simd_min(low, w); high = simd_max(high, w)
                    }
                    out[p] = Box(min: low + t, max: high + t)
                }
            }
            return boxes.dropFirst().reduce(boxes[0]) { Box(min: simd_min($0.min, $1.min), max: simd_max($0.max, $1.max)) }
        }
    }
}
