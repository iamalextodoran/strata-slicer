import EngineKit
import Foundation

/// Finds room on the bed, as close to the middle as possible. Works with the boxes around models, so it's quick and never too tight.
enum Arrange {
    private struct Spot { var x0: Double, y0: Double, x1: Double, y1: Double
        func touches(_ o: Spot) -> Bool { x0 < o.x1 - 1e-6 && o.x0 < x1 - 1e-6 && y0 < o.y1 - 1e-6 && o.y0 < y1 - 1e-6 }
    }

    /// What to prefer when there's more than one free spot.
    private enum Towards: CaseIterable { case middle, front, corner
        func score(_ x: Double, _ y: Double, _ w: Double, _ d: Double, _ width: Double, _ depth: Double) -> Double {
            switch self {
            case .middle: pow(x - width / 2, 2) + pow(y - depth / 2, 2)
            case .front: (y + d / 2) * 1e4 + x
            case .corner: max(x + w / 2, y + d / 2) * 1e4 + x + y
            }
        }
    }

    /// `around` stays where it is. What doesn't fit goes next to the bed, on the right, where you can see it.
    static func place(_ ids: Set<Int>, in scene: inout Scene, around: [Int], width: Double, depth: Double, gap: Double) {
        let taken = around.compactMap { scene[$0]?.bounds }.map { Spot(x0: $0.min.x, y0: $0.min.y, x1: $0.max.x, y1: $0.max.y) }
        let order = scene.models.indices.filter { ids.contains(scene.models[$0].id) }
            .sorted { a, b in
                let p = scene.models[a], q = scene.models[b]
                return p.size.x * p.size.y != q.size.x * q.size.y ? p.size.x * p.size.y > q.size.x * q.size.y : p.id < q.id
            }
        let sizes = order.map { (w: scene.models[$0].size.x, d: scene.models[$0].size.y) }

        // The middle looks best. From a corner more fits, so that's next when something is left over.
        var best: [(x: Double, y: Double)?] = []
        for towards in Towards.allCases {
            var t = taken, spots: [(x: Double, y: Double)?] = []
            for s in sizes {
                let found = free(s.w, s.d, t, width, depth, gap, towards)
                if let f = found { t.append(Spot(x0: f.x - s.w / 2, y0: f.y - s.d / 2, x1: f.x + s.w / 2, y1: f.y + s.d / 2)) }
                spots.append(found)
            }
            if towards != .middle && taken.isEmpty { center(&spots, sizes, width, depth) }
            if best.isEmpty || spots.count(where: { $0 == nil }) < best.count(where: { $0 == nil }) { best = spots }
            if !best.contains(where: { $0 == nil }) { break }
        }

        var outside = max(width, taken.map(\.x1).max() ?? 0) + 20
        for (n, i) in order.enumerated() {
            var spot = best[n]
            if spot == nil { spot = (outside + sizes[n].w / 2, depth / 2); outside += sizes[n].w + gap }
            let c = scene.models[i].bounds.center
            scene.models[i].move(by: SIMD3(spot!.x - c.x, spot!.y - c.y, 0))
        }
    }

    private static func center(_ spots: inout [(x: Double, y: Double)?], _ sizes: [(w: Double, d: Double)], _ width: Double, _ depth: Double) {
        var x0 = Double.infinity, y0 = x0, x1 = -x0, y1 = -x0
        for (p, s) in zip(spots, sizes) { if let p { x0 = min(x0, p.x - s.w / 2); x1 = max(x1, p.x + s.w / 2); y0 = min(y0, p.y - s.d / 2); y1 = max(y1, p.y + s.d / 2) } }
        guard x0 <= x1 else { return }
        for i in spots.indices { if let p = spots[i] { spots[i] = (p.x + width / 2 - (x0 + x1) / 2, p.y + depth / 2 - (y0 + y1) / 2) } }
    }

    private static func free(_ w: Double, _ d: Double, _ taken: [Spot], _ width: Double, _ depth: Double, _ gap: Double, _ towards: Towards) -> (x: Double, y: Double)? {
        guard w <= width && d <= depth else { return nil }
        // The best spot always touches something: the middle lines, the edges, or a model that's already there.
        var xs = [width / 2, w / 2, width - w / 2], ys = [depth / 2, d / 2, depth - d / 2]
        for t in taken {
            xs += [t.x0 - gap - w / 2, t.x1 + gap + w / 2, (t.x0 + t.x1) / 2]
            ys += [t.y0 - gap - d / 2, t.y1 + gap + d / 2, (t.y0 + t.y1) / 2]
        }
        xs = Set(xs).filter { $0 >= w / 2 - 1e-9 && $0 <= width - w / 2 + 1e-9 }.sorted()
        ys = Set(ys).filter { $0 >= d / 2 - 1e-9 && $0 <= depth - d / 2 + 1e-9 }.sorted()
        var best: (x: Double, y: Double)?, shortest = Double.infinity
        for x in xs {
            for y in ys {
                let far = towards.score(x, y, w, d, width, depth)
                guard far < shortest - 1e-9 else { continue }
                let me = Spot(x0: x - w / 2 - gap, y0: y - d / 2 - gap, x1: x + w / 2 + gap, y1: y + d / 2 + gap)
                if !taken.contains(where: me.touches) { best = (x, y); shortest = far }
            }
        }
        return best
    }
}
