import EngineKit
import Foundation
import simd

/// A flat cut through a model, with something that holds the pieces together again.
public struct Cut: Sendable, Equatable {
    public enum Connector: String, Sendable, CaseIterable {
        /// Round pegs on one piece, holes in the other. Holes in both, with loose pins to glue in.
        case none, pegs, dowels
    }
    public enum Keep: String, Sendable, CaseIterable { case both, above, below }
    /// Straight across this axis of the bed, at this many mm.
    public var axis: Axis, at: Double
    public var connector: Connector
    /// Across a peg, in mm. nil is as big as fits.
    public var size: Double?
    /// At most this many.
    public var count: Int
    /// Around a peg in its hole, in mm.
    public var clearance: Double
    public var keep: Keep
    /// Turns pieces so the cut lies on the bed, unless pegs stick out of it.
    public var flat: Bool
    public init(axis: Axis, at: Double, connector: Connector? = nil, size: Double? = nil, count: Int = 2, clearance: Double = 0.15, keep: Keep = .both, flat: Bool = false) {
        self.axis = axis; self.at = at; self.connector = connector ?? Self.usual(axis); self.size = size; self.count = count; self.clearance = clearance; self.keep = keep; self.flat = flat
    }
    /// Pegs that point up print well. On a piece that lies on its side they'd hang in the air, and holes don't.
    public static func usual(_ axis: Axis) -> Connector { axis == .z ? .pegs : .dowels }

    /// Where the connectors go, on the bed, and how big they are.
    public struct Plan: Sendable, Equatable {
        public var spots: [SIMD3<Double>], size: Double
        /// How far one reaches into each piece.
        public var depth: Double { Cut.depth(size) }
    }
    static func depth(_ size: Double) -> Double { max(3, size * 1.2) }

    var problem: String? {
        guard at.isFinite, clearance.isFinite else { return "Say where to cut, in mm." }
        if let size, !(2...30).contains(size) { return "A connector can be 2 to 30 mm across." }
        if !(1...12).contains(count) { return "Between 1 and 12 connectors." }
        if !(0...1).contains(clearance) { return "The gap around a connector can be 0 to 1 mm." }
        return nil
    }

    // MARK: planning

    /// Looks for spots with enough material all around, on both sides of the cut.
    public static func plan(_ cut: Cut, for m: Model) throws -> Plan { try Work(cut, m).plan() }

    struct Piece { var mesh: Mesh, parents: [Int?], above: Bool }
    struct Result { var pieces: [Piece], dowel: Mesh?, plan: Plan }
    static func run(_ cut: Cut, on m: Model) throws -> Result {
        let w = try Work(cut, m), plan = try w.plan()
        var out: [Piece] = []
        for above in [false, true] where cut.keep == .both || (cut.keep == .above) == above { out.append(try w.piece(above: above, plan)) }
        return Result(pieces: out, dowel: cut.connector == .dowels && cut.keep == .both && !plan.spots.isEmpty ? pin(plan.size, plan.depth * 2) : nil, plan: plan)
    }

    /// A round pin with softened ends, standing up.
    static func pin(_ size: Double, _ length: Double) -> Mesh {
        var s = Solid()
        let r = size / 2, soft = min(0.5, r / 3)
        s.turned([(r - soft, 0), (r, soft), (r, length - soft), (r - soft, length)], around: SIMD2(r, r), closed: true)
        return s.mesh { $0 }
    }
}

