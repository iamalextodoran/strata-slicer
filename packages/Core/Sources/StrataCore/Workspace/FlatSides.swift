import EngineKit
import Foundation
import simd

extension Model {
    /// The biggest flat area that roughly faces this way, so "lay it on its back" works on a part that isn't perfectly straight.
    /// nil if nothing flat is within 45°.
    public func flatSide(facing: SIMD3<Double>) -> SIMD3<Double>? {
        let want = normalize(facing)
        var groups: [SIMD3<Int>: (area: Double, sum: SIMD3<Double>)] = [:]
        for t in 0..<mesh.triangleCount {
            func v(_ k: Int) -> SIMD3<Double> {
                let i = Int(mesh.indices[t * 3 + k]) * 3
                return SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
            }
            let a = shape * v(0), n = cross(shape * v(1) - a, shape * v(2) - a) * (isMirrored ? -1 : 1), area = length(n)
            guard area > 0, dot(n, want) > area * 0.7 else { continue }
            // sides within about half a degree count as one, as long as they're at the same depth
            let u = n / area
            let key = SIMD3(Int((u.x * 100).rounded()), Int((u.y * 100).rounded()), Int((u.z * 100).rounded()))
            let old = groups[key] ?? (0, .zero)
            groups[key] = (old.area + area, old.sum + n)
        }
        return groups.values.max { $0.area < $1.area }.map { normalize($0.sum) }
    }
}
