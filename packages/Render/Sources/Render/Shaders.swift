/// Compiled when the app starts; macOS keeps the result, so it only takes long the first time.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4x4 viewProj;
    float4 eye, right, up;              // the picture's directions on the bed
    float4 bed;                         // width, depth, height, mm per pixel at the middle
    float4 top, bottom;                 // background
    float4 plate, line, lineStrong, edge;
    float4 bad;
    float4 shadow;                      // where the shadow picture lies: x, y, 1 / width, 1 / height
    float4 look;                        // shadow strength, dark theme
};
struct Item { float4x4 model; float4 color; float4 flags; };     // flags: check the print area, mirrored, painted, how much of the selection color
struct Side { float4 plane; };

// ── background ──
struct BackOut { float4 pos [[position]]; float2 uv; };
vertex BackOut back_vertex(uint i [[vertex_id]]) {
    BackOut o; o.uv = float2((i << 1) & 2, i & 2); o.pos = float4(o.uv * 2 - 1, 0, 1); return o;
}
fragment half4 back_fragment(BackOut in [[stage_in]], constant Frame &f [[buffer(0)]]) {
    float n = fract(sin(dot(in.pos.xy, float2(12.9898, 78.233))) * 43758.5453) - .5;        // hides the bands a soft gradient gets
    return half4(half3(mix(f.bottom.rgb, f.top.rgb, smoothstep(0., 1., in.uv.y))) + half(n / 600), 1);
}

// ── models ──
struct MeshOut { float4 pos [[position]]; float3 world; };
vertex MeshOut mesh_vertex(uint i [[vertex_id]], const device packed_float3 *p [[buffer(0)]], constant Frame &f [[buffer(1)]], constant Item &m [[buffer(2)]]) {
    MeshOut o; float4 w = m.model * float4(p[i], 1); o.world = w.xyz; o.pos = f.viewProj * w; return o;
}
fragment half4 mesh_fragment(MeshOut in [[stage_in]], uint tri [[primitive_id]], const device packed_float3 *p [[buffer(0)]], constant Frame &f [[buffer(1)]],
                             constant Item &m [[buffer(2)]], const device uint *ix [[buffer(3)]], constant Side &side [[buffer(4)]],
                             const device uchar *paint [[buffer(5)]], constant float4 *palette [[buffer(6)]]) {
    float3x3 turn = float3x3(m.model[0].xyz, m.model[1].xyz, m.model[2].xyz);
    float3 a = p[ix[tri * 3]], b = p[ix[tri * 3 + 1]], c = p[ix[tri * 3 + 2]];
    float3 raw = cross(turn * (b - a), turn * (c - a)), toEye = normalize(f.eye.xyz - in.world);
    float3 n = normalize(raw + 1e-20);
    if (dot(n, toEye) < 0) n = -n;                                                          // holes and flipped triangles still look solid
    float3 base = m.color.rgb;
    if (m.flags.z > 0) {                                                                    // painted: palette[16] is the selection color
        uchar v = paint[tri];
        if (v > 0) base = mix(palette[min(int(v), 16) - 1].rgb, palette[16].rgb, m.flags.w);
    }
    if (side.plane.w > 0) {                                                                 // the side that would go down
        float3 s = normalize(raw * m.flags.y + 1e-20);
        if (dot(s, side.plane.xyz) > .9995) base = mix(base, float3(1), .55);
    }
    if (m.flags.x > 0) {
        float e = .01;
        bool out = in.world.x < -e || in.world.y < -e || in.world.z < -e || in.world.x > f.bed.x + e || in.world.y > f.bed.y + e || in.world.z > f.bed.z + e;
        if (out) base = mix(f.bad.rgb, f.bad.rgb * .6, step(.5, fract((in.pos.x + in.pos.y) / 14)));
    }
    float3 key = normalize(f.up.xyz * .75 - f.right.xyz * .55 + toEye * .8), fill = normalize(f.right.xyz * .9 + toEye * .5);
    float sky = n.z * .5 + .5;
    float light = .26 + .16 * sky + .62 * saturate(dot(n, key)) + .14 * saturate(dot(n, fill));
    float shine = pow(saturate(dot(n, normalize(key + toEye))), 28) * .10;
    return half4(half3(base * light + shine), half(m.color.a));
}

// ── the shadow on the bed, drawn from below into a small picture ──
struct ShadowOut { float4 pos [[position]]; float z; };
vertex ShadowOut shadow_vertex(uint i [[vertex_id]], const device packed_float3 *p [[buffer(0)]], constant Frame &f [[buffer(1)]], constant Item &m [[buffer(2)]]) {
    float4 w = m.model * float4(p[i], 1);
    float2 at = (w.xy - f.shadow.xy) * f.shadow.zw * 2 - 1;
    ShadowOut o; o.pos = float4(at.x, -at.y, .5, 1); o.z = w.z; return o;                   // a picture's first row is its top
}
fragment half4 shadow_fragment(ShadowOut in [[stage_in]]) { return half4(half(exp(-max(in.z, 0.f) / 25))); }