/// Triangles being put together, in the cut's own directions: the plane is at z = 0.
private struct Solid {
    var points: [SIMD3<Double>] = [], triangles: [SIMD3<Int>] = [], parents: [Int?] = []
    static let sides = 48
    mutating func add(_ a: Int, _ b: Int, _ c: Int, _ parent: Int? = nil) { if a != b, b != c, a != c { triangles.append(SIMD3(a, b, c)); parents.append(parent) } }
    /// Rings of points around an axis, joined into walls, with a lid on the last (and the first, if closed). Gives back the first ring.
    @discardableResult mutating func turned(_ rings: [(r: Double, z: Double)], around c: SIMD2<Double>, closed: Bool) -> [Int] {
        let n = Self.sides
        var last: [Int] = [], first: [Int] = []
        for (r, z) in rings {
            let ring = (0..<n).map { i in let a = Double(i) / Double(n) * 2 * .pi; points.append(SIMD3(c.x + r * cos(a), c.y + r * sin(a), z)); return points.count - 1 }
            if last.isEmpty { first = ring } else { for i in 0..<n { let j = (i + 1) % n; add(last[i], last[j], ring[j]); add(last[i], ring[j], ring[i]) } }
            last = ring
        }
        points.append(SIMD3(c.x, c.y, rings.last!.z)); let top = points.count - 1
        for i in 0..<n { add(top, last[i], last[(i + 1) % n]) }
        if closed { points.append(SIMD3(c.x, c.y, rings[0].z)); let low = points.count - 1; for i in 0..<n { add(low, first[(i + 1) % n], first[i]) } }
        return first
    }
    func mesh(_ place: (SIMD3<Double>) -> SIMD3<Double>) -> Mesh {
        var map = [Int](repeating: -1, count: points.count), v: [Float] = [], t: [UInt32] = []
        t.reserveCapacity(triangles.count * 3)
        for tri in triangles { for k in 0..<3 {
            if map[tri[k]] < 0 { map[tri[k]] = v.count / 3; let p = place(points[tri[k]]); v += [Float(p.x), Float(p.y), Float(p.z)] }
            t.append(UInt32(map[tri[k]]))
        } }
        return Mesh(vertices: v, indices: t)
    }
}

private struct Work {
    let cut: Cut, name: String
    /// Turned so the cut is flat at z = 0. Corners in the same spot are one.
    var points: [SIMD3<Double>] = [], triangles: [SIMD3<Int>] = []

    init(_ cut: Cut, _ m: Model) throws {
        self.cut = cut; name = m.name
        if let p = cut.problem { throw Refusal(p) }
        let a = cut.axis.rawValue, low = m.bounds.min[a], high = m.bounds.max[a]
        guard cut.at > low + 0.1, cut.at < high - 0.1 else { throw Refusal("A cut at \(cut.axis.name) \(short(cut.at)) misses \(m.name), which goes from \(short(low)) to \(short(high)) mm.") }
        let (v, ix) = m.placedTriangles()
        var same: [SIMD3<Float>: Int] = [:], map = [Int](repeating: 0, count: v.count / 3)
        same.reserveCapacity(map.count)
        for i in map.indices {
            let p = SIMD3(v[i * 3], v[i * 3 + 1], v[i * 3 + 2])
            if let o = same[p] { map[i] = o; continue }
            var q = SIMD3(Double(p[(a + 1) % 3]), Double(p[(a + 2) % 3]), Double(p[a]) - cut.at)
            if abs(q.z) < 1e-4 { q.z = 0 }           // a corner that's nearly on the cut is on it
            map[i] = points.count; same[p] = points.count; points.append(q)
        }
        triangles = stride(from: 0, to: ix.count, by: 3).map { SIMD3(map[Int(ix[$0])], map[Int(ix[$0 + 1])], map[Int(ix[$0 + 2])]) }
    }
    func back(_ p: SIMD3<Double>) -> SIMD3<Double> { var o = SIMD3<Double>.zero; let a = cut.axis.rawValue; o[(a + 1) % 3] = p.x; o[(a + 2) % 3] = p.y; o[a] = p.z + cut.at; return o }

    // MARK: finding room

