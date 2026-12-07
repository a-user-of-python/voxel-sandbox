#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 viewProj;
    float4x4 model;
    float3 sunDir;
    float3 cameraPos;
    float fogDensity;
    float time;
};

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float4 color    [[attribute(2)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normal;
    float4 color;
};

vertex VertexOut voxel_vertex(VertexIn in [[stage_in]],
                              constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    float4 world = u.model * float4(in.position, 1.0);
    out.worldPos = world.xyz;
    out.position = u.viewProj * world;
    out.normal = normalize((u.model * float4(in.normal, 0.0)).xyz);
    out.color = in.color;
    return out;
}

fragment float4 voxel_fragment(VertexOut in [[stage_in]],
                               constant Uniforms &u [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float diffuse = max(dot(n, normalize(u.sunDir)), 0.0);
    float light = 0.42 + 0.58 * diffuse;
    float3 col = in.color.rgb * light;
    // Distance fog toward the sky colour.
    float dist = length(in.worldPos - u.cameraPos);
    float f = 1.0 - exp(-dist * u.fogDensity);
    float3 fogColor = float3(0.62, 0.74, 0.86);
    col = mix(col, fogColor, clamp(f, 0.0, 1.0));
    return float4(col, in.color.a);
}

// Instanced small cubes (particles, projectiles).
struct InstanceIn {
    float3 position [[attribute(0)]];  // unit cube corner (-0.5..0.5)
    float3 normal   [[attribute(1)]];
    float3 instPos  [[attribute(2)]];
    float4 instColor [[attribute(3)]];
    float instSize  [[attribute(4)]];
};

vertex VertexOut particle_vertex(InstanceIn in [[stage_in]],
                                 constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    float3 world = in.instPos + in.position * in.instSize;
    out.worldPos = world;
    out.position = u.viewProj * float4(world, 1.0);
    out.normal = in.normal;
    out.color = in.instColor;
    return out;
}

// Simple coloured lines (selection highlight).
struct LineIn {
    float3 position [[attribute(0)]];
    float4 color    [[attribute(1)]];
};

vertex VertexOut line_vertex(LineIn in [[stage_in]],
                             constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    out.position = u.viewProj * float4(in.position, 1.0);
    out.worldPos = in.position;
    out.normal = float3(0, 1, 0);
    out.color = in.color;
    return out;
}

fragment float4 line_fragment(VertexOut in [[stage_in]]) {
    return in.color;
}
