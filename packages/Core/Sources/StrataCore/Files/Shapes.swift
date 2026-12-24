import EngineKit
import Foundation

/// Simple shapes to print as they are, or to cut and merge with.
public enum BasicShape: String, Sendable, CaseIterable {
    case box, cylinder, sphere, cone, tube, wedge

    public var title: String { rawValue.capitalized }

    /// Standing on 0, this wide, deep and high in mm. Round ones have enough sides that you can't see them.
    public func mesh(_ size: SIMD3<Double> = SIMD3(repeating: 20)) -> Mesh {
        let n = max(48, min(256, Int(max(size.x, size.y) * 3)) / 4 * 4), w = size.x, d = size.y, h = size.z
        /// A ring around the middle, as a part of the full width.
        func ring(_ r: Double, _ z: Double) -> [SIMD3<Double>] { (0..<n).map { let a = Double($0) / Double(n) * 2 * .pi; return SIMD3(w / 2 + cos(a) * r * w / 2, d / 2 + sin(a) * r * d / 2, z) } }
        var v: [SIMD3<Double>] = [], t: [Int] = []
        /// From one ring to the next one around, both already there.
        func side(_ a: Int, _ b: Int) { for i in 0..<n { let j = (i + 1) % n; t += [a + i, a + j, b + j, a + i, b + j, b + i] } }
        func close(_ ring: Int, _ tip: Int, up: Bool) { for i in 0..<n { let j = (i + 1) % n; t += up ? [ring + i, ring + j, tip] : [ring + j, ring + i, tip] } }
        switch self {
        case .box: return .box(Float(w), Float(d), Float(h))
        case .wedge:
            v = [SIMD3(0, 0, 0), SIMD3(w, 0, 0), SIMD3(w, d, 0), SIMD3(0, d, 0), SIMD3(0, d, h), SIMD3(w, d, h)]
            t = [0, 2, 1, 0, 3, 2, 0, 1, 5, 0, 5, 4, 3, 4, 5, 3, 5, 2, 0, 4, 3, 1, 2, 5]
        case .cylinder:
            v = ring(1, 0) + ring(1, h) + [SIMD3(w / 2, d / 2, 0), SIMD3(w / 2, d / 2, h)]
            side(0, n); close(0, 2 * n, up: false); close(n, 2 * n + 1, up: true)
        case .cone:
            v = ring(1, 0) + [SIMD3(w / 2, d / 2, 0), SIMD3(w / 2, d / 2, h)]
            close(0, n, up: false); close(0, n + 1, up: true)
        case .tube:
            v = ring(1, 0) + ring(1, h) + ring(0.7, h) + ring(0.7, 0)
            side(0, n); side(n, 2 * n); side(2 * n, 3 * n); side(3 * n, 0)
        case .sphere:
            let rings = n / 2
            for k in 1..<rings { let a = Double(k) / Double(rings) * .pi; v += ring(sin(a), h / 2 - cos(a) * h / 2) }
            v += [SIMD3(w / 2, d / 2, 0), SIMD3(w / 2, d / 2, h)]
            for k in 0..<rings - 2 { side(k * n, (k + 1) * n) }
            close(0, v.count - 2, up: false); close((rings - 2) * n, v.count - 1, up: true)
        }
        return Mesh(vertices: v.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }, indices: t.map(UInt32.init))
    }
}

extension Workspace {
    /// Puts a shape on a free spot. Returns its number.
    @discardableResult public func add(_ shape: BasicShape, size: SIMD3<Double> = SIMD3(repeating: 20)) throws -> Int {
        guard size.min() >= 0.1, size.max() <= 1000 else { throw Refusal("A shape can be 0.1 to 1000 mm on each side.") }
        return try add([ModelFile.Content(name: shape.title, mesh: shape.mesh(size))])[0]
    }
}
