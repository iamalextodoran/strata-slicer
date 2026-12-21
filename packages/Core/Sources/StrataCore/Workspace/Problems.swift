import EngineKit
import Foundation
import simd

/// Something about the bed that would spoil the print.
public struct Problem: Sendable, Equatable {
    public enum Kind: String, Sendable { case outside, tooTall, belowBed, floating, overlap, tiny }
    public var kind: Kind
    public var models: [Int]
    public var text: String
}

extension Workspace {
    public var problems: [Problem] { Self.problems(scene, printer) }

    public nonisolated static func problems(_ scene: Scene, _ printer: Printer) -> [Problem] {
        var list: [Problem] = []
        for m in scene.models {
            let b = m.bounds, e = 0.005
            if b.min.x < -e || b.min.y < -e || b.max.x > printer.width + e || b.max.y > printer.depth + e {
                let fits = m.size.x <= printer.width + e && m.size.y <= printer.depth + e
                list.append(Problem(kind: .outside, models: [m.id], text: fits ? "\(m.name) is partly outside the bed." : "\(m.name) is bigger than the bed (\(short(printer.width)) × \(short(printer.depth)) mm)."))
            }
            if b.max.z > printer.height + e { list.append(Problem(kind: .tooTall, models: [m.id], text: "\(m.name) reaches \(short(b.max.z, digits: 1)) mm high. The printer stops at \(short(printer.height)) mm.")) }
            if b.min.z < -e { list.append(Problem(kind: .belowBed, models: [m.id], text: "\(m.name) goes \(short(-b.min.z)) mm below the bed. That part won't be printed.")) }
            if b.min.z > e { list.append(Problem(kind: .floating, models: [m.id], text: "\(m.name) floats \(short(b.min.z)) mm above the bed.")) }
            if m.size.max() < 1 { list.append(Problem(kind: .tiny, models: [m.id], text: "\(m.name) is only \(short(m.size.max(), digits: 3)) mm big. The file may use another unit, like inches or meters.")) }
        }
        let boxes = scene.models.map(\.bounds)
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let a = boxes[i], b = boxes[j]
                guard a.min.x < b.max.x && b.min.x < a.max.x && a.min.y < b.max.y && b.min.y < a.max.y && a.min.z < b.max.z && b.min.z < a.max.z else { continue }
                if Footprint.overlap(scene.models[i].footprint, scene.models[j].footprint) {
                    list.append(Problem(kind: .overlap, models: [scene.models[i].id, scene.models[j].id],
                                        text: "\(scene.models[i].name) (\(scene.models[i].id)) and \(scene.models[j].name) (\(scene.models[j].id)) overlap."))
                }
            }
        }
        return list
    }
}

extension Model {
    /// The outline of its shadow on the bed, without dents.
    var footprint: [SIMD2<Double>] {
        let r = placement.rows
        var points: [SIMD2<Double>] = []
        // the furthest points in 64 directions are enough, and much quicker than all of them
        let directions = (0..<64).map { SIMD2(cos(Double($0) * .pi / 32), sin(Double($0) * .pi / 32)) }
        mesh.vertices.withUnsafeBufferPointer { v in
            let c = bounds.center
            var best = [(far: Double, point: SIMD2<Double>)](repeating: (-.infinity, .zero), count: 64)
            for i in stride(from: 0, to: v.count, by: 3) {
                let x = Double(v[i]), y = Double(v[i + 1]), z = Double(v[i + 2])
                let p = SIMD2(r[0] * x + r[1] * y + r[2] * z + r[3], r[4] * x + r[5] * y + r[6] * z + r[7]), q = p - SIMD2(c.x, c.y)
                // a point only matters in the directions near its own
                let a = Int((atan2(q.y, q.x) / (.pi / 32)).rounded()) + 64
                for k in a - 16...a + 16 { let d = dot(q, directions[k & 63]); if d > best[k & 63].far { best[k & 63] = (d, p) } }
            }
            points = best.filter { $0.far > -.infinity }.map(\.point)
        }
        return Footprint.hull(points)
    }
}

enum Footprint {
    static func hull(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let p = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard p.count > 2 else { return p }
        func half(_ p: [SIMD2<Double>]) -> [SIMD2<Double>] {
            var h: [SIMD2<Double>] = []
            for q in p {
                while h.count > 1, (h[h.count - 1].x - h[h.count - 2].x) * (q.y - h[h.count - 2].y) - (h[h.count - 1].y - h[h.count - 2].y) * (q.x - h[h.count - 2].x) <= 0 { h.removeLast() }
                h.append(q)
            }
            return h.dropLast()
        }
        return half(p) + half(p.reversed())
    }

    /// Two outlines without dents overlap unless a straight line fits between them.
    static func overlap(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> Bool {
        for (one, two) in [(a, b), (b, a)] {
            for i in one.indices {
                let e = one[(i + 1) % one.count] - one[i], n = SIMD2(e.y, -e.x)
                if length(n) < 1e-12 { continue }
                if two.allSatisfy({ dot($0 - one[i], n) >= -1e-6 * length(n) }) { return false }
            }
        }
        return true
    }
}
