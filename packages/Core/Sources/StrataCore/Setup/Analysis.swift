import EngineKit
import Foundation
import simd

/// What Strata measures about one model, in every way it could lie on the bed. A person or an AI picks from it.
public struct Analysis: Sendable {
    /// One way to put the model on the bed.
    public struct Option: Sendable {
        /// The side of the model, as it lies now, that goes down onto the bed.
        public var down: SIMD3<Double>
        /// Degrees to turn it around z so that it fits. Usually 0.
        public var spin: Double
        public var size: SIMD3<Double>
        /// Plastic for supports, roughly, in mm³.
        public var supportVolume: Double
        /// mm² of the underside where supports would stand on the model itself and leave marks there.
        public var supportOnModel: Double
        /// mm² that faces down too flat to print without supports.
        public var overhangArea: Double
        /// mm² lying flat on the bed.
        public var contactArea: Double
        /// The narrowest width of what touches the bed, in mm.
        public var baseWidth: Double
        /// The middle of its weight is above what touches the bed.
        public var stable: Bool
        /// mm² of gentle slopes facing up, where the layers show as steps.
        public var stairArea: Double
        /// mm² of standing walls thinner than two lines.
        public var thinArea: Double
        public var fits: Bool
        /// The turn that does it, applied on top of the model's turn now.
        public var turn: simd_double3x3

        /// Grams of PLA for tree supports, roughly: they fill about a tenth of the space under the overhangs, plus denser layers right under them.
        /// Against 10 real slices: within a factor of 2 for 9, and 4 times too low for tall, thin trees. Slice it for the real number.
        public var supportGrams: Double { supportVolume < 30 ? 0 : (0.1 * supportVolume + 0.5 * overhangArea) * 1.24 / 1000 }
    }

    public var name: String
    public var volume: Double
    /// mm² of the whole surface.
    public var area: Double
    /// mm² of walls thinner than two lines, whichever way it lies.
    public var thinArea: Double
    /// The best first. The one it lies on now is always in it.
    public var options: [Option]
    /// What it lies on now.
    public var now: Option

    /// Takes about a tenth of a second for 300,000 triangles. Call it off the main thread.
    public static func of(_ model: Model, printer: Printer, supportAngle: Double, lineWidth: Double) -> Analysis {
        let s = Solid(model)
        let thick = s.thickness(below: Float(2 * lineWidth))
        let thin = thick.indices.reduce(0.0) { $0 + (thick[$1] < Float(2 * lineWidth) ? Double(s.area[$1]) : 0) }
        let downs = s.candidates()
        var options = [Option?](repeating: nil, count: downs.count)
        options.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: downs.count) { i in
                out[i] = s.measure(down: downs[i], printer: printer, supportAngle: supportAngle, thickness: thick, thin: Float(2 * lineWidth))
            }
        }
        let all = options.compactMap { $0 }
        return Analysis(name: model.name, volume: s.volume, area: s.area.reduce(0) { $0 + Double($1) }, thinArea: thin, options: all, now: all[0])
    }
}

/// The model's triangles as it lies now, around its middle.
private struct Solid {
    var points: [SIMD3<Float>] = []
    var a: [Int32] = [], b: [Int32] = [], c: [Int32] = []
    var normal: [SIMD3<Float>] = [], area: [Float] = []
    var volume = 0.0, middle = SIMD3<Double>.zero
    var count: Int { a.count }

    init(_ m: Model) {
        let f = simd_float3x3(SIMD3<Float>(m.shape.columns.0), SIMD3<Float>(m.shape.columns.1), SIMD3<Float>(m.shape.columns.2)), center = SIMD3<Float>(m.mesh.bounds.center)
        let v = m.mesh.vertices, flip: Float = m.isMirrored ? -1 : 1
        points.reserveCapacity(v.count / 3)
        for i in stride(from: 0, to: v.count, by: 3) { points.append(f * (SIMD3(v[i], v[i + 1], v[i + 2]) - center)) }
        let ix = m.mesh.indices, n = ix.count / 3
        a.reserveCapacity(n); b.reserveCapacity(n); c.reserveCapacity(n); normal.reserveCapacity(n); area.reserveCapacity(n)
        var vol = 0.0, weighted = SIMD3<Double>.zero
        for t in 0..<n {
            let i = Int32(ix[t * 3]); var j = Int32(ix[t * 3 + 1]), k = Int32(ix[t * 3 + 2])
            if flip < 0 { swap(&j, &k) }
            let p = points[Int(i)], q = points[Int(j)], r = points[Int(k)], x = cross(q - p, r - p), l = length(x)
            guard l > 1e-9 else { continue }
            a.append(i); b.append(j); c.append(k); normal.append(x / l); area.append(l / 2)
            let six = Double(dot(p, cross(q, r)))
            vol += six; weighted += SIMD3<Double>(p + q + r) * six / 4
        }
        volume = vol / 6
        middle = abs(vol) > 1e-9 ? weighted / vol : .zero
    }