    typealias Segment = (a: SIMD2<Double>, b: SIMD2<Double>)
    /// The model's outline at a height, with the material on the left of each line.
    func outline(at z: Double, _ near: [SIMD3<Int>]) -> [Segment] {
        var out: [Segment] = []
        func between(_ q: SIMD3<Double>, _ r: SIMD3<Double>) -> SIMD2<Double> { let f = (z - q.z) / (r.z - q.z); return SIMD2(q.x + (r.x - q.x) * f, q.y + (r.y - q.y) * f) }
        for t in near {
            let p = points[t.x], q = points[t.y], r = points[t.z], a = p.z >= z, b = q.z >= z, c = r.z >= z
            if a == b && b == c { continue }
            // the corner that's alone on its side
            let (o, n, l, up) = b == c ? (p, q, r, a) : a == c ? (q, r, p, b) : (r, p, q, c)
            out.append(up ? (between(o, l), between(o, n)) : (between(o, n), between(o, l)))
        }
        return out
    }
    /// How far a spot is from the outline, or less than 0 outside of it.
    static func room(_ p: SIMD2<Double>, in s: [Segment]) -> Double {
        var turns = 0, near = Double.infinity
        for (a, b) in s {
            if (a.y <= p.y) != (b.y <= p.y), (a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)) > p.x { turns += b.y > a.y ? 1 : -1 }
            let d = b - a, l = simd_length_squared(d), t = l > 0 ? max(0, min(1, dot(p - a, d) / l)) : 0
            near = min(near, simd_length_squared(a + d * t - p))
        }
        return turns != 0 ? near.squareRoot() : -1
    }

    func plan() throws -> Cut.Plan {
        guard cut.connector != .none else { return Cut.Plan(spots: [], size: cut.size ?? 0) }
        let reach = Cut.depth(cut.size ?? 10) + 2
        let near = triangles.filter { let a = points[$0.x].z, b = points[$0.y].z, c = points[$0.z].z; return min(a, b, c) <= reach && max(a, b, c) >= -reach }
        let here = outline(at: 0.02, near)
        guard !here.isEmpty else { throw Refusal("There's nothing to cut there.") }
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for s in here { low = simd_min(low, simd_min(s.a, s.b)); high = simd_max(high, simd_max(s.a, s.b)) }
        let span = high - low, step = max(0.5, min(1.5, span.max() / 60), span.max() / 150)
        var spots: [(p: SIMD2<Double>, room: Double)] = []
        // from the middle out, so a round or square cut gets its pegs evenly
        let mid = (low + high) / 2, nx = Int(span.x / 2 / step), ny = Int(span.y / 2 / step)
        for i in -nx...nx { for j in -ny...ny { let p = mid + SIMD2(Double(i), Double(j)) * step, r = Self.room(p, in: here); if r > 2 { spots.append((p, r)) } } }
        var outlines: [Double: [Segment]] = [:]
        var best = Cut.Plan(spots: [], size: 0)
        for size in cut.size.map({ [$0] }) ?? [10, 8, 6, 5, 4, 3] {
            // the hole, its softened edge, and a wall around it
            let need = size / 2 + cut.clearance + 0.4 + max(1.2, size * 0.2), depth = Cut.depth(size), far = depth + 0.4 + 1.2
            func clear(_ p: SIMD2<Double>) -> Bool {
                for (sign, reach) in [(1.0, far), (-1.0, cut.connector == .pegs ? 1.2 : far)] {
                    var z = 0.02
                    while true {
                        let at = sign * z, o = outlines[at] ?? outline(at: at, near)
                        outlines[at] = o
                        if Self.room(p, in: o) < need { return false }
                        if z >= reach { break }
                        z = min(z + 0.6, reach)
                    }
                }
                return true
            }
            var open = spots.filter { $0.room >= need }.map(\.p), found: [SIMD2<Double>] = []
            while found.count < cut.count, !open.isEmpty {
                // each one as far from the others as it goes, the first as far from the middle
                let far = { (p: SIMD2<Double>) in found.isEmpty ? simd_distance(p, mid) : found.map { simd_distance($0, p) }.min()! }
                let i = cut.count == 1 ? open.indices.min { simd_distance(open[$0], mid) < simd_distance(open[$1], mid) }! : open.indices.max { far(open[$0]) < far(open[$1]) }!
                let p = open[i]
                if !found.isEmpty, far(p) < size + 2 * need - size + 1 { break }
                if clear(p) { found.append(p); open.removeAll { simd_distance($0, p) < 2 * need } } else { open.removeAll { simd_distance($0, p) < step * 0.9 } }
            }
            if found.count > best.spots.count { best = Cut.Plan(spots: found.map { back(SIMD3($0.x, $0.y, 0)) }, size: size) }
            // bigger is stronger, but two are better than one: they can't turn
            if best.spots.count >= min(2, cut.count) { break }
        }
        guard !best.spots.isEmpty else {
            throw Refusal(cut.size.map { "There's no room for \(short($0)) mm \(cut.connector.rawValue) at this cut. Try smaller ones, another place, or no connectors." }
                ?? "The cut is too narrow there for \(cut.connector.rawValue). Cut somewhere thicker, or use no connectors and glue it.")
        }
        return best
    }

    // MARK: cutting

    /// One side of the cut, closed with a flat face that has the pegs or holes on it.
    func piece(above: Bool, _ plan: Cut.Plan) throws -> Cut.Piece {
        var s = Solid()
        s.points = points
        let sign = above ? 1.0 : -1.0
        var crossings: [SIMD2<Int>: Int] = [:], edges: [SIMD2<Int>: Int] = [:]
        func crossing(_ a: Int, _ b: Int) -> Int {
            let k = SIMD2(min(a, b), max(a, b))
            if let i = crossings[k] { return i }
            let p = points[k.x], q = points[k.y], f = p.z / (p.z - q.z)
            s.points.append(SIMD3(p.x + (q.x - p.x) * f, p.y + (q.y - p.y) * f, 0))
            crossings[k] = s.points.count - 1
            return s.points.count - 1
        }
        for (n, t) in triangles.enumerated() {
            let z = (0..<3).map { points[t[$0]].z * sign }
            if z.allSatisfy({ $0 <= 0 }) {
                // a side that lies exactly in the cut belongs to the piece it closes
                guard z.allSatisfy({ $0 == 0 }) else { continue }
                let a = points[t.x], b = points[t.y], c = points[t.z]
                guard ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) * sign < 0 else { continue }
            }
            var ring: [Int] = []
            for k in 0..<3 {
                let j = (k + 1) % 3
                if z[k] >= 0 { ring.append(t[k]) }
                if z[k] * z[j] < 0 { ring.append(crossing(t[k], t[j])) }
            }
            for k in 1..<max(2, ring.count - 1) where ring.count > 2 { s.add(ring[0], ring[k], ring[k + 1], n) }
        }
        guard !s.triangles.isEmpty else { throw Refusal("There's nothing on one side of the cut.") }
        // what's open now is the rim of the cut
        for t in s.triangles { for k in 0..<3 {
            let a = t[k], b = t[(k + 1) % 3]
            guard s.points[a].z == 0, s.points[b].z == 0 else { continue }
            if let n = edges[SIMD2(b, a)] { edges[SIMD2(b, a)] = n > 1 ? n - 1 : nil } else { edges[SIMD2(a, b), default: 0] += 1 }
        } }
        // counterclockwise around material, seen from the top
        let rim = edges.sorted { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }.flatMap { e in Array(repeating: above ? e.key : SIMD2(e.key.y, e.key.x), count: e.value) }
        var loops = try Flat.loops(rim, s.points, name)
        var face = Solid()
        face.points = s.points
        let hole = cut.connector == .dowels || above, r = plan.size / 2, depth = plan.depth
        for p in plan.spots {
            let q = SIMD2(p[(cut.axis.rawValue + 1) % 3], p[(cut.axis.rawValue + 2) % 3])
            let ring: [Int] = if hole {
                // wider at the mouth, so a squashed first layer doesn't close it
                face.turned([(r + cut.clearance + 0.4, 0), (r + cut.clearance, sign * 0.4), (r + cut.clearance, sign * (depth + 0.4))], around: q, closed: false)
            } else {
                face.turned([(r, 0), (r, depth - 0.5), (r - 0.5, depth)], around: q, closed: false)
            }
            loops.append(ring.reversed())
        }
        for t in try Flat.fill(loops, face.points, name) { face.add(t.x, t.y, t.z) }
        s.points = face.points
        for t in face.triangles { if above { s.add(t.x, t.z, t.y) } else { s.add(t.x, t.y, t.z) } }
        return Cut.Piece(mesh: s.mesh(back), parents: s.parents, above: above)
    }
}

