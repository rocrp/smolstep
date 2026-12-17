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
};

struct NodeUniforms {
    float4x4 model;
    float4 tint;  // rgb, a = mix amount
};

struct MeshOut {
    float4 position [[position]];
    float3 normal;
    float4 color;
};

vertex MeshOut meshVertex(uint vid [[vertex_id]],
                          const device VertexIn* vertices [[buffer(0)]],
                          constant FrameUniforms& frame [[buffer(1)]],
                          constant NodeUniforms& node [[buffer(2)]]) {
    VertexIn v = vertices[vid];
    MeshOut out;
    out.position = frame.viewProjection * node.model * float4(float3(v.position), 1.0);
    out.normal = (node.model * float4(float3(v.normal), 0.0)).xyz;  // placements are rigid
    float4 color = v.color.a > 0 ? float4(v.color) / 255.0 : frame.defaultColor;
    color.rgb = mix(color.rgb, node.tint.rgb, node.tint.a);
    out.color = color;
    return out;
}

fragment float4 meshFragment(MeshOut in [[stage_in]], constant FrameUniforms& frame [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    // Two-sided headlight: STEP faces are not always consistently oriented.
    float diffuse = abs(dot(n, frame.lightDirection.xyz));
    return float4(in.color.rgb * (0.38 + 0.62 * diffuse), 1.0);
}

struct EdgeOut {
    float4 position [[position]];
};

vertex EdgeOut edgeVertex(uint vid [[vertex_id]],
                          const device packed_float3* points [[buffer(0)]],
                          constant FrameUniforms& frame [[buffer(1)]],
                          constant NodeUniforms& node [[buffer(2)]]) {
    EdgeOut out;
    out.position = frame.viewProjection * node.model * float4(float3(points[vid]), 1.0);
    return out;
}

fragment float4 edgeFragment(constant FrameUniforms& frame [[buffer(1)]]) {
    return frame.edgeColor;
}
