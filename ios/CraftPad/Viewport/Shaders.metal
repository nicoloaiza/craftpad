#include <metal_stdlib>
using namespace metal;

struct Vertex {
    packed_float3 position;
    packed_float3 normal;
    float face;          // B-rep face index, for the selection highlight
};

struct Uniforms {
    float4x4 viewProjection;
    float4 eye;          // xyz: camera position
    float4 color;        // body colour, alpha = opacity
    float4 highlight;    // selection colour
    float4 clip;         // Vista de sección: only where dot(xyz, p) <= w is drawn
    float depthBias;      // pulls lines in front of the faces they lie on
    uint selectedCount;   // how many picked face ids are in the buffer below
};

struct ShadedOut {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float selected;
};

vertex ShadedOut body_vertex(const device Vertex *vertices [[buffer(0)]],
                             constant Uniforms &u [[buffer(1)]],
                             constant uint *selectedFaces [[buffer(2)]],
                             uint vid [[vertex_id]]) {
    Vertex v = vertices[vid];
    ShadedOut out;
    float3 p = float3(v.position);
    out.position = u.viewProjection * float4(p, 1);
    out.world = p;
    out.normal = float3(v.normal);
    bool hit = false;
    for (uint i = 0; i < u.selectedCount; ++i) {
        if (abs(v.face - float(selectedFaces[i])) < 0.5) {
            hit = true;
            break;
        }
    }
    out.selected = hit ? 1.0 : 0.0;
    return out;
}

fragment float4 body_fragment(ShadedOut in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                              bool front [[front_facing]]) {
    if (dot(u.clip.xyz, in.world) > u.clip.w) { discard_fragment(); }
    float3 n = normalize(in.normal);
    float3 toEye = normalize(u.eye.xyz - in.world);
    if (dot(n, toEye) < 0) { n = -n; }
    // A headlight plus a fixed key light from above: every face the camera sees is lit, and
    // faces at different angles stay apart.
    float3 key = normalize(float3(0.4, 0.3, 1.0));
    float diffuse = 0.55 * max(dot(n, toEye), 0.0) + 0.35 * max(dot(n, key), 0.0) + 0.18;
    float3 h = normalize(toEye + key);
    float specular = 0.18 * pow(max(dot(n, h), 0.0), 48.0);
    float3 base = mix(u.color.rgb, u.highlight.rgb, in.selected * 0.65);
    return float4(base * diffuse + specular, u.color.a);
}

struct LineVertex {
    packed_float3 position;
};

struct LineOut {
    float4 position [[position]];
    float3 world;
};

vertex LineOut line_vertex(const device LineVertex *vertices [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]],
                           uint vid [[vertex_id]]) {
    LineOut out;
    float4 clip = u.viewProjection * float4(float3(vertices[vid].position), 1);
    clip.z -= u.depthBias * clip.w;
    out.position = clip;
    out.world = float3(vertices[vid].position);
    return out;
}

fragment float4 line_fragment(LineOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    if (dot(u.clip.xyz, in.world) > u.clip.w) { discard_fragment(); }
    return u.color;
}

/// Vista de sección: the cut through a body, its colour crossed by diagonal hatching.
fragment float4 cap_fragment(LineOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float stripe = fmod(in.position.x + in.position.y, 22.0);
    return stripe < 4.0 ? u.highlight : u.color;
}

// Imágenes de referencia: a picture on a quad, see-through by its opacity.
struct ImageVertex {
    packed_float3 position;
    packed_float2 uv;
};

struct ImageOut {
    float4 position [[position]];
    float3 world;
    float2 uv;
};

vertex ImageOut image_vertex(const device ImageVertex *vertices [[buffer(0)]],
                             constant Uniforms &u [[buffer(1)]],
                             uint vid [[vertex_id]]) {
    ImageVertex v = vertices[vid];
    ImageOut out;
    float3 p = float3(v.position);
    out.position = u.viewProjection * float4(p, 1);
    out.position.z -= u.depthBias * out.position.w;
    out.world = p;
    out.uv = float2(v.uv);
    return out;
}

fragment float4 image_fragment(ImageOut in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                               texture2d<float> picture [[texture(0)]]) {
    if (dot(u.clip.xyz, in.world) > u.clip.w) { discard_fragment(); }
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float4 c = picture.sample(s, in.uv);
    return float4(c.rgb, c.a * u.color.a);
}
