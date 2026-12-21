#include <metal_stdlib>
using namespace metal;

// Matches SmolVertex in Core/include/smolstep/blob.h (28-byte stride).
struct VertexIn {
    packed_float3 position;
    packed_float3 normal;
    uchar4 color;
};

// Matches FrameUniforms and NodeUniforms in Renderer.swift.
struct FrameUniforms {
    float4x4 viewProjection;
    float4 lightDirection;  // world space, towards the light
    float4 defaultColor;
    float4 edgeColor;
    float4 sectionPlane;    // keep points where dot(xyz, p) + w >= 0; xyz = 0 disables
    float4 sectionColor;
};

struct NodeUniforms {
    float4x4 model;
    float4 tint;   // rgb, a = mix amount
    float alpha;   // < 1 for X-ray
};

struct MeshOut {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float4 color;
};

static bool clipped(constant FrameUniforms& frame, float3 world) {
    return any(frame.sectionPlane.xyz != 0) && dot(frame.sectionPlane.xyz, world) + frame.sectionPlane.w < 0;
}

vertex MeshOut meshVertex(uint vid [[vertex_id]],
                          const device VertexIn* vertices [[buffer(0)]],
                          constant FrameUniforms& frame [[buffer(1)]],
                          constant NodeUniforms& node [[buffer(2)]]) {
    VertexIn v = vertices[vid];
    MeshOut out;
    float4 world = node.model * float4(float3(v.position), 1.0);
    out.position = frame.viewProjection * world;
    out.world = world.xyz;
    out.normal = (node.model * float4(float3(v.normal), 0.0)).xyz;  // placements are rigid
    float4 color = v.color.a > 0 ? float4(v.color) / 255.0 : frame.defaultColor;
    color.rgb = mix(color.rgb, node.tint.rgb, node.tint.a);
    color.a = node.alpha;
    out.color = color;
    return out;
}

fragment float4 meshFragment(MeshOut in [[stage_in]], bool front [[front_facing]],
                             constant FrameUniforms& frame [[buffer(1)]]) {
    if (clipped(frame, in.world)) discard_fragment();
    // Inside of a cut solid: flat section color.
    if (!front && any(frame.sectionPlane.xyz != 0)) return float4(frame.sectionColor.rgb, in.color.a);
    float3 n = normalize(in.normal);
    float3 l = normalize(frame.lightDirection.xyz);
    // Two-sided key light (STEP faces are not always consistently oriented)
    float key = abs(dot(n, l));
    // Soft vertical hemisphere fill (brighter sky above, subtle warm bounce below)
    float hemi = 0.5 + 0.5 * n.z;
    // Gentle rim/specular highlight along view-ish direction for crisp metallic/plastic curvature read
    float spec = pow(max(key, 0.0), 24.0) * 0.18;
    float shade = 0.30 + 0.14 * hemi + 0.56 * key;
    float mode = frame.sectionColor.w;
    if (mode > 0.5 && mode < 1.5) {
        // 3D Print Overhang Analysis: red > 45 deg down-facing, amber 30-45 deg, neutral gray otherwise
        float3 base = n.z < -0.707 ? float3(0.92, 0.20, 0.18)
                    : (n.z < -0.50 ? float3(0.96, 0.62, 0.12) : float3(0.76, 0.79, 0.83));
        return float4(base * (0.42 + 0.58 * key), in.color.a);
    } else if (mode >= 1.5) {
        // Draft Angle Analysis along Z pull direction
        float absZ = abs(n.z);
        float3 base = absZ > 0.22 ? float3(0.18, 0.72, 0.38)
                    : (absZ > 0.08 ? float3(0.96, 0.78, 0.18) : float3(0.90, 0.28, 0.22));
        return float4(base * (0.45 + 0.55 * key), in.color.a);
    }
    return float4(in.color.rgb * shade + float3(spec), in.color.a);
}

struct EdgeOut {
    float4 position [[position]];
    float3 world;
};

vertex EdgeOut edgeVertex(uint vid [[vertex_id]],
                          const device packed_float3* points [[buffer(0)]],
                          constant FrameUniforms& frame [[buffer(1)]],
                          constant NodeUniforms& node [[buffer(2)]]) {
    EdgeOut out;
    float4 world = node.model * float4(float3(points[vid]), 1.0);
    out.position = frame.viewProjection * world;
    out.world = world.xyz;
    return out;
}

fragment float4 edgeFragment(EdgeOut in [[stage_in]], constant FrameUniforms& frame [[buffer(1)]],
                             constant NodeUniforms& node [[buffer(2)]]) {
    if (clipped(frame, in.world)) discard_fragment();
    return float4(frame.edgeColor.rgb, frame.edgeColor.a * node.alpha);
}

// Per-vertex colored line shader used for the Z=0 ground grid and RGB axis gizmo.
struct ColorVertexIn {
    packed_float3 position;
    float4 color;
};

struct ColorOut {
    float4 position [[position]];
    float4 color;
};

vertex ColorOut colorVertex(uint vid [[vertex_id]],
                            const device ColorVertexIn* vertices [[buffer(0)]],
                            constant FrameUniforms& frame [[buffer(1)]]) {
    ColorVertexIn v = vertices[vid];
    ColorOut out;
    out.position = frame.viewProjection * float4(float3(v.position), 1.0);
    out.color = v.color;
    return out;
}

fragment float4 colorFragment(ColorOut in [[stage_in]]) {
    return in.color;
}
