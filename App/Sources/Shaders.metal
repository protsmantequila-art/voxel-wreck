#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 invViewProj;
    float3  cameraPos;
    float3  lightDir;
    float3  gridSize;     // 体素尺寸 (x, y, z)
    float   voxelSize;    // 米
    float   debugMode;    // 0 = 材质着色, 1 = 支撑分类
    float   time;
};

struct VSOut {
    float4 position [[position]];
    float2 uv;
};

vertex VSOut vertexMain(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VSOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = p;
    return o;
}

static float3 materialColor(int m) {
    switch (m) {
        case 1: return float3(0.32, 0.34, 0.30);   // 地基
        case 2: return float3(0.62, 0.62, 0.60);   // 混凝土
        case 3: return float3(0.36, 0.42, 0.50);   // 钢
        case 4: return float3(0.62, 0.36, 0.28);   // 砖
        case 5: return float3(0.55, 0.40, 0.24);   // 木
        case 6: return float3(0.55, 0.75, 0.85);   // 玻璃
        case 7: return float3(0.45, 0.30, 0.22);   // 钢筋
        default: return float3(0.5, 0.5, 0.5);
    }
}

static float3 classColor(int c) {
    switch (c) {
        case 1: return float3(0.20, 0.80, 0.35);   // 已支撑
        case 2: return float3(1.00, 0.65, 0.10);   // 待坍塌
        case 0: return float3(1.00, 0.15, 0.15);   // 悬空
        case 3: return float3(0.25, 0.45, 1.00);   // 休眠
        case 4: return float3(0.20, 0.90, 0.95);   // 运动
        default: return float3(0.5, 0.5, 0.5);
    }
}

// ACES 色调映射
static float3 aces(float3 x) {
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

// 体素 DDA 的返回结果（MSL 不支持 out 参数，用结构体返回）
struct VoxelHit {
    int   hit;      // 0 = 命中，-1 = 未命中
    float t;        // 命中距离
    int   mat;      // 材质编号
    int   cls;      // 支撑分类
};

// 体素 DDA
static VoxelHit traceVoxels(texture3d<ushort> voxels, float3 ro, float3 rd,
                            float3 gridSize, float tMax) {
    VoxelHit result;
    result.hit = -1;
    result.t = -1.0;
    result.mat = 0;
    result.cls = 0;

    float3 inv = 1.0 / rd;
    float3 t0 = (float3(0.0) - ro) * inv;
    float3 t1 = (gridSize - ro) * inv;
    float3 tmin = min(t0, t1);
    float3 tmax = max(t0, t1);
    float tEnter = max(max(tmin.x, tmin.y), max(tmin.z, 0.0));
    float tExit = min(min(tmax.x, tmax.y), min(tmax.z, tMax));
    if (tEnter > tExit) { return result; }

    float3 pos = ro + rd * (tEnter + 1e-4);
    float3 cell = floor(pos);
    cell = clamp(cell, float3(0.0), gridSize - 1.0);
    float3 stepv = sign(rd);
    float3 tDelta = abs(inv);
    float3 tNext = (cell + max(stepv, float3(0.0)) - ro) * inv;
    if (abs(rd.x) < 1e-6) { tNext.x = 1e30; }
    if (abs(rd.y) < 1e-6) { tNext.y = 1e30; }
    if (abs(rd.z) < 1e-6) { tNext.z = 1e30; }

    float t = tEnter;
    for (int i = 0; i < 512; i++) {
        if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
            cell.x >= gridSize.x || cell.y >= gridSize.y || cell.z >= gridSize.z) { break; }
        ushort4 v = voxels.read(uint3(cell));
        if ((v.x & 0xFF) != 0) {
            result.hit = 0;
            result.t = t;
            result.mat = int(v.x & 0xFF);
            result.cls = int((v.x >> 8) & 0xFF);
            return result;
        }
        if (tNext.x < tNext.y && tNext.x < tNext.z) {
            t = tNext.x; tNext.x += tDelta.x; cell.x += stepv.x;
        } else if (tNext.y < tNext.z) {
            t = tNext.y; tNext.y += tDelta.y; cell.y += stepv.y;
        } else {
            t = tNext.z; tNext.z += tDelta.z; cell.z += stepv.z;
        }
        if (t > tExit) { break; }
    }
    return result;
}

fragment float4 fragmentMain(VSOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             texture3d<ushort> voxels [[texture(0)]]) {
    float2 ndc = in.uv * 2.0 - 1.0;
    float4 nearP = u.invViewProj * float4(ndc, 0.0, 1.0);
    float4 farP  = u.invViewProj * float4(ndc, 1.0, 1.0);
    float3 ro = u.cameraPos;
    float3 rd = normalize(farP.xyz / farP.w - nearP.xyz / nearP.w);

    float3 sky = mix(float3(0.55, 0.68, 0.86), float3(0.20, 0.32, 0.55), clamp(rd.z * 0.5 + 0.5, 0.0, 1.0));
    float3 col = sky;

    float3 worldSize = u.gridSize * u.voxelSize;
    // 先与地面 (z = voxelSize) 求交，作为天空/地面分界
    VoxelHit primary = traceVoxels(voxels, ro, rd, u.gridSize, 400.0);
    if (primary.hit == 0) {
        float tHit = primary.t;
        int mat = primary.mat;
        int cls = primary.cls;
        float3 hitPos = ro + rd * tHit;
        // 粗略法线：用命中点所在格内的偏移决定
        float3 cellPos = hitPos / u.voxelSize;
        float3 f = fract(cellPos);
        float3 n = float3(0.0);
        float3 d = min(f, 1.0 - f);
        if (d.x <= d.y && d.x <= d.z) { n.x = (f.x < 0.5) ? -1.0 : 1.0; }
        else if (d.y <= d.z) { n.y = (f.y < 0.5) ? -1.0 : 1.0; }
        else { n.z = (f.z < 0.5) ? -1.0 : 1.0; }

        // 阴影：朝光源方向再走一遍
        float3 lro = hitPos + n * u.voxelSize * 0.6;
        float shadow = 1.0;
        if (traceVoxels(voxels, lro, normalize(u.lightDir), u.gridSize, 60.0).hit == 0) {
            shadow = 0.25;
        }
        // 环境光遮蔽：沿法线方向探测
        float ao = 1.0;
        for (int k = 1; k <= 3; k++) {
            float3 probe = hitPos + n * u.voxelSize * (0.6 + float(k) * 0.8);
            uint3 pc = uint3(clamp(probe / u.voxelSize, float3(0.0), u.gridSize - 1.0));
            ushort4 pv = voxels.read(pc);
            if ((pv.x & 0xFF) != 0) { ao -= 0.18; }
        }
        ao = max(ao, 0.35);

        float3 base = (u.debugMode > 0.5) ? classColor(cls) : materialColor(mat);
        float ndl = max(dot(n, normalize(u.lightDir)), 0.0);
        float3 lit = base * (0.35 * ao + 0.95 * ndl * shadow);
        // 玻璃：加一点高光
        if (mat == 6) { lit += float3(0.25) * pow(max(dot(reflect(rd, n), normalize(u.lightDir)), 0.0), 24.0); }
        float fog = 1.0 - exp(-tHit * 0.012);
        col = mix(lit, sky, fog);
    }
    col = aces(col * 1.15);
    col = pow(col, float3(1.0 / 2.2));
    return float4(col, 1.0);
}
