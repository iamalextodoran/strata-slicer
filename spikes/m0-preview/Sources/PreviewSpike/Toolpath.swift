import Foundation
import simd

/// One toolpath point, 24 bytes. The line from the previous point to this one is drawn when `flags & 1`.
struct PathPoint {
    var x: Float, y: Float, z: Float
    var width: UInt16, height: UInt16            // µm
    var type: UInt8, flags: UInt8, tool: UInt8, fan: UInt8
    var speed: UInt16, flow: UInt16              // 0.1 mm/s, 0.01 mm³/s
}

struct Toolpath {
    var points: [PathPoint] = []
    var layerStart: [Int] = []                   // first point of each layer
    var min = SIMD3<Float>(repeating: .infinity), max = SIMD3<Float>(repeating: -.infinity)
}

/// Just enough of a G-code reader for Orca's output (relative E). Strata gets toolpaths from the engine instead.
func loadGcode(_ url: URL) throws -> Toolpath {
    let data = try Data(contentsOf: url, options: .alwaysMapped)
    var path = Toolpath(); path.points.reserveCapacity(data.count / 24)
    let types = ["Outer wall": 1, "Inner wall": 2, "Sparse infill": 3, "Internal solid infill": 4, "Top surface": 5,
                 "Bottom surface": 6, "Bridge": 7, "Support": 8, "Support interface": 9, "Support transition": 9]
    var x: Float = 0, y: Float = 0, z: Float = 0, f: Float = 0, width: Float = 0.42, height: Float = 0.2, type: UInt8 = 0
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        let b = raw.bindMemory(to: UInt8.self), n = b.count
        var i = 0
        func number(_ p: inout Int) -> Float {
            var sign: Float = 1, v: Float = 0
            if p < n, b[p] == 45 { sign = -1; p += 1 }
            while p < n, b[p] >= 48, b[p] <= 57 { v = v * 10 + Float(b[p] - 48); p += 1 }
            if p < n, b[p] == 46 { p += 1; var s: Float = 0.1; while p < n, b[p] >= 48, b[p] <= 57 { v += Float(b[p] - 48) * s; s *= 0.1; p += 1 } }
            return sign * v
        }
        while i < n {
            var end = i; while end < n, b[end] != 10 { end += 1 }
            if b[i] == 59 {
                let text = String(decoding: UnsafeBufferPointer(rebasing: b[i..<Swift.min(end, i + 48)]), as: UTF8.self)
                if text.hasPrefix(";LAYER_CHANGE") { path.layerStart.append(path.points.count) }
                else if text.hasPrefix(";TYPE:") { type = UInt8(types[String(text.dropFirst(6))] ?? 0) }
                else if text.hasPrefix(";WIDTH:") { width = Float(text.dropFirst(7)) ?? width }
                else if text.hasPrefix(";HEIGHT:") { height = Float(text.dropFirst(8)) ?? height }
            } else if b[i] == 71, i + 2 < end, b[i + 1] == 48 || b[i + 1] == 49, b[i + 2] == 32 {
                var p = i + 3, e: Float = 0, moved = false
                while p < end {
                    let c = b[p]; p += 1
                    switch c {
                    case 88: x = number(&p); moved = true
                    case 89: y = number(&p); moved = true
                    case 90: z = number(&p); moved = true
                    case 69: e = number(&p)
                    case 70: f = number(&p) / 60
                    case 59: p = end
                    default: break
                    }
                }
                if moved, !path.layerStart.isEmpty {
                    let on = e > 0
                    path.points.append(PathPoint(x: x, y: y, z: z, width: UInt16(width * 1000), height: UInt16(height * 1000), type: type,
                                                 flags: on ? 1 : 0, tool: 0, fan: 0, speed: UInt16(Swift.min(6000, f * 10)), flow: UInt16(Swift.min(60000, f * width * height * 100))))
                    if on { let q = SIMD3(x, y, z); path.min = simd_min(path.min, q); path.max = simd_max(path.max, q) }
                }
            }
            i = end + 1
        }
    }
    return path
}

/// Copies side by side, layer by layer (as a slicer would print them), until there are at least `count` points.
func grow(_ path: Toolpath, to count: Int) -> Toolpath {
    let copies = Int((Double(count) / Double(path.points.count)).rounded(.up))
    if copies <= 1 { return path }
    var out = Toolpath(); out.points.reserveCapacity(path.points.count * copies)
    let step = path.max.x - path.min.x + 4
    for l in path.layerStart.indices {
        out.layerStart.append(out.points.count)
        let end = l + 1 < path.layerStart.count ? path.layerStart[l + 1] : path.points.count
        for c in 0..<copies {
            for k in path.layerStart[l]..<end {
                var p = path.points[k]; p.x += Float(c) * step
                if k == path.layerStart[l] { p.flags = 0 }
                out.points.append(p)
            }
        }
    }
    out.min = path.min; out.max = path.max; out.max.x += Float(copies - 1) * step
    return out
}
