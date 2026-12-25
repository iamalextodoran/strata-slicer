import EngineKit
import Foundation
import simd

/// Printing time of one kind of line. Like the preview's list, it leaves out travel, and speeding up and slowing down.
public struct TimeShare: Sendable, Equatable {
    public var feature: Feature, seconds: Double

    static func of(_ path: ToolPath, _ layers: [Layer]) -> [TimeShare] {
        var seconds = [Double](repeating: 0, count: 256)
        path.withPoints { p in
            for l in layers {
                for k in max(1, l.firstPoint)..<max(1, min(p.count, l.firstPoint + l.pointCount)) where p[k].extrudes && p[k].speed > 0 {
                    let a = p[k - 1], b = p[k]
                    seconds[Int(b.feature)] += Double(simd_length(SIMD3(b.x - a.x, b.y - a.y, b.z - a.z))) / (Double(b.speed) / 10)
                }
            }
        }
        return Feature.allCases.compactMap { f in seconds[Int(f.rawValue)] > 0 ? TimeShare(feature: f, seconds: seconds[Int(f.rawValue)]) : nil }.sorted { $0.seconds > $1.seconds }
    }

    /// "infill 41 %, inner walls 30 %"
    static func text(_ all: [TimeShare]) -> String {
        let total = all.reduce(0) { $0 + $1.seconds }
        return all.map { s in let p = s.seconds / max(1e-9, total) * 100; return "\(s.feature.title.lowercased()) \(p < 0.5 ? "under 1" : "\(Int(p.rounded()))") %" }.joined(separator: ", ")
    }
}