/// Fills outlines with triangles.
enum Flat {
    private static func tangled(_ name: String) -> Refusal { Refusal("\(name)'s surface is broken where the cut goes, so the pieces can't be closed. Cut a little higher or lower, or repair the file first.") }
    static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
    static func area(_ l: [Int], _ p: [SIMD3<Double>]) -> Double { l.indices.reduce(0) { s, i in let a = p[l[i]], b = p[l[(i + 1) % l.count]]; return s + (a.x * b.y - b.x * a.y) / 2 } }

    /// Joins edges into closed loops.
    static func loops(_ edges: [SIMD2<Int>], _ p: [SIMD3<Double>], _ name: String) throws -> [[Int]] {
        var next: [Int: [Int]] = [:]
        for e in edges { next[e.x, default: []].append(e.y) }
        var out: [[Int]] = []
        for e in edges {
            while next[e.x] != nil {
                var loop = [e.x], from = e.x, at = next[e.x]!.removeLast()
                if next[e.x]!.isEmpty { next[e.x] = nil }
                while at != e.x {
                    loop.append(at)
                    guard loop.count <= edges.count + 1 else { throw tangled(name) }
                    guard var ways = next[at] else {
                        // a hairline crack in the file: go on at the closest end
                        guard let near = (Array(next.keys) + [e.x]).filter({ $0 != at }).min(by: { (simd_distance(p[$0], p[at]), $0) < (simd_distance(p[$1], p[at]), $1) }), simd_distance(p[near], p[at]) < 0.05 else { throw tangled(name) }
                        from = at; at = near
                        continue
                    }
                    var pick = 0
                    if ways.count > 1 {
                        // where outlines touch in a point, stay with the same piece of material
                        let back = atan2(p[from].y - p[at].y, p[from].x - p[at].x)
                        func turn(_ i: Int) -> Double { let a = back - atan2(p[ways[i]].y - p[at].y, p[ways[i]].x - p[at].x); return a <= 1e-9 ? a + 2 * .pi : a }
                        pick = ways.indices.min { turn($0) < turn($1) }!
                    }
                    let to = ways.remove(at: pick)
                    next[at] = ways.isEmpty ? nil : ways
                    from = at; at = to
                }
                if loop.count > 2 { out.append(loop) }
            }
        }
        return out
    }