    /// Sides that it could lie on: big flat areas, the six straight sides, and the way it lies now first.
    func candidates() -> [SIMD3<Double>] {
        // exactly flat faces: the same normal, to a thousandth
        var faces: [SIMD3<Int32>: (area: Float, normal: SIMD3<Float>)] = [:]
        for t in 0..<count {
            let key = SIMD3<Int32>((normal[t] * 1000).rounded(.toNearestOrEven))
            faces[key, default: (0, normal[t])].area += area[t]
        }
        let total = area.reduce(0, +)
        var out: [SIMD3<Double>] = [[0, 0, -1]]
        func add(_ d: SIMD3<Double>) {
            // a side that is almost straight is taken as straight
            var d = d
            for axis in 0..<3 where abs(d[axis]) > 0.9995 { let sign: Double = d[axis] < 0 ? -1 : 1; d = .zero; d[axis] = sign }
            if out.count < 40, !out.contains(where: { dot($0, d) > 0.9975 }) { out.append(d) }      // 4°
        }
        for (_, face) in faces.sorted(by: { $0.value.area > $1.value.area }) where face.area > total * 0.01 { add(SIMD3<Double>(normalize(face.normal))) }
        for d: SIMD3<Double> in [[0, 0, 1], [1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0]] { add(d) }
        return out
    }

    /// How far each triangle's wall goes in before it comes out again, up to `most`. Infinity for thicker.
    func thickness(below most: Float) -> [Float] {
        var out = [Float](repeating: .infinity, count: count)
        guard count > 0 else { return out }
        var low = points[0], high = points[0]
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }
        let cell = max(most * 1.5, simd_reduce_max(high - low) / 160), dims = SIMD3<Int32>(((high - low) / cell).rounded(.down)) &+ 1
        func index(_ p: SIMD3<Float>) -> SIMD3<Int32> { simd_clamp(SIMD3<Int32>(((p - low) / cell).rounded(.down)), .zero, dims &- 1) }
        let cells = Int(dims.x) * Int(dims.y) * Int(dims.z)
        // triangles by cell, in two passes: count, then fill
        var start = [Int32](repeating: 0, count: cells + 1)
        func each(_ t: Int, _ body: (Int) -> Void) {
            let p = points[Int(a[t])], q = points[Int(b[t])], r = points[Int(c[t])]
            let lo = index(simd_min(p, simd_min(q, r))), hi = index(simd_max(p, simd_max(q, r)))
            for z in lo.z...hi.z { for y in lo.y...hi.y { for x in lo.x...hi.x { body((Int(z) * Int(dims.y) + Int(y)) * Int(dims.x) + Int(x)) } } }
        }
        for t in 0..<count { each(t) { start[$0 + 1] += 1 } }
        for i in 0..<cells { start[i + 1] += start[i] }
        var fill = Array(start.dropLast()), list = [Int32](repeating: 0, count: Int(start[cells]))
        for t in 0..<count { each(t) { list[Int(fill[$0])] = Int32(t); fill[$0] += 1 } }

