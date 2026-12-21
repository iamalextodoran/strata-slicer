import Foundation
import simd

/// When the nozzle gets to each point of a print, for playing it back. Each layer takes as long as the engine says it does;
/// within a layer, each line takes its share by length and speed.
public struct Timeline: Sendable {
    /// Seconds from the start of the print until the nozzle reaches each point.
    private let ends: [Float]
    private let layers: [Layer]
    public var total: Double { Double(ends.last ?? 0) }

    public init(path: ToolPath, layers: [Layer]) {
        self.layers = layers
        var ends = [Float](repeating: 0, count: path.count), start = 0.0
        path.withPoints { p in
            for l in layers where l.pointCount > 0 {
                let range = l.firstPoint..<min(p.count, l.firstPoint + l.pointCount)
                guard !range.isEmpty else { continue }
                // the naive time of each line: its length at its speed
                var naive = 0.0
                for i in range {
                    if i > 0 {
                        let a = p[i - 1], b = p[i], d = Double(simd_distance(SIMD3(a.x, a.y, a.z), SIMD3(b.x, b.y, b.z)))
                        naive += d / max(1, Double(b.speed) / 10)
                    }
                    ends[i] = Float(naive)
                }
                // stretched to the engine's time, which knows about acceleration. Getting to the layer's first point is the last layer's.
                let first = Double(ends[range.lowerBound]), own = naive - first
                let scale = own > 0 && l.time > 0 ? l.time / own : 1
                for i in range { ends[i] = Float(start + (Double(ends[i]) - first) * scale) }
                start += l.time > 0 ? l.time : own
                ends[range.upperBound - 1] = Float(start)
            }
        }
        self.ends = ends
    }

    /// When the nozzle has drawn this many points of a layer.
    public func time(layer: Int, points: Int) -> Double {
        guard layers.indices.contains(layer), !ends.isEmpty else { return 0 }
        let l = layers[layer], i = l.firstPoint + max(0, min(l.pointCount, points) - 1)
        return Double(ends[max(0, min(ends.count - 1, i))])
    }

    /// Where the nozzle is at this time: its layer, from 0, and how many of that layer's points are drawn.
    public func position(at t: Double) -> (layer: Int, points: Int) {
        guard !ends.isEmpty, let lastLayer = layers.indices.last else { return (0, 0) }
        // the last point reached by t
        var lo = 0, hi = ends.count - 1
        if Double(ends[0]) > t { return (0, 1) }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if Double(ends[mid]) <= t { lo = mid } else { hi = mid - 1 }
        }
        var low = 0, high = lastLayer
        while low < high {
            let mid = (low + high + 1) / 2
            if layers[mid].firstPoint <= lo { low = mid } else { high = mid - 1 }
        }
        return (low, max(1, min(layers[low].pointCount, lo - layers[low].firstPoint + 1)))
    }
}
