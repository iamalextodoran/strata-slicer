import Metal
import simd

struct Uniforms { var viewProj: simd_float4x4; var eye: SIMD3<Float>; var mode: UInt32; var lodWidth: Float; var pad: SIMD3<Float> = .zero }

let shader = """
#include <metal_stdlib>
using namespace metal;
struct Point { packed_float3 pos; ushort width, height; uchar type, flags, tool, fan; ushort speed, flow; };
struct Uniforms { float4x4 viewProj; float3 eye; uint mode; float lodWidth; float3 pad; };
struct V { float4 pos [[position]]; float t; half3 color; float3 side, toEye; };

constant half3 palette[10] = { {.6,.6,.6}, {1,.45,.1}, {1,.72,.3}, {.75,.25,.2}, {.6,.35,.75}, {.9,.25,.35}, {.35,.6,.9}, {.3,.5,.95}, {.45,.75,.9}, {.3,.6,.75} };

vertex V path_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], const device Point *p [[buffer(0)]], constant Uniforms &u [[buffer(1)]], const device uint *lines [[buffer(2)]]) {
    uint seg = lines[inst];
    const device Point &b = p[seg + 1];
    V o;
    float3 A = float3(p[seg].pos), B = float3(b.pos);
    float w = b.width * 0.0005, h = b.height * 0.0005;                  // half sizes, mm
    float3 d = B - A; float len = length(d); d = len > 1e-5 ? d / len : float3(1, 0, 0);
    bool end = vid & 1; float t = (vid & 2) ? 1 : -1;
    float3 c = (end ? B + d * w * .6 : A - d * w * .6); c.z -= h;
    float3 eye = normalize(u.eye - c), side = normalize(cross(d, eye));
    // how wide the flattened tube looks from here
    float3 flat_ = normalize(float3(-d.y, d.x, 0) + 1e-6);
    float r = length(float2(w * dot(side, flat_), h * side.z));
    o.pos = u.viewProj * float4(c + side * t * r, 1);
    o.t = t; o.side = side; o.toEye = eye;
    o.color = u.mode == 0 ? palette[min(b.type, uchar(9))] : half3(mix(float3(.2, .4, 1), float3(1, .3, .1), saturate(b.speed / 2000.0)));
    return o;
}
fragment half4 path_fragment(V in [[stage_in]]) {
    float3 n = normalize(in.side * in.t + in.toEye * sqrt(max(0.0, 1 - in.t * in.t)));
    float l = .35 + .65 * saturate(dot(n, normalize(float3(.4, -.5, .8))));
    return half4(in.color * half(l), 1);
}
"""

final class Renderer {
    let device: MTLDevice, queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState
    let path: Toolpath, buffer: MTLBuffer
    /// Which lines to draw, by layer. `all` has every printed line. `skin` leaves out what the outside hides: inner walls and infill.
    struct Lines { var buffer: MTLBuffer; var layerStart: [Int] }
    let all: Lines, skin: Lines
    /// Full detail for the newest layers, where you look into the print; only the outside below. Same picture, far fewer lines.
    var fullLayers = 25, useSkin = true
    static let samples = 4
    var yaw: Float = 0.7, pitch: Float = 0.5, zoom: Float = 1, layers: Range<Int>, mode: UInt32 = 0
    var pan = SIMD2<Float>.zero

    init(path: Toolpath) throws {
        device = MTLCreateSystemDefaultDevice()!; queue = device.makeCommandQueue()!
        self.path = path; layers = 0..<path.layerStart.count
        buffer = path.points.withUnsafeBytes { [device] in device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
        let lines: ((PathPoint) -> Bool) -> Lines = { [device] keep in
            var ids: [UInt32] = [], starts: [Int] = []; ids.reserveCapacity(path.points.count)
            for l in path.layerStart.indices {
                starts.append(ids.count)
                let end = l + 1 < path.layerStart.count ? path.layerStart[l + 1] : path.points.count
                for k in max(1, path.layerStart[l])..<max(1, end) where path.points[k].flags & 1 != 0 && keep(path.points[k]) { ids.append(UInt32(k - 1)) }
            }
            starts.append(ids.count)
            return Lines(buffer: device.makeBuffer(bytes: ids, length: max(4, ids.count * 4), options: .storageModeShared)!, layerStart: starts)
        }
        all = lines { _ in true }
        skin = lines { ![2, 3, 4].contains($0.type) }
        let lib = try device.makeLibrary(source: shader, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "path_vertex"); d.fragmentFunction = lib.makeFunction(name: "path_fragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb; d.depthAttachmentPixelFormat = .depth32Float; d.rasterSampleCount = Self.samples
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        let ds = MTLDepthStencilDescriptor(); ds.depthCompareFunction = .greater; ds.isDepthWriteEnabled = true
        depth = device.makeDepthStencilState(descriptor: ds)!
    }

    func uniforms(aspect: Float) -> Uniforms {
        let size = path.max - path.min, radius = length(size) * 0.5
        let center = (path.max + path.min) * 0.5 + SIMD3(pan.x, pan.y, 0)
        let fov: Float = 0.6, dist = radius / tan(fov / 2) * 1.05 / zoom
        let dir = SIMD3(cos(pitch) * sin(yaw), -cos(pitch) * cos(yaw), sin(pitch)), eye = center + dir * dist
        let f = -dir, s = normalize(cross(f, SIMD3(0, 0, 1))), up = cross(s, f)
        let view = simd_float4x4(rows: [SIMD4(s, -dot(s, eye)), SIMD4(up, -dot(up, eye)), SIMD4(-f, dot(f, eye)), SIMD4(0, 0, 0, 1)])
        let ys = 1 / tan(fov / 2), near = Swift.max(0.5, dist - radius * 3)          // reversed depth, infinite far plane
        let proj = simd_float4x4(rows: [SIMD4(ys / aspect, 0, 0, 0), SIMD4(0, ys, 0, 0), SIMD4(0, 0, 0, near), SIMD4(0, 0, -1, 0)])
        return Uniforms(viewProj: proj * view, eye: eye, mode: mode, lodWidth: 0)
    }

    func encode(_ cb: MTLCommandBuffer, _ pass: MTLRenderPassDescriptor, aspect: Float) {
        let e = cb.makeRenderCommandEncoder(descriptor: pass)!
        var u = uniforms(aspect: aspect)
        e.setRenderPipelineState(pipeline); e.setDepthStencilState(depth)
        e.setVertexBuffer(buffer, offset: 0, index: 0); e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        func draw(_ l: Lines, _ r: Range<Int>) {
            let first = l.layerStart[r.lowerBound], count = l.layerStart[r.upperBound] - first
            if count > 0 { e.setVertexBuffer(l.buffer, offset: first * 4, index: 2); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count) }
        }
        // top down, so hidden lines are rejected early
        let cut = useSkin ? max(layers.lowerBound, layers.upperBound - fullLayers) : layers.lowerBound
        draw(all, cut..<layers.upperBound)
        let low = min(cut, layers.lowerBound == 0 ? 0 : layers.lowerBound + 5)     // cut open from below: full detail there too
        if cut > low { draw(skin, low..<cut) }
        if low > layers.lowerBound { draw(all, layers.lowerBound..<low) }
        e.endEncoding()
    }
}
