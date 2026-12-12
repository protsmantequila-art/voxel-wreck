#include <metal_stdlib>
using namespace metal;

// 与 Swift 侧 Uniforms 完全一致的布局（112 字节）
struct Uniforms {
    float4x4 viewProj;
    float4   lightDir;     // xyz = 光照方向
    float4   cameraPos;    // xyz = 相机世界位置
    float4   fog;          // rgb = 雾色，a = 起雾距离
};

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float3 color    [[attribute(2)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normal;
    float3 color;
};

vertex VertexOut vertexMain(VertexIn in [[stage_in]],
                            constant Uniforms &u [[buffer(1)]]) {
    VertexOut out;
    out.position = u.viewProj * float4(in.position, 1.0);
    out.worldPos = in.position;
    out.normal = in.normal;
    out.color = in.color;
    return out;
}

fragment float4 fragmentMain(VertexOut in [[stage_in]],
                             constant Uniforms &u [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float3 l = normalize(u.lightDir.xyz);

    // 半球环境光 + 方向光漫反射
    float3 sky = float3(0.34, 0.40, 0.48);
    float3 ground = float3(0.11, 0.13, 0.15);
    float3 ambient = mix(ground, sky, n.y * 0.5 + 0.5);
    float diffuse = max(dot(n, l), 0.0);
    float3 base = in.color * (ambient + float3(0.95, 0.90, 0.82) * diffuse * 0.85);

    // 程序化 10 cm 体素格线：合并后的大面仍能看出体素划分。
    // 面自身所在的轴（法线轴）不参与格线，避免整面被压暗。
    float3 f = fract(in.worldPos / 0.1);
    float3 edge = min(f, 1.0 - f);
    edge = mix(edge, float3(1.0), abs(n));
    float line = min(min(edge.x, edge.y), edge.z);
    base *= mix(0.74, 1.0, smoothstep(0.0, 0.055, line));

    // 距离雾
    float dist = length(in.worldPos - u.cameraPos.xyz);
    float fogT = clamp((dist - u.fog.a) / 90.0, 0.0, 1.0);
    base = mix(base, u.fog.rgb, fogT * 0.85);

    // ACES 近似色调映射 + gamma
    float3 x = base * 1.05;
    float3 mapped = clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    return float4(pow(mapped, float3(1.0 / 2.2)), 1.0);
}