// ── the bed ──
struct BedOut { float4 pos [[position]]; float2 at; };
vertex BedOut bed_vertex(uint i [[vertex_id]], constant Frame &f [[buffer(0)]]) {
    float2 c = float2(i & 1, i >> 1), at = mix(float2(-4), f.bed.xy + 4, c);
    BedOut o; o.at = at; o.pos = f.viewProj * float4(at, -.03, 1); return o;
}
float grid(float2 at, float step, float width) {
    float2 w = fwidth(at), d = abs(fract(at / step + .5) - .5) * step, l = saturate((width * w + w * .5 - d) / w);
    float fade = saturate(1.6 - max(w.x, w.y) * 5 / step);                                  // too far away to tell lines apart
    return max(l.x, l.y) * fade;
}
fragment half4 bed_fragment(BedOut in [[stage_in]], constant Frame &f [[buffer(0)]], texture2d<half> shade [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float2 half_ = f.bed.xy * .5, q = abs(in.at - half_) - half_ - 4 + 5;                   // a plate with round corners, 4 mm bigger than the print area
    float away = length(max(q, 0)) + min(max(q.x, q.y), 0.f) - 5, w = max(fwidth(away), 1e-5), cover = saturate(.5 - away / w);
    if (cover <= 0) discard_fragment();
    bool inside = all(in.at >= -fwidth(in.at)) && all(in.at <= f.bed.xy + fwidth(in.at));
    float3 c = f.plate.rgb;
    if (inside) {
        c = mix(c, f.line.rgb, grid(in.at, 10, .45) * f.line.a);
        c = mix(c, f.lineStrong.rgb, grid(in.at, 50, .6) * f.lineStrong.a);
    }
    float2 e = min(abs(in.at), abs(in.at - f.bed.xy)), ew = fwidth(in.at);
    bool2 along = bool2(in.at.y >= 0 && in.at.y <= f.bed.y, in.at.x >= 0 && in.at.x <= f.bed.x);
    float border = max(along.x ? saturate(1.1 - e.x / ew.x) : 0, along.y ? saturate(1.1 - e.y / ew.y) : 0);
    c = mix(c, f.edge.rgb, border * f.edge.a);
    c *= 1 - f.look.x * float(shade.sample(s, (in.at - f.shadow.xy) * f.shadow.zw).r);
    bool below = f.eye.z < 0;                                                               // from below you look through it
    return half4(half3(c), half(cover * (below ? .35 : 1)));
}

// ── words and marks on the bed ──
struct LabelItem { float4 rect; float4 color; };
struct LabelOut { float4 pos [[position]]; float2 uv; };
vertex LabelOut label_vertex(uint i [[vertex_id]], constant Frame &f [[buffer(0)]], constant LabelItem &l [[buffer(1)]]) {
    float2 c = float2(i & 1, i >> 1);
    LabelOut o; o.uv = float2(c.x, 1 - c.y); o.pos = f.viewProj * float4(l.rect.xy + c * l.rect.zw, -.02, 1); return o;
}
fragment half4 label_fragment(LabelOut in [[stage_in]], constant LabelItem &l [[buffer(1)]], texture2d<half> t [[texture(0)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(8));
    return half4(half3(l.color.rgb), half(l.color.a) * t.sample(s, in.uv).r);
}

// ── handles and plain lines ──
struct SolidOut { float4 pos [[position]]; float3 normal; float3 world; };
vertex SolidOut solid_vertex(uint i [[vertex_id]], const device packed_float3 *p [[buffer(0)]], constant Frame &f [[buffer(1)]], constant Item &m [[buffer(2)]], const device packed_float3 *n [[buffer(3)]]) {
    SolidOut o; float4 w = m.model * float4(p[i], 1); o.world = w.xyz; o.pos = f.viewProj * w;
    o.normal = float3x3(m.model[0].xyz, m.model[1].xyz, m.model[2].xyz) * float3(n[i]); return o;
}
fragment half4 solid_fragment(SolidOut in [[stage_in]], constant Frame &f [[buffer(1)]], constant Item &m [[buffer(2)]]) {
    float3 toEye = normalize(f.eye.xyz - in.world);
    float l = .62 + .42 * saturate(dot(normalize(in.normal), normalize(toEye + f.up.xyz * .5)));
    return half4(half3(m.color.rgb * l), half(m.color.a));
}
vertex float4 line_vertex(uint i [[vertex_id]], const device packed_float3 *p [[buffer(0)]], constant Frame &f [[buffer(1)]]) { return f.viewProj * float4(p[i], 1); }
fragment half4 line_fragment(constant Item &m [[buffer(2)]]) { return half4(m.color); }
"""