    /// Triangles for loops: counterclockwise ones around material, clockwise ones around holes.
    static func fill(_ loops: [[Int]], _ p: [SIMD3<Double>], _ name: String) throws -> [SIMD3<Int>] {
        var outer: [(loop: [Int], area: Double, holes: [[Int]])] = [], holes: [[Int]] = []
        for l in loops { let a = area(l, p); if a > 1e-7 { outer.append((l, a, [])) } else if a < -1e-7 { holes.append(l) } else { outer.append((l, 0, [])) } }
        func inside(_ q: SIMD3<Double>, _ l: [Int]) -> Bool {
            var odd = false
            for i in l.indices { let a = p[l[i]], b = p[l[(i + 1) % l.count]]; if (a.y <= q.y) != (b.y <= q.y), a.x + (q.y - a.y) / (b.y - a.y) * (b.x - a.x) > q.x { odd.toggle() } }
            return odd
        }
        for h in holes {
            // its middle edge, a hair inside, because corners can touch the outside
            let a = p[h[0]], b = p[h[1]], d = b - a, l = max(1e-12, simd_length(d)), q = SIMD3((a.x + b.x) / 2 + d.y / l * -1e-7, (a.y + b.y) / 2 + d.x / l * 1e-7, 0)
            guard let o = outer.indices.filter({ outer[$0].area > 0 && inside(q, outer[$0].loop) }).min(by: { outer[$0].area < outer[$1].area }) else { throw tangled(name) }
            outer[o].holes.append(h)
        }
        var out: [SIMD3<Int>] = []
        for o in outer {
            var ring = o.loop
            for h in o.holes.sorted(by: { a, b in a.map { p[$0].x }.max()! > b.map { p[$0].x }.max()! }) { ring = try bridge(h, into: ring, p, name) }
            let t = clip(ring, p), want = o.area + o.holes.reduce(0) { $0 + area($1, p) }, got = t.reduce(0) { $0 + abs(cross(p[$1.x], p[$1.y], p[$1.z])) / 2 }
            guard abs(got - want) <= max(1e-3, want * 1e-4) else { throw tangled(name) }
            out += t
        }
        return out
    }

