import EngineKit
import Foundation
import Metal
import simd

/// A sliced print, ready for the graphics chip. The points are the ones the engine wrote: nothing is copied. Make it away from the main thread.
public final class PathDrawing: @unchecked Sendable {
    public let path: ToolPath
    public let layers: [Layer]
    /// Lowest and highest value of each thing the colors can show, in mm/s, mm³/s, % and s.
    public let ranges: [PathColor: ClosedRange<Double>]
    /// Print time and plastic of each kind of line. The time leaves out speeding up and slowing down.
    public struct Share: Sendable, Equatable { public var feature: Feature, seconds: Double, volume: Double }
    public let shares: [Share]

    let points: MTLBuffer
    /// Numbers of the points where a line starts, layer by layer.
    struct Lines { let buffer: MTLBuffer, starts: [Int]; var count: Int { starts.last ?? 0 } }
    let all: Lines, travels: Lines
    /// For deep inside big prints: inner walls and infill only from every fourth layer, drawn four times as high.
    let skin: Lines?
    let layerStarts: MTLBuffer, layerTimes: MTLBuffer

    /// Below this many lines everything is drawn, every time.
    public static let big = 1_200_000
    /// Layers under the top one that are always complete, because you look into the print there.
    static let open = 40, coarse = 4

    public init?(_ path: ToolPath, layers: [Layer], device: MTLDevice, big: Int = PathDrawing.big) {
        self.path = path; self.layers = layers
        let bytes = path.count * MemoryLayout<PathPoint>.stride, page = Int(getpagesize())
        guard path.count > 1, !layers.isEmpty, path.count < Int(UInt32.max) else { return nil }
        guard let p = device.makeBuffer(bytesNoCopy: path.memory.pointer, length: (bytes + page - 1) / page * page, options: .storageModeShared, deallocator: nil)
            ?? device.makeBuffer(bytes: path.memory.pointer, length: bytes, options: .storageModeShared) else { return nil }
        points = p

        let hidden = Set([Feature.innerWall, .infill, .solidInfill].map(\.rawValue))
        var lines: [UInt32] = [], moves: [UInt32] = [], outside: [UInt32] = [], s1 = [0], s2 = [0], s3 = [0]
        lines.reserveCapacity(path.count); moves.reserveCapacity(path.count / 6); outside.reserveCapacity(path.count / 2)
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: 0)
        var seconds = [Double](repeating: 0, count: 256), volume = seconds
        path.withPoints { p in
            for (i, l) in layers.enumerated() {
                let keep = i % Self.coarse == Self.coarse - 1
                for k in max(1, l.firstPoint)..<max(1, min(p.count, l.firstPoint + l.pointCount)) {
                    let b = p[k]
                    guard b.extrudes else { moves.append(UInt32(k - 1)); continue }
                    lines.append(UInt32(k - 1))
                    if keep || !hidden.contains(b.feature) { outside.append(UInt32(k - 1)) }
                    let a = p[k - 1], d = simd_length(SIMD3(b.x - a.x, b.y - a.y, b.z - a.z)), speed = Float(b.speed) / 10
                    if speed > 0 { let t = Double(d / speed), f = Int(b.feature); seconds[f] += t; volume[f] += t * Double(b.flow) / 100 }
                    let v = SIMD3(speed, Float(b.flow) / 100, Float(b.fan))
                    low = simd_min(low, v); high = simd_max(high, v)
                }
                s1.append(lines.count); s2.append(moves.count); s3.append(outside.count)
            }
        }
        func buffer<T>(_ v: [T]) -> MTLBuffer? { v.withUnsafeBytes { $0.isEmpty ? device.makeBuffer(length: 16) : device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) } }
        guard !lines.isEmpty, let a = buffer(lines), let t = buffer(moves), let starts = buffer(layers.map { UInt32($0.firstPoint) }), let times = buffer(layers.map { Float($0.time) }) else { return nil }
        all = Lines(buffer: a, starts: s1); travels = Lines(buffer: t, starts: s2)
        skin = lines.count > big ? buffer(outside).map { Lines(buffer: $0, starts: s3) } : nil
        layerStarts = starts; layerTimes = times
        func range(_ i: Int) -> ClosedRange<Double> { Double(low[i])...Double(max(low[i], high[i])) }
        let time = layers.map(\.time)
        ranges = [.speed: range(0), .flow: range(1), .fan: 0...100, .layerTime: time.min()!...time.max()!]
        shares = Feature.allCases.compactMap { f in let i = Int(f.rawValue); return seconds[i] > 0 ? Share(feature: f, seconds: seconds[i], volume: volume[i]) : nil }
    }

    /// The part of `lines` that belongs to these layers, up to this many points of the top one.
    func span(_ lines: Lines, _ r: Range<Int>, points limit: Int? = nil) -> Range<Int> {
        guard !r.isEmpty else { return 0..<0 }
        let from = lines.starts[r.lowerBound]; var to = lines.starts[r.upperBound]
        if let limit {
            let last = UInt32(layers[r.upperBound - 1].firstPoint + limit), ids = lines.buffer.contents().assumingMemoryBound(to: UInt32.self)
            var a = lines.starts[r.upperBound - 1], b = to
            while a < b { let m = (a + b) / 2; if ids[m] + 1 < last { a = m + 1 } else { b = m } }
            to = a
        }
        return from..<max(from, to)
    }
    /// Where the nozzle is after this many points of a layer.
    public func nozzle(layer: Int, points: Int) -> SIMD3<Double>? {
        let l = layers[layer], i = l.firstPoint + max(0, min(l.pointCount, points) - 1)
        return path.withPoints { p in i < p.count ? SIMD3(Double(p[i].x), Double(p[i].y), Double(p[i].z)) : nil }
    }
}

