import EngineKit
import Foundation
import simd

/// A G-code file from anywhere, to look at. It's never sliced, changed or sent.
public struct ReadGCode: Sendable, Identifiable {
    public let id = UUID()
    public var name: String
    public var path: ToolPath
    public var layers: [Layer]
    /// Seconds. What the file says, or counted from its moves.
    public var time: Double, timeIsCounted: Bool
    /// Millimeters of filament.
    public var filament: Double
    /// Around the print, without what's before the first layer.
    public var bounds: Box
    public var heads: Set<Int>
    /// The slicer that made it, if it says so.
    public var maker: String?
    /// What takes the time, the longest first.
    public var shares: [TimeShare] { TimeShare.of(path, layers) }
}

extension ReadGCode {
    public static let kinds = ["gcode", "gco", "g"]

    /// Reads it away from the window: big files take a second or two.
    public static func open(_ url: URL) throws -> ReadGCode {
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { throw Refusal("Couldn't read \(name).") }
        if data.prefix(4) == Data("GCDE".utf8) { throw Refusal("\(name) is binary G-code, which Strata can't read. Save it as plain G-code.") }
        guard data.count < 2_000_000_000 else { throw Refusal("\(name) is too big to look at.") }
        var r = Reader()
        data.withUnsafeBytes { r.read($0.bindMemory(to: UInt8.self)) }
        return try r.done(name)
    }

    static func named(_ t: String) -> Feature { Reader.feature(t) }

    private struct Reader {
        var points: [PathPoint] = []
        var layers: [Layer] = []
        var at = SIMD3<Double>.zero, e = 0.0, feed = 1500.0
        var relative = false, relativeE = false
        var fan = 0.0, tool = 0, heads: Set<Int> = []
        var feature = Feature.other, width: Double?, height: Double?, saidHeight = false
        /// Whether the file says where layers start. If not, going up does it.
        var marks = false, starts = false
        var seconds = 0.0, said: Double?, used = 0.0, area = 1.75 * 1.75 / 4 * Double.pi
        var maker: String?, bounds = Box.empty, layerStart = 0, layerTime = 0.0, last = -1.0
        var retracted = false, seam = true

        mutating func read(_ b: UnsafeBufferPointer<UInt8>) {
            var i = 0
            let n = b.count
            points.reserveCapacity(min(n / 28, 60_000_000))
            while i < n {
                var end = i
                while end < n, b[end] != 10 { end += 1 }
                line(UnsafeBufferPointer(rebasing: b[i..<end]))
                i = end + 1
            }
        }

