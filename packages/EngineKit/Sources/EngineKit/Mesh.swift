import Foundation

/// A model's triangles, in millimeters. Never changes after it's made, so it can be shared freely.
public final class Mesh: Sendable {
    /// Same id = same triangles. Engines use it to keep work from an earlier slice.
    public let id: UUID
    /// x, y, z, x, y, z …
    public let vertices: [Float]
    /// Three vertex numbers per triangle.
    public let indices: [UInt32]
    public let bounds: Box

    public var triangleCount: Int { indices.count / 3 }
    public var vertexCount: Int { vertices.count / 3 }

    public init(id: UUID = UUID(), vertices: [Float], indices: [UInt32]) {
        precondition(vertices.count % 3 == 0 && indices.count % 3 == 0)
        self.id = id
        self.vertices = vertices
        self.indices = indices
        var box = Box.empty
        for i in stride(from: 0, to: vertices.count, by: 3) {
            box.add(SIMD3(Double(vertices[i]), Double(vertices[i + 1]), Double(vertices[i + 2])))
        }
        bounds = box
    }

    public static func box(_ x: Float, _ y: Float, _ z: Float) -> Mesh {
        Mesh(vertices: [0, 0, 0, x, 0, 0, x, y, 0, 0, y, 0, 0, 0, z, x, 0, z, x, y, z, 0, y, z],
             indices: [0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7, 0, 1, 5, 0, 5, 4, 1, 2, 6, 1, 6, 5, 2, 3, 7, 2, 7, 6, 3, 0, 4, 3, 4, 7])
    }
}

public struct Box: Sendable, Equatable {
    public var min: SIMD3<Double>
    public var max: SIMD3<Double>

    public static let empty = Box(min: SIMD3(repeating: .infinity), max: SIMD3(repeating: -.infinity))
    public init(min: SIMD3<Double>, max: SIMD3<Double>) { self.min = min; self.max = max }

    public var isEmpty: Bool { !(min.x <= max.x) }
    public var size: SIMD3<Double> { max - min }
    public var center: SIMD3<Double> { (min + max) / 2 }
    public mutating func add(_ p: SIMD3<Double>) { min = pointwiseMin(min, p); max = pointwiseMax(max, p) }
}

/// Where something sits: the first three rows of a 4×4 matrix, row by row. The bed's front-left corner is 0, 0 and its surface is z = 0.
public struct Placement: Sendable, Equatable, Codable {
    public var rows: [Double]

    public init(rows: [Double]) { precondition(rows.count == 12); self.rows = rows }
    public init(x: Double = 0, y: Double = 0, z: Double = 0) { rows = [1, 0, 0, x, 0, 1, 0, y, 0, 0, 1, z] }

    public init(from decoder: Decoder) throws {
        rows = try decoder.singleValueContainer().decode([Double].self)
        guard rows.count == 12 else { throw EngineError.failed("A placement needs 12 numbers.") }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rows)
    }

    public func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(rows[0] * p.x + rows[1] * p.y + rows[2] * p.z + rows[3],
              rows[4] * p.x + rows[5] * p.y + rows[6] * p.z + rows[7],
              rows[8] * p.x + rows[9] * p.y + rows[10] * p.z + rows[11])
    }

    /// The exact box around a placed mesh.
    public func bounds(of mesh: Mesh) -> Box {
        var box = Box.empty
        if mesh.bounds.isEmpty { return box }
        let straight = [1, 2, 4, 6, 8, 9].allSatisfy { rows[$0] == 0 }
        if straight {
            box.add(apply(mesh.bounds.min)); box.add(apply(mesh.bounds.max))
        } else {
            mesh.vertices.withUnsafeBufferPointer { v in
                for i in stride(from: 0, to: v.count, by: 3) { box.add(apply(SIMD3(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])))) }
            }
        }
        return box
    }
}