        out.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            let parts = 8
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                for t in stride(from: part, to: count, by: parts) {
                    let p = points[Int(a[t])], q = points[Int(b[t])], r = points[Int(c[t])], n = normal[t]
                    let from = (p + q + r) / 3 - n * 1e-3, to = from - n * most
                    let lo = index(simd_min(from, to)), hi = index(simd_max(from, to))
                    var best = Float.infinity
                    for z in lo.z...hi.z { for y in lo.y...hi.y { for x in lo.x...hi.x {
                        let i = (Int(z) * Int(dims.y) + Int(y)) * Int(dims.x) + Int(x)
                        for k in Int(start[i])..<Int(start[i + 1]) {
                            let u = Int(list[k])
                            guard u != t, dot(normal[u], n) < 0, let d = hit(from, -n, u), d < best else { continue }
                            best = d
                        }
                    } } }
                    out[t] = best <= most ? best : .infinity
                }
            }
        }
        return out
    }

    /// Where a ray meets a triangle.
    func hit(_ from: SIMD3<Float>, _ dir: SIMD3<Float>, _ t: Int) -> Float? {
        let p = points[Int(a[t])], e1 = points[Int(b[t])] - p, e2 = points[Int(c[t])] - p
        let h = cross(dir, e2), d = dot(e1, h)
        guard abs(d) > 1e-12 else { return nil }
        let s = from - p, u = dot(s, h) / d
        guard u >= 0, u <= 1 else { return nil }
        let q = cross(s, e1), v = dot(dir, q) / d
        guard v >= 0, u + v <= 1 else { return nil }
        let k = dot(e2, q) / d
        return k > 1e-5 ? k : nil
    }

    func measure(down: SIMD3<Double>, printer: Printer, supportAngle: Double, thickness: [Float], thin: Float) -> Analysis.Option {
        let turn = simd_double3x3.turn(from: down, to: [0, 0, -1])
        let r = simd_float3x3(SIMD3<Float>(turn.columns.0), SIMD3<Float>(turn.columns.1), SIMD3<Float>(turn.columns.2))
        var p = points.map { r * $0 }
        var low = p[0], high = p[0]
        for q in p { low = simd_min(low, q); high = simd_max(high, q) }
        for i in p.indices { p[i].z -= low.z }
        let height = high.z - low.z

        let steep = Float(cos(supportAngle * .pi / 180)), flat: Float = 0.996, stairLow: Float = cos(20 * .pi / 180), stairHigh: Float = cos(1.5 * .pi / 180)
        var contact = 0.0, stairs = 0.0, standingThin = 0.0, overhang = 0.0
        var hanging: [Int] = [], base: [SIMD2<Double>] = []
        for t in 0..<count {
            let nz = (r * normal[t]).z, ha = p[Int(a[t])].z, hb = p[Int(b[t])].z, hc = p[Int(c[t])].z, top = max(ha, hb, hc)
            if top < 0.15 && nz < -flat { contact += Double(area[t]); continue }
            if nz < -steep && top > 0.25 { overhang += Double(area[t]); hanging.append(t) }
            if nz > stairLow && nz < stairHigh { stairs += Double(area[t]) }
            if thickness[t] < thin && abs(nz) < 0.5 { standingThin += Double(area[t]) }
        }
        for q in p where q.z < 0.3 { base.append(SIMD2(Double(q.x), Double(q.y))) }
        let hull = Footprint.hull(base)

        // Supports: from each spot that hangs, straight down to the model or the bed.
        var volume = 0.0, onModel = 0.0
        if !hanging.isEmpty {
            let lo = SIMD2(low.x, low.y), extent = SIMD2(high.x, high.y) - lo
            let cell = max(0.8, max(extent.x, extent.y) / 200), nx = Int(extent.x / cell) + 1, ny = Int(extent.y / cell) + 1
            func spot(_ q: SIMD3<Float>) -> (Int, Int) { (min(nx - 1, max(0, Int((q.x - lo.x) / cell))), min(ny - 1, max(0, Int((q.y - lo.y) / cell)))) }
            var start = [Int32](repeating: 0, count: nx * ny + 1), floors: [Int] = []
            for t in 0..<count where (r * normal[t]).z > 0.02 { floors.append(t) }
            func cells(_ t: Int, _ body: (Int) -> Void) {
                let i = p[Int(a[t])], j = p[Int(b[t])], k = p[Int(c[t])], (x0, y0) = spot(simd_min(i, simd_min(j, k))), (x1, y1) = spot(simd_max(i, simd_max(j, k)))
                for y in y0...y1 { for x in x0...x1 { body(y * nx + x) } }
            }
            for t in floors { cells(t) { start[$0 + 1] += 1 } }
            for i in 0..<nx * ny { start[i + 1] += start[i] }
            var fill = Array(start.dropLast()), list = [Int32](repeating: 0, count: Int(start[nx * ny]))
            for t in floors { cells(t) { list[Int(fill[$0])] = Int32(t); fill[$0] += 1 } }

            for t in hanging {
                let i = p[Int(a[t])], j = p[Int(b[t])], k = p[Int(c[t])], flatArea = Double(area[t] * -(r * normal[t]).z)
                let n = max(1, min(12, Int((flatArea / Double(cell * cell)).squareRoot())))
                let w = flatArea / Double(n * n)
                for u in 0..<n { for v in 0..<(n - u) {
                    // the middles of a triangle grid, so the weights add up
                    for (fu, fv) in [(Float(u) + 1 / 3, Float(v) + 1 / 3)] + (u + v < n - 1 ? [(Float(u) + 2 / 3, Float(v) + 2 / 3)] : []) {
                        let s = i + (j - i) * (fu / Float(n)) + (k - i) * (fv / Float(n))
                        let (cx, cy) = spot(s)
                        var floor: Float = 0
                        for m in Int(start[cy * nx + cx])..<Int(start[cy * nx + cx + 1]) {
                            let f = Int(list[m])
                            guard let z = Self.below(SIMD2(s.x, s.y), p[Int(a[f])], p[Int(b[f])], p[Int(c[f])]), z <= s.z + 0.05, z > floor else { continue }
                            floor = z
                        }
                        volume += w * Double(max(0, s.z - floor))
                        if floor > 0.3 && s.z - floor > 0.3 { onModel += w }
                    }
                } }
            }
        }

        // Weight above the base, and its narrowest width.
        let m = r * SIMD3<Float>(middle), centre = SIMD2(Double(m.x), Double(m.y))
        var width = Double.infinity
        for k in 0..<36 {
            let d = SIMD2(cos(Double(k) * .pi / 36), sin(Double(k) * .pi / 36)), proj = hull.map { dot($0, d) }
            width = min(width, (proj.max() ?? 0) - (proj.min() ?? 0))
        }
        let stable = hull.count > 2 && Self.inside(centre, hull)

        // Fits as it is, or turned on the bed.
        let size = SIMD3<Double>(high - low)
        var spin = 0.0, fits = size.x <= printer.width && size.y <= printer.depth && size.z <= printer.height
        if !fits && size.z <= printer.height {
            let all = Footprint.hull(p.map { SIMD2(Double($0.x), Double($0.y)) })
            for degrees in stride(from: 5.0, to: 180, by: 5) {
                let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
                let xs = all.map { $0.x * c - $0.y * s }, ys = all.map { $0.x * s + $0.y * c }
                if xs.max()! - xs.min()! <= printer.width, ys.max()! - ys.min()! <= printer.depth { spin = degrees; fits = true; break }
            }
        }
        let spun = spin == 0 ? turn : .turn([0, 0, 1], degrees: spin) * turn
        return Analysis.Option(down: down, spin: spin, size: size, supportVolume: volume, supportOnModel: onModel, overhangArea: overhang, contactArea: contact,
                               baseWidth: hull.count > 2 ? width : 0, stable: stable, stairArea: stairs, thinArea: standingThin, fits: fits, turn: spun)
    }

    /// The height of a triangle straight below or above a point, if the point is over it. Only for triangles that face up.
    static func below(_ q: SIMD2<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float? {
        let v0 = SIMD2(b.x - a.x, b.y - a.y), v1 = SIMD2(c.x - a.x, c.y - a.y), v2 = q - SIMD2(a.x, a.y)
        let d = v0.x * v1.y - v1.x * v0.y
        guard abs(d) > 1e-12 else { return nil }
        let u = (v2.x * v1.y - v1.x * v2.y) / d, v = (v0.x * v2.y - v2.x * v0.y) / d
        guard u >= -1e-4, v >= -1e-4, u + v <= 1 + 1e-4 else { return nil }
        return a.z + u * (b.z - a.z) + v * (c.z - a.z)
    }

    static func inside(_ q: SIMD2<Double>, _ hull: [SIMD2<Double>]) -> Bool {
        for i in hull.indices {
            let e = hull[(i + 1) % hull.count] - hull[i], w = q - hull[i]
            if e.x * w.y - e.y * w.x < -1e-6 { return false }
        }
        return true
    }
}