        private mutating func line(_ b: UnsafeBufferPointer<UInt8>) {
            var j = 0
            let n = b.count
            while j < n, b[j] == 32 || b[j] == 9 { j += 1 }
            guard j < n else { return }
            if b[j] == 59 { return comment(String(decoding: b[(j + 1)...], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
            func number(_ j: inout Int) -> Double? {
                var v = 0.0, scale = 0.0, negative = false, any = false
                while j < n, b[j] == 32 { j += 1 }
                if j < n, b[j] == 45 || b[j] == 43 { negative = b[j] == 45; j += 1 }
                while j < n {
                    let c = b[j]
                    if c >= 48 && c <= 57 { any = true; if scale == 0 { v = v * 10 + Double(c - 48) } else { v += Double(c - 48) * scale; scale /= 10 } }
                    else if c == 46 && scale == 0 { scale = 0.1 } else { break }
                    j += 1
                }
                return any ? (negative ? -v : v) : nil
            }
            if b[j] & 0xDF == 78 { var k = j + 1; if number(&k) != nil { j = k; while j < n, b[j] == 32 { j += 1 }; guard j < n else { return } } }     // a line number
            let kind = b[j] & 0xDF
            j += 1
            guard kind == 71 || kind == 77 || kind == 84, let code = number(&j) else { return }
            if kind == 84 { if code >= 0, code < 16 { tool = Int(code) }; return }
            var x: Double?, y: Double?, z: Double?, f: Double?, ex: Double?, s: Double?, ci: Double?, cj: Double?, r: Double?, p: Double?
            while j < n, b[j] != 59 {
                let letter = b[j] & 0xDF
                j += 1
                guard letter >= 65 && letter <= 90 else { continue }
                let v = number(&j)
                switch letter {
                case 88: x = v ?? 0; case 89: y = v ?? 0; case 90: z = v ?? 0; case 70: f = v; case 69: ex = v; case 83: s = v; case 73: ci = v; case 74: cj = v; case 82: r = v; case 80: p = v
                default: break
                }
            }
            if kind == 77 {
                switch code {
                case 82: relativeE = false
                case 83: relativeE = true
                case 106: if (p ?? 0) == 0 { fan = min(100, (s ?? 255) / 2.55) }
                case 107: if (p ?? 0) == 0 { fan = 0 }
                case 0, 1, 25, 226, 600, 601: if !points.isEmpty { points[points.count - 1].flags |= PathPoint.pause }
                default: break
                }
                return
            }
            switch code {
            case 90: relative = false; relativeE = false
            case 91: relative = true; relativeE = true
            case 92: if let x { at.x = x }; if let y { at.y = y }; if let z { at.z = z }; if let ex { e = ex }
            case 28:
                let all = x == nil && y == nil && z == nil
                if all || x != nil { at.x = 0 }; if all || y != nil { at.y = 0 }; if all || z != nil { at.z = 0 }
            case 0, 1, 2, 3:
                if let f, f > 0 { feed = f }
                var to = at
                if let x { to.x = relative ? at.x + x : x }; if let y { to.y = relative ? at.y + y : y }; if let z { to.z = relative ? at.z + z : z }
                var pushed = 0.0
                if let ex { pushed = relativeE ? ex : ex - e; e = relativeE ? e + ex : ex }
                if code >= 2 { arc(to, clockwise: code == 2, ci, cj, r, pushed) } else { move(to, pushed) }
            default: break
            }
        }

        /// In short straight pieces, no more than 0.02 mm off.
        private mutating func arc(_ to: SIMD3<Double>, clockwise: Bool, _ i: Double?, _ j: Double?, _ r: Double?, _ pushed: Double) {
            var c = SIMD2(at.x + (i ?? 0), at.y + (j ?? 0))
            if i == nil, j == nil {
                let d = SIMD2(to.x - at.x, to.y - at.y), l = simd_length(d)
                guard let r, l > 1e-6, abs(r) >= l / 2 - 1e-6 else { return move(to, pushed) }
                let h = max(0, r * r - l * l / 4).squareRoot() * (clockwise == (r > 0) ? -1 : 1)
                c = SIMD2((at.x + to.x) / 2, (at.y + to.y) / 2) + SIMD2(-d.y, d.x) / l * h
            }
            let radius = simd_distance(SIMD2(at.x, at.y), c)
            guard radius > 1e-4, radius < 1e5 else { return move(to, pushed) }
            let a = atan2(at.y - c.y, at.x - c.x)
            var turn = atan2(to.y - c.y, to.x - c.x) - a
            if clockwise { if turn >= -1e-9 { turn -= 2 * .pi } } else if turn <= 1e-9 { turn += 2 * .pi }
            let step = 2 * acos(max(0, 1 - 0.02 / radius)), n = max(1, min(720, Int((abs(turn) / max(step, 0.01)).rounded(.up)))), from = at
            for k in 1...n {
                let t = Double(k) / Double(n), q = a + turn * t
                move(k == n ? to : SIMD3(c.x + cos(q) * radius, c.y + sin(q) * radius, from.z + (to.z - from.z) * t), pushed / Double(n))
            }
        }

        private mutating func move(_ to: SIMD3<Double>, _ pushed: Double) {
            let from = at, d = simd_distance(from, to)
            at = to
            guard [to.x, to.y, to.z].allSatisfy({ abs($0) < 1e5 }) else { return }
            let sideways = hypot(to.x - from.x, to.y - from.y)
            used += pushed
            if d < 1e-6 {
                if pushed < 0, !points.isEmpty { points[points.count - 1].flags |= PathPoint.retracts }
                seconds += abs(pushed) / max(0.1, feed / 60); layerTime += abs(pushed) / max(0.1, feed / 60)
                return
            }
            let prints = pushed > 0 && sideways > 1e-6
            if prints {
                if points.isEmpty { points.append(point(from, .travel)) }
                if marks ? starts : (last < 0 || to.z > last + 0.005) { nextLayer(to.z) }
                heads.insert(tool)
            }
            let speed = feed / 60, t = d / max(0.1, speed)
            seconds += t; layerTime += t
            guard prints else { points.append(point(to, .travel)); if pushed < 0 { points[points.count - 1].flags |= PathPoint.retracts }; seam = true; return }
            if !layers.isEmpty { layers[layers.count - 1].z = max(layers[layers.count - 1].z, to.z); bounds.add(to); bounds.add(from) }
            let h = max(0.02, min(2, height ?? 0.2)), across = pushed * area / d / h
            var q = point(to, feature)
            q.flags |= PathPoint.extrudes
            if seam, feature == .outerWall { points[points.count - 1].flags |= PathPoint.seam }
            seam = false
            q.width = UInt16(max(50, min(5000, (width ?? across + h * (1 - .pi / 4)) * 1000))); q.height = UInt16(h * 1000)
            q.flow = UInt16(max(0, min(65535, pushed * area / t * 100)))
            points.append(q)
        }
        private func point(_ p: SIMD3<Double>, _ f: Feature) -> PathPoint {
            PathPoint(x: Float(p.x), y: Float(p.y), z: Float(p.z), feature: f, tool: UInt8(tool), fan: UInt8(fan), speed: UInt16(max(0, min(65535, feed / 6))))
        }
        private mutating func nextLayer(_ z: Double) {
            starts = false
            if !saidHeight { height = last < 0 ? z : z - last > 0.01 && z - last < 1.5 ? z - last : height }
            endLayer()
            layers.append(Layer(z: z, height: height ?? 0.2, firstPoint: layerStart, pointCount: 0, time: 0))
            last = z
        }
        private mutating func endLayer() {
            if layers.isEmpty { layerStart = 0; return }                // what's before the first layer belongs to it
            layers[layers.count - 1].pointCount = points.count - layerStart; layers[layers.count - 1].time = layerTime
            layerStart = points.count; layerTime = 0
        }

        private mutating func comment(_ c: String) {
            guard let first = c.utf8.first, c.utf8.count < 400 else { return }
            // the ones there are many of, first
            func after(_ words: String...) -> String? { for w in words where c.hasPrefix(w) { return String(c.dropFirst(w.count)).trimmingCharacters(in: .whitespaces) }; return nil }
            if let t = after("TYPE:", "FEATURE:") { feature = Self.feature(t.lowercased()); seam = true; return }
            if let v = after("WIDTH:", "LINE_WIDTH:") { width = Double(v); return }
            if let v = after("HEIGHT:", "LAYER_HEIGHT:") { height = Double(v); saidHeight = height != nil; return }
            if c == "LAYER_CHANGE" || c == "CHANGE_LAYER" || c.hasPrefix("LAYER:") {
                // what was printed before the first one is the purge line, not a layer
                if !marks { layers = []; layerStart = 0; last = -1; bounds = .empty }
                marks = true; starts = true; return
            }
            guard first != 90 else { return }
            if maker == nil {
                for w in ["Generated with ", "generated by ", "Sliced by "] where c.hasPrefix(w) { maker = String(c.dropFirst(w.count).prefix { $0 != "," }.prefix(60)).components(separatedBy: " on ")[0] }
                if maker == nil, c.wholeMatch(of: /[A-Z][A-Za-z]+ \d+(\.\d+)+/) != nil { maker = c }            // some only say their name and version
            }
            if let v = after("TIME:"), let s = Double(v) { said = s; return }
            if let r = c.range(of: "total estimated time:") ?? c.range(of: "estimated printing time (normal mode) =") { said = Self.seconds(String(c[r.upperBound...])) ?? said; return }
            if let v = after("filament_diameter =", "filament_diameter:"), let d = Double(v.prefix { $0 != "," && $0 != ";" }), (1...4).contains(d) { area = d * d / 4 * .pi }
        }
        /// 1d 2h 3m 4s
        static func seconds(_ t: String) -> Double? {
            var total = 0.0, any = false, n = ""
            for c in t {
                if c.isNumber || c == "." { n.append(c); continue }
                if let v = Double(n), let k = ["d": 86400.0, "h": 3600, "m": 60, "s": 1][c] { total += v * k; any = true }
                if c == ";" { break }
                if c != " " || !n.isEmpty { n = "" }
            }
            return any ? total : nil
        }
        /// The names other slicers use, too.
        static func feature(_ t: String) -> Feature {
            if t.contains("interface") { return .supportInterface }
            if t.contains("support") { return .support }
            if t.contains("overhang") { return .overhangWall }
            if t.contains("bridge") { return .bridge }
            if t.contains("ironing") { return .ironing }
            if t.contains("gap") { return .gapFill }
            if t.contains("outer wall") || t.contains("wall-outer") || t.contains("external perimeter") { return .outerWall }
            if t.contains("inner wall") || t.contains("wall-inner") || t.contains("perimeter") { return .innerWall }
            if t.contains("top s") { return .topSurface }
            if t.contains("bottom") { return .bottomSurface }
            if t.contains("solid") || t == "skin" { return .solidInfill }
            if t.contains("infill") || t == "fill" { return .infill }
            if t.contains("skirt") || t.contains("brim") { return .skirtBrim }
            return .other
        }

        mutating func done(_ name: String) throws -> ReadGCode {
            endLayer()
            guard !layers.isEmpty, points.count > 1 else { throw Refusal("\(name) has no printing in it.") }
            guard points.count < 100_000_000 else { throw Refusal("\(name) is too big to look at.") }
            let bytes = points.count * MemoryLayout<PathPoint>.stride
            let memory = try SharedMemory.create(name: SharedMemory.uniqueName(), byteCount: bytes)
            SharedMemory.unlink(memory.name)                            // it goes away with the last one who looks at it
            points.withUnsafeBytes { memory.pointer.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
            // slowing down in corners isn't in the moves, so each layer gets its part of what the file says
            if let said, said > 0, seconds > 0 { for i in layers.indices { layers[i].time *= said / seconds } }
            return ReadGCode(name: name, path: ToolPath(memory: memory, count: points.count), layers: layers, time: said ?? seconds, timeIsCounted: said == nil, filament: max(0, used), bounds: bounds, heads: heads, maker: maker)
        }
    }
}