/// What to show of a sliced print.
public struct PathView: Sendable {
    public var drawing: PathDrawing
    /// From 0.
    public var layers: Range<Int>
    /// Only this many points of the top layer. nil for all of it.
    public var points: Int?
    public var color = PathColor.type
    public var hidden: Set<Feature> = []
    public var travels = false
    /// The filaments' colors, in head order, for coloring by filament.
    public var palette: [RGBA] = []
    public init(drawing: PathDrawing, layers: Range<Int>? = nil, points: Int? = nil, color: PathColor = .type, hidden: Set<Feature> = [], travels: Bool = false, palette: [RGBA] = []) {
        self.drawing = drawing; self.points = points; self.color = color; self.hidden = hidden; self.travels = travels; self.palette = palette
        let n = drawing.layers.count
        self.layers = (layers ?? 0..<n).clamped(to: 0..<n)
    }
    /// Blue to red, for everything but the kind of line.
    public static let scale: [UInt32] = [0x3B5BDB, 0x22A7D6, 0x2FBF71, 0xF2C230, 0xE8453C]
}

let pathSource = """

// ── the printed lines ──
// Each is one flat strip that always faces you, lit as if it were round.
struct PathPoint { packed_float3 at; ushort width, height; uchar kind, flags, tool, fan; ushort speed, flow; };
struct PathLook { uint mode, hidden, layers, thin; float low, high, tall; float4 kinds[15]; float4 scale[5]; float4 tools[16]; };
struct PathOut { float4 pos [[position]]; float t; half3 color; float3 side, toEye; };

vertex PathOut path_vertex(uint i [[vertex_id]], uint n [[instance_id]], const device PathPoint *p [[buffer(0)]], constant Frame &f [[buffer(1)]], const device uint *lines [[buffer(2)]],
                           constant PathLook &k [[buffer(3)]], const device uint *starts [[buffer(4)]], const device float *times [[buffer(5)]]) {
    uint line = lines[n];
    const device PathPoint &b = p[line + 1];
    PathOut o;
    uint kind = min(uint(b.kind), 14u);
    if (k.hidden >> kind & 1) { o.pos = float4(2, 2, 2, 1); o.t = 0; o.color = 0; o.side = 0; o.toEye = 0; return o; }
    float3 A = p[line].at, B = b.at, d = B - A;
    float len = length(d); d = len > 1e-5 ? d / len : float3(1, 0, 0);
    bool end = i & 1; float t = (i & 2) ? 1 : -1;
    float w = b.width * .0005, h = b.height * .0005;                                        // half of each, in mm
    if (k.tall > 1 && kind >= 2 && kind <= 4) h *= k.tall;                                  // inner walls and infill
    if (k.thin) w = h = 0;
    float3 c = end ? B + d * w * .6 : A - d * w * .6; c.z -= h;                             // the nozzle is at the top of the line
    float3 eye = normalize(f.eye.xyz - c), side = normalize(cross(d, eye) + 1e-9);
    float3 across = normalize(float3(-d.y, d.x, 0) + 1e-6);
    float r = length(float2(w * dot(side, across), h * side.z));
    float pixel = f.bed.w * f.right.w * length(f.eye.xyz - c);
    r = max(r, pixel * (k.thin ? .7 : .5));                                                 // never thinner than a pixel, or it would flicker
    o.pos = f.viewProj * float4(c + side * t * r, 1);
    o.t = t; o.side = side; o.toEye = eye;
    if (k.thin) { o.color = half3(k.kinds[0].rgb); return o; }
    if (k.mode == 0) { o.color = half3(k.kinds[kind].rgb); return o; }
    if (k.mode == 5) { o.color = kind == 0 ? half3(k.kinds[0].rgb) : half3(k.tools[min(uint(b.tool), 15u)].rgb); return o; }
    float v = b.speed * .1;
    if (k.mode == 2) v = b.flow * .01;
    if (k.mode == 3) v = b.fan;
    if (k.mode == 4) {
        uint lo = 0, hi = k.layers;
        while (lo + 1 < hi) { uint m = (lo + hi) / 2; if (starts[m] <= line + 1) lo = m; else hi = m; }
        v = times[lo];
    }
    float s = saturate((v - k.low) / max(k.high - k.low, 1e-4)) * 4;
    uint a = min(uint(s), 3u);
    o.color = half3(mix(k.scale[a].rgb, k.scale[a + 1].rgb, s - a));
    return o;
}
fragment half4 path_fragment(PathOut in [[stage_in]], constant Frame &f [[buffer(1)]], constant PathLook &k [[buffer(3)]]) {
    if (k.thin) return half4(in.color, 1);
    float3 n = normalize(in.side * in.t + in.toEye * sqrt(max(0., 1 - in.t * in.t)));
    float3 key = normalize(f.up.xyz * .75 - f.right.xyz * .55 + in.toEye * .8);
    float l = .30 + .14 * (n.z * .5 + .5) + .66 * saturate(dot(n, key));
    return half4(in.color * half(l), 1);
}
"""
struct PathLook {
    var mode: UInt32 = 0, hidden: UInt32 = 0, layers: UInt32 = 0, thin: UInt32 = 0, low: Float = 0, high: Float = 0, tall: Float = 1, pad: Float = 0
    var kinds: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    var scale: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    var tools: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

    init(_ v: PathView) {
        let k = Feature.allCases.map { RGBA($0.color.hex).linear }, s = PathView.scale.map { RGBA($0).linear }
        kinds = (k[0], k[1], k[2], k[3], k[4], k[5], k[6], k[7], k[8], k[9], k[10], k[11], k[12], k[13], k[14]); scale = (s[0], s[1], s[2], s[3], s[4])
        let t = (0..<16).map { i in i < v.palette.count ? v.palette[i].linear : RGBA(PathView.scale[i % 5]).linear }
        tools = (t[0], t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8], t[9], t[10], t[11], t[12], t[13], t[14], t[15])
        mode = switch v.color { case .type: 0; case .speed: 1; case .flow: 2; case .fan: 3; case .layerTime: 4; case .filament: 5 }
        hidden = v.hidden.reduce(0) { $0 | 1 << UInt32($1.rawValue) }
        layers = UInt32(v.drawing.layers.count)
        if let r = v.drawing.ranges[v.color] { low = Float(r.lowerBound); high = Float(r.upperBound) }
    }
}