    /// Cuts a slit from a hole to the outline around it, so they're one loop.
    private static func bridge(_ hole: [Int], into ring: [Int], _ p: [SIMD3<Double>], _ name: String) throws -> [Int] {
        let h = hole.indices.max { p[hole[$0]].x < p[hole[$1]].x }!, m = p[hole[h]], n = ring.count
        // the first line to the right
        var x = Double.infinity, edge = -1
        for i in 0..<n {
            let a = p[ring[i]], b = p[ring[(i + 1) % n]]
            guard a.y <= m.y, b.y >= m.y, a.y < b.y else { continue }
            let at = a.x + (m.y - a.y) / (b.y - a.y) * (b.x - a.x)
            if at >= m.x - 1e-9, at < x { x = at; edge = i }
        }
        guard edge >= 0 else { throw tangled(name) }
        /// The slit leaves this corner on the material's side.
        func opens(_ i: Int) -> Bool {
            let a = p[ring[(i + n - 1) % n]], b = p[ring[i]], c = p[ring[(i + 1) % n]]
            return cross(a, b, c) > 0 ? cross(a, b, m) >= 0 && cross(b, c, m) >= 0 : cross(a, b, m) >= 0 || cross(b, c, m) >= 0
        }
        let i0 = p[ring[edge]].x > p[ring[(edge + 1) % n]].x ? edge : (edge + 1) % n, hit = SIMD3(x, m.y, 0), corner = p[ring[i0]]
        let turned = cross(m, hit, corner) >= 0
        func within(_ q: SIMD3<Double>) -> Bool {
            let (a, b, c) = turned ? (m, hit, corner) : (m, corner, hit)
            return cross(a, b, q) >= 0 && cross(b, c, q) >= 0 && cross(c, a, q) >= 0
        }
        var best = -1, score = (Double.infinity, Double.infinity)
        for i in 0..<n {
            let q = p[ring[i]]
            guard q.x >= m.x, q == corner || within(q), opens(i) else { continue }
            let s = (abs(q.y - m.y) / max(1e-12, q.x - m.x), q.x - m.x)
            if s < score { score = s; best = i }
        }
        if best < 0 { best = i0 }
        return Array(ring[...best]) + Array(hole[h...]) + Array(hole[...h]) + Array(ring[best...])
    }

    /// Cuts off one corner at a time. Only corners that point inward can be in the way, and a grid finds those near.
    private static func clip(_ ring: [Int], _ p: [SIMD3<Double>]) -> [SIMD3<Int>] {
        let n = ring.count
        guard n > 2 else { return [] }
        var prev = (0..<n).map { ($0 + n - 1) % n }, next = (0..<n).map { ($0 + 1) % n }, gone = [Bool](repeating: false, count: n), out: [SIMD3<Int>] = []
        func at(_ i: Int) -> SIMD3<Double> { p[ring[i]] }
        func bend(_ i: Int) -> Double { cross(at(prev[i]), at(i), at(next[i])) }
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for i in 0..<n { let q = SIMD2(at(i).x, at(i).y); low = simd_min(low, q); high = simd_max(high, q) }
        let cells = max(1, min(256, Int(Double(n).squareRoot()))), cell = simd_max((high - low) / Double(cells), SIMD2(repeating: 1e-9))
        func spot(_ q: SIMD2<Double>) -> (Int, Int) { (max(0, min(cells - 1, Int((q.x - low.x) / cell.x))), max(0, min(cells - 1, Int((q.y - low.y) / cell.y)))) }
        var grid = [[Int]](repeating: [], count: cells * cells)
        for i in 0..<n where bend(i) <= 0 { let (x, y) = spot(SIMD2(at(i).x, at(i).y)); grid[y * cells + x].append(i) }
        func free(_ i: Int) -> Bool {
            let a = at(prev[i]), b = at(i), c = at(next[i])
            let (x0, y0) = spot(SIMD2(min(a.x, b.x, c.x), min(a.y, b.y, c.y))), (x1, y1) = spot(SIMD2(max(a.x, b.x, c.x), max(a.y, b.y, c.y)))
            for y in y0...y1 { for x in x0...x1 { for k in grid[y * cells + x] where !gone[k] && k != i && k != prev[i] && k != next[i] {
                let q = at(k)
                if q == a || q == b || q == c { continue }
                if cross(a, b, q) >= 0, cross(b, c, q) >= 0, cross(c, a, q) >= 0 { return false }
            } } }
            return true
        }
        var i = 0, left = n, missed = 0, pass = 0
        while left > 3 {
            let b = bend(i)
            // corners first; points in the middle of a straight line, and anything at all, only when nothing else is left
            if pass == 0 ? b > 1e-12 && free(i) : pass == 1 ? b > 0 && free(i) : pass == 2 ? abs(b) <= 1e-12 : true {
                out.append(SIMD3(ring[prev[i]], ring[i], ring[next[i]]))
                gone[i] = true; next[prev[i]] = next[i]; prev[next[i]] = prev[i]
                left -= 1; missed = 0; pass = 0
                i = next[next[i]]
            } else {
                i = next[i]; missed += 1
                if missed > left { pass += 1; missed = 0 }
            }
        }
        out.append(SIMD3(ring[prev[i]], ring[i], ring[next[i]]))
        return out
    }
}

