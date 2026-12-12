/// 分块贪心合并网格生成器（纯 Swift，无 Metal 依赖）。
///
/// 对 3 个轴分别做正 / 负方向的面掩码，把同材质且同朝向的相邻面合并成
/// 最大矩形。跨分块边界的邻居通过 `VoxelWorld.get` 查询，因此块与块之间
/// 不会出现重复面或缝隙。
///
/// 顶点布局与阶段 0 一致：position(3) + normal(3) + color(3) = 9 个 Float。
/// 坐标单位为**米**（体素边长 0.1 m），位置已经是世界坐标。
public enum GreedyMesh {
    public static let floatsPerVertex = 9
    public static let stride = floatsPerVertex * MemoryLayout<Float>.size

    public static func quadCount(vertices: [Float]) -> Int {
        vertices.count / (6 * floatsPerVertex)
    }

    /// 生成单个分块的合并网格；该分块完全被其它分块的实体素包裹时返回空数组。
    public static func build(world: VoxelWorld, key: ChunkKey) -> [Float] {
        let s = Chunk.size
        let ox = key.x * s, oy = key.y * s, oz = key.z * s
        var out: [Float] = []

        @inline(__always)
        func voxel(_ a: Int, _ b: Int, _ c: Int) -> UInt8 {
            world.get(ox + a, oy + b, oz + c)
        }

        var mask = [Int32](repeating: 0, count: s * s)

        for d in 0..<3 {
            let u = (d + 1) % 3
            let v = (d + 2) % 3
            var x = [0, 0, 0]
            var q = [0, 0, 0]
            q[d] = 1

            for slice in -1..<s {
                x[d] = slice

                // 1) 构造 mask：正号 = 面朝 +d，负号 = 面朝 -d
                for j in 0..<s {
                    x[v] = j
                    for i in 0..<s {
                        x[u] = i
                        let a = voxel(x[0], x[1], x[2])
                        let b = voxel(x[0] + q[0], x[1] + q[1], x[2] + q[2])
                        let m: Int32
                        if a != 0 && b == 0 {
                            m = Int32(a)
                        } else if b != 0 && a == 0 {
                            m = -Int32(b)
                        } else {
                            m = 0
                        }
                        mask[j * s + i] = m
                    }
                }

                // 面所在的平面：slice 是「空气侧」切片，实体侧表面在 slice + 1
                let plane = slice + 1

                // 2) 贪心扫描 mask，把同值矩形合成一个四边形
                for j in 0..<s {
                    var i = 0
                    while i < s {
                        let c = mask[j * s + i]
                        if c == 0 { i += 1; continue }

                        var width = 1
                        while i + width < s && mask[j * s + i + width] == c {
                            width += 1
                        }

                        var height = 1
                        outer: while j + height < s {
                            for k in 0..<width {
                                if mask[(j + height) * s + i + k] != c { break outer }
                            }
                            height += 1
                        }

                        var normal = SIMD3<Float>(0, 0, 0)
                        normal[d] = c > 0 ? 1 : -1

                        var base = [0, 0, 0]
                        base[d] = plane
                        base[u] = i
                        base[v] = j

                        var du = [0, 0, 0]
                        var dv = [0, 0, 0]
                        if c > 0 {
                            du[u] = width
                            dv[v] = height
                        } else {
                            du[v] = height
                            dv[u] = width
                        }

                        let p0 = base
                        let p1 = [base[0] + du[0], base[1] + du[1], base[2] + du[2]]
                        let p2 = [base[0] + du[0] + dv[0],
                                  base[1] + du[1] + dv[1],
                                  base[2] + du[2] + dv[2]]
                        let p3 = [base[0] + dv[0], base[1] + dv[1], base[2] + dv[2]]

                        let color = Materials.color(of: UInt8(c > 0 ? c : -c))
                        emit(p0, p1, p2, normal, color, ox: ox, oy: oy, oz: oz, into: &out)
                        emit(p0, p2, p3, normal, color, ox: ox, oy: oy, oz: oz, into: &out)

                        for l in 0..<height {
                            for k in 0..<width {
                                mask[(j + l) * s + i + k] = 0
                            }
                        }
                        i += width
                    }
                }
            }
        }
        return out
    }

    /// 按稳定顺序生成全部分块的网格
    public static func buildAll(world: VoxelWorld) -> [(key: ChunkKey, vertices: [Float])] {
        world.sortedChunkKeys.compactMap { key in
            let v = build(world: world, key: key)
            return v.isEmpty ? nil : (key: key, vertices: v)
        }
    }

    @inline(__always)
    private static func emit(_ a: [Int], _ b: [Int], _ c: [Int],
                             _ normal: SIMD3<Float>, _ color: SIMD3<Float>,
                             ox: Int, oy: Int, oz: Int,
                             into out: inout [Float]) {
        for p in [a, b, c] {
            out.append(Float(ox + p[0]) * VoxelWorld.voxelSize)
            out.append(Float(oy + p[1]) * VoxelWorld.voxelSize)
            out.append(Float(oz + p[2]) * VoxelWorld.voxelSize)
            out.append(normal.x); out.append(normal.y); out.append(normal.z)
            out.append(color.x); out.append(color.y); out.append(color.z)
        }
    }
}
