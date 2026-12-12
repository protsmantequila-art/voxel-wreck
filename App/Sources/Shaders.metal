#include <metal_stdlib>
using namespace metal;

// 全部成员按 16 字节对齐，Swift 侧用同布局的 struct 直接写入
struct Uniforms {
    float4x4 mvp;
    float4x4 model;
    float4   lightDir;   // xyz = 光照方向
};

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float3 color    [[attribute(2)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 normal;
    float3 color;
};

vertex VertexOut vertexMain(VertexIn in [[stage_in]],
                            constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    out.position = u.mvp * float4(in.position, 1.0);
    out.normal = (u.model * float4(in.normal, 0.0)).xyz;
    out.color = in.color;
    return out;
}

fragment float4 fragmentMain(VertexOut in [[stage_in]],
                             constant Uniforms &u [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float ndl = max(dot(n, normalize(u.lightDir.xyz)), 0.0);
    float3 base = in.color * (0.30 + 0.70 * ndl);

    // ACES 近似色调映射 + gamma
    float3 x = base * 1.10;
    float3 mapped = clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    return float4(pow(mapped, float3(1.0 / 2.2)), 1.0);
}