extension Workspace {
    /// Cuts a model in two, as one undo step. Painting, settings, support blockers and enforcers stay on the pieces.
    @discardableResult
    public func cut(_ id: Int, _ cut: Cut) async throws -> (ids: [Int], plan: Cut.Plan) {
        guard let m = scene[id] else { throw Refusal("There's no model \(id).") }
        let r = try await Task.detached(priority: .userInitiated) { try Cut.run(cut, on: m) }.value
        // the user may have opened another plate meanwhile
        guard let there = plate(holding: id), there.scene[id] == m else { throw Refusal("\(m.name) changed meanwhile, so it wasn't cut.") }
        let pins = r.dowel == nil ? 0 : r.plan.spots.count
        guard there.scene.models.count - 1 + r.pieces.count + pins <= Self.mostModels else { throw Refusal("The bed can hold \(Self.mostModels) models at most.") }
        var ids: [Int] = []
        step("Cut \(m.name)", on: there.id) { scene in
            var new: [Model] = []
            for piece in r.pieces {
                var p = Model(id: nextID, name: r.pieces.count == 1 ? m.name : "\(m.name) \(piece.above ? "B" : "A")", mesh: piece.mesh)
                nextID += 1
                p.move(by: piece.mesh.bounds.min)
                p.settings = m.settings; p.head = m.head
                if let old = m.paint { let paint = piece.parents.map { $0.map { old[$0] } ?? 0 }; p.paint = paint.contains { $0 != 0 } ? paint : nil }
                let b = p.bounds
                for kind in SupportBox.allCases {
                    p[keyPath: kind.boxes] = zip(m[keyPath: kind.boxes], m.bounds(kind))
                        .filter { _, bb in bb.min.x < b.max.x && bb.max.x > b.min.x && bb.min.y < b.max.y && bb.max.y > b.min.y && bb.min.z < b.max.z && bb.max.z > b.min.z }
                        .map { box, _ in Blocker(inModel: p.placement.inverse * m.placement * box.inModel) }
                }
                if cut.flat, piece.above || cut.connector != .pegs { p.reshape(.turn(from: cut.axis.vector * (piece.above ? -1 : 1), to: SIMD3(0, 0, -1)) * p.shape) }
                p.move(by: SIMD3(0, 0, -p.bounds.min.z))
                new.append(p)
            }
            if let pin = r.dowel {
                for k in 0..<pins { var p = Model(id: nextID, name: "\(m.name) dowel \(k + 1)", mesh: pin); p.head = m.head; p.settings = PrintSettings(["infill": .number(100)]); nextID += 1; new.append(p) }
            }
            ids = new.map(\.id)
            let at = scene.models.firstIndex { $0.id == id }!, rest = scene.models.map(\.id).filter { $0 != id }
            scene.models.replaceSubrange(at...at, with: new)
            Arrange.place(Set(ids), in: &scene, around: rest, width: printer.width, depth: printer.depth, gap: gap)
            scene.selection = Set(ids)
        }
        return (ids, r.plan)
    }
}
