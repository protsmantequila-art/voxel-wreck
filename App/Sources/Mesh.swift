import Foundation
import simd

/// 阶段 0 的体素网格生成器。
///
/// 只做「外表面剔除」：相邻体素为空气时才生成该面。
/// 这是贪心合并之前的朴素实现，用来验证 Metal 光栅化管线；
/// 阶段 1 会替换成分块贪心合并网格。
enum VoxelMesh {
    /// 顶点布局：position(3) + normal(3) + color(3) = 9 个 Float
    static let floatsPerVertex = 9
    static let stride = floatsPerVertex * MemoryLayout<Float>.size

    /// 单位立方体 6 个面的角点（局部 [0,1]^3），顺序为两个三角形 (0,1,2) / (0,2,3)
    private static let faces: [(normal: SIMD3<Float>, corners: [SIMD3<Float>], neighbor: SIMD3<Int>)] = [
        (SIMD3<Float>( 1, 0, 0), [SIMD3<Float>(1,0,0), SIMD3<Float>(1,1,0), SIMD3<Float>(1,1,1), SIMD3<Float>(1,0,1)], SIMD3<Int>( 1, 0, 0)),
        (SIMD3<Float>(-1, 0, 0), [SIMD3<Float>(0,0,1), SIMD3<Float>(0,1,1), SIMD3<Float>(0,1,0), SIMD3<Float>(0,0,0)], SIMD3<Int>(-1, 0, 0)),
        (SIMD3<Float>( 0, 1, 0), [SIMD3<Float>(0,1,1), SIMD3<Float>(1,1,1), SIMD3<Float>(1,1,0), SIMD3<Float>(0,1,0)], SIMD3<Int>( 0, 1, 0)),
        (SIMD3<Float>( 0,-1, 0), [SIMD3<Float>(0,0,0), SIMD3<Float>(1,0,0), SIMD3<Float>(1,0,1), SIMD3<Float>(0,0,1)], SIMD3<Int>( 0,-1, 0)),
        (SIMD3<Float>( 0, 0, 1), [SIMD3<Float>(0,0,1), SIMD3<Float>(1,0,1), SIMD3<Float>(1,1,1), SIMD3<Float>(0,1,1)], SIMD3<Int>( 0, 0, 1)),
        (SIMD3<Float>( 0, 0,-1), [SIMD3<Float>(1,0,0), SIMD3<Float>(0,0,0), SIMD3<Float>(0,1,0), SIMD3<Float>(1,1,0)], SIMD3<Int>( 0, 0,-1)),
    ]

    /// 生成 n×n×n 体素方块的外表面三角形列表
    static func buildCube(n: Int = 6, voxelSize: Float = 0.16) -> [Float] {
        var out: [Float] = []
        let half = Float(n) * voxelSize * 0.5
        let order = [0, 1, 2, 0, 2, 3]

        for z in 0..<n {
            for y in 0..<n {
                for x in 0..<n {
                    // 原创配色：深青基底，按体素坐标混入琥珀色，顶面稍亮
                    let seed = (x &* 7 &+ y &* 13 &+ z &* 17) % 11
                    let t = Float(seed) / 10.0
                    var color = mix(SIMD3<Float>(0.16, 0.27, 0.32),
                                    SIMD3<Float>(0.86, 0.52, 0.22), t * 0.55)

                    let origin = SIMD3<Float>(Float(x) * voxelSize - half,
                                             Float(y) * voxelSize - half,
                                             Float(z) * voxelSize - half)

                    for face in faces {
                        let nx = x + face.neighbor.x, ny = y + face.neighbor.y, nz = z + face.neighbor.z
                        guard nx < 0 || nx >= n || ny < 0 || ny >= n || nz < 0 || nz >= n else { continue }

                        var shade: Float = 1.0
                        if face.normal.y > 0 { shade = 1.08 }
                        if face.normal.y < 0 { shade = 0.80 }
                        let c = color * shade

                        for k in order {
                            let p = origin + face.corners[k] * voxelSize
                            out.append(contentsOf: [p.x, p.y, p.z,
                                                    face.normal.x, face.normal.y, face.normal.z,
                                                    c.x, c.y, c.z])
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: - 矩阵（列主序，与 Metal float4x4 一致）

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        a + (b - a) * t
    }

    static func perspective(fovy: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let f = 1.0 / tan(fovy * 0.5)
        return simd_float4x4(columns: (
            SIMD4<Float>(f / aspect, 0, 0, 0),
            SIMD4<Float>(0, f, 0, 0),
            SIMD4<Float>(0, 0, far / (near - far), -1),
            SIMD4<Float>(0, 0, (far * near) / (near - far), 0)
        ))
    }

    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let z = normalize(eye - center)
        let x = normalize(cross(up, z))
        let y = cross(z, x)
        return simd_float4x4(columns: (
            SIMD4<Float>(x.x, y.x, z.x, 0),
            SIMD4<Float>(x.y, y.y, z.y, 0),
            SIMD4<Float>(x.z, y.z, z.z, 0),
            SIMD4<Float>(-dot(x, eye), -dot(y, eye), -dot(z, eye), 1)
        ))
    }

    static func rotationY(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (
            SIMD4<Float>( c, 0, -s, 0),
            SIMD4<Float>( 0, 1,  0, 0),
            SIMD4<Float>( s, 0,  c, 0),
            SIMD4<Float>( 0, 0,  0, 1)
        ))
    }

    static func rotationX(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, c, s, 0),
            SIMD4<Float>(0,-s, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }
}
