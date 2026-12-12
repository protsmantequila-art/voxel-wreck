import Foundation

/// 体素精确的盒体：局部体素坐标下的轴对齐盒，x1/y1/z1 为开区间。
/// 复合盒体由若干这种盒组成，碰撞形状与体素集合完全一致（不是凸包、不是包围盒）。
public struct VoxelBox: Codable, Equatable {
    public var x0: Int16, y0: Int16, z0: Int16
    public var x1: Int16, y1: Int16, z1: Int16
    public var material: Material
    public var voxelCount: Int { Int(x1 - x0) * Int(y1 - y0) * Int(z1 - z0) }
}

/// 一个碎块：体素集合 + 复合盒体 + 真实质心 + 惯量张量。
public final class Fragment {
    public let materialGrid: [UInt8]      // 局部稠密网格（0 = 空）
    public let lx: Int, ly: Int, lz: Int
    public let origin: Vec3               // 局部坐标原点（体素 (0,0,0) 的最小角）在世界中的位置（未旋转时）
    public var boxes: [VoxelBox]
    public let mass: Float
    public let centerOfMass: Vec3         // 世界坐标下的真实质心
    public let localCOM: Vec3             // 相对局部原点的质心（体素单位）
    public let inertiaLocal: Mat3         // 关于质心的惯量张量（世界轴对齐时）
    public let voxelCount: Int

    /// 由局部体素集合构造（撞击分裂、碎块再碎时使用）。
    public init?(localVoxels: [(x: Int, y: Int, z: Int, m: Material)], origin: Vec3) {
        guard !localVoxels.isEmpty else { return nil }
        var minX = Int.max, minY = Int.max, minZ = Int.max
        var maxX = Int.min, maxY = Int.min, maxZ = Int.min
        for v in localVoxels {
            minX = min(minX, v.x); minY = min(minY, v.y); minZ = min(minZ, v.z)
            maxX = max(maxX, v.x); maxY = max(maxY, v.y); maxZ = max(maxZ, v.z)
        }
        let lx = maxX - minX + 1, ly = maxY - minY + 1, lz = maxZ - minZ + 1
        self.lx = lx; self.ly = ly; self.lz = lz
        var local = [UInt8](repeating: 0, count: lx * ly * lz)
        var totalMass: Float = 0
        var com = Vec3.zero
        for v in localVoxels {
            let px = v.x - minX, py = v.y - minY, pz = v.z - minZ
            local[pz * ly * lx + py * lx + px] = v.m.rawValue
            let mass = MaterialProps.of(v.m).massPerVoxel
            totalMass += mass
            com = com + Vec3(Float(px) + 0.5, Float(py) + 0.5, Float(pz) + 0.5) * mass
        }
        guard totalMass > 0 else { return nil }
        self.materialGrid = local
        self.mass = totalMass
        self.voxelCount = localVoxels.count
        let comVoxel = com / totalMass
        self.localCOM = comVoxel
        self.origin = origin + Vec3(Float(minX), Float(minY), Float(minZ)) * voxelSize
        self.centerOfMass = self.origin + comVoxel * voxelSize
        self.boxes = Fragment.buildBoxes(local: local, lx: lx, ly: ly, lz: lz)
        self.inertiaLocal = Fragment.buildInertia(local: local, lx: lx, ly: ly, lz: lz, com: comVoxel)
    }

    /// 由网格中一批体素索引构造。indices 必须属于同一连通分量。
    public convenience init?(grid: VoxelGrid, indices: [Int]) {
        var voxels: [(x: Int, y: Int, z: Int, m: Material)] = []
        voxels.reserveCapacity(indices.count)
        var minX = Int32.max, minY = Int32.max, minZ = Int32.max
        for i in indices {
            let x = grid.x(i), y = grid.y(i), z = grid.z(i)
            minX = min(minX, x); minY = min(minY, y); minZ = min(minZ, z)
            voxels.append((Int(x), Int(y), Int(z), grid.materialAt(i)))
        }
        self.init(localVoxels: voxels, origin: Vec3(Float(minX), Float(minY), Float(minZ)) * voxelSize)
    }

    private static func buildBoxes(local: [UInt8], lx: Int, ly: Int, lz: Int) -> [VoxelBox] {
        var visited = [Bool](repeating: false, count: lx * ly * lz)
        var boxes: [VoxelBox] = []
        for pz in 0..<lz { for py in 0..<ly { for px in 0..<lx {
            let idx = pz * ly * lx + py * lx + px
            if visited[idx] || local[idx] == 0 { continue }
            let m = local[idx]
            var x1 = px + 1
            while x1 < lx && !visited[pz * ly * lx + py * lx + x1] && local[pz * ly * lx + py * lx + x1] == m { x1 += 1 }
            var y1 = py + 1
            outerY: while y1 < ly {
                for xx in px..<x1 {
                    let j = pz * ly * lx + y1 * lx + xx
                    if visited[j] || local[j] != m { break outerY }
                }
                y1 += 1
            }
            var z1 = pz + 1
            outerZ: while z1 < lz {
                for yy in py..<y1 { for xx in px..<x1 {
                    let j = z1 * ly * lx + yy * lx + xx
                    if visited[j] || local[j] != m { break outerZ }
                }}
                z1 += 1
            }
            for zz in pz..<z1 { for yy in py..<y1 { for xx in px..<x1 {
                visited[zz * ly * lx + yy * lx + xx] = true
            }}}
            boxes.append(VoxelBox(x0: Int16(px), y0: Int16(py), z0: Int16(pz),
                                  x1: Int16(x1), y1: Int16(y1), z1: Int16(z1), material: Material(rawValue: m) ?? .concrete))
        }}}
        return boxes
    }

    private static func buildInertia(local: [UInt8], lx: Int, ly: Int, lz: Int, com: Vec3) -> Mat3 {
        var I = Mat3.zero
        let s = voxelSize
        for pz in 0..<lz { for py in 0..<ly { for px in 0..<lx {
            let idx = pz * ly * lx + py * lx + px
            guard local[idx] != 0 else { continue }
            let m = MaterialProps.of(Material(rawValue: local[idx]) ?? .concrete).massPerVoxel
            let r = Vec3(Float(px) + 0.5, Float(py) + 0.5, Float(pz) + 0.5) - com
            let r2 = r.lengthSquared
            let selfI = m * s * s / 6.0
            I[0, 0] += m * (r2 - r.x * r.x) + selfI
            I[1, 1] += m * (r2 - r.y * r.y) + selfI
            I[2, 2] += m * (r2 - r.z * r.z) + selfI
            I[0, 1] -= m * r.x * r.y
            I[0, 2] -= m * r.x * r.z
            I[1, 2] -= m * r.y * r.z
        }}}
        I[1, 0] = I[0, 1]; I[2, 0] = I[0, 2]; I[2, 1] = I[1, 2]
        return I
    }

    /// 遍历所有实体体素的局部坐标。
    public func forEachSolidVoxel(_ body: (Int, Int, Int, Material) -> Void) {
        for z in 0..<lz { for y in 0..<ly { for x in 0..<lx {
            let idx = z * ly * lx + y * lx + x
            if materialGrid[idx] != 0 {
                body(x, y, z, Material(rawValue: materialGrid[idx]) ?? .concrete)
            }
        }}}
    }

    @inline(__always) public func localIndex(_ x: Int, _ y: Int, _ z: Int) -> Int { z * ly * lx + y * lx + x }

    public func isSolidLocal(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        guard x >= 0, y >= 0, z >= 0, x < lx, y < ly, z < lz else { return false }
        return materialGrid[z * ly * lx + y * lx + x] != 0
    }

    public func materialLocal(_ x: Int, _ y: Int, _ z: Int) -> Material {
        guard x >= 0, y >= 0, z >= 0, x < lx, y < ly, z < lz else { return .air }
        return Material(rawValue: materialGrid[z * ly * lx + y * lx + x]) ?? .air
    }

    /// 校验：复合盒体覆盖的每一个体素都必须真实存在（排查幽灵碰撞体）。
    public func validateBoxes() -> [String] {
        var errors: [String] = []
        for b in boxes {
            for z in Int(b.z0)..<Int(b.z1) { for y in Int(b.y0)..<Int(b.y1) { for x in Int(b.x0)..<Int(b.x1) {
                if !isSolidLocal(x, y, z) {
                    errors.append("幽灵盒体: (\(x),\(y),\(z)) 不存在但被盒体覆盖")
                }
            }}}
        }
        var covered = [Int](repeating: 0, count: lx * ly * lz)
        for b in boxes {
            for z in Int(b.z0)..<Int(b.z1) { for y in Int(b.y0)..<Int(b.y1) { for x in Int(b.x0)..<Int(b.x1) {
                covered[z * ly * lx + y * lx + x] += 1
            }}}
        }
        for z in 0..<lz { for y in 0..<ly { for x in 0..<lx {
            let idx = z * ly * lx + y * lx + x
            if materialGrid[idx] != 0 && covered[idx] == 0 {
                errors.append("漏覆盖: 体素 (\(x),\(y),\(z)) 未被任何盒体覆盖")
            }
        }}}
        return errors
    }

    /// 局部体素中心（体素单位）→ 相对质心的米制偏移。
    @inline(__always) public func offsetFromCOM(_ x: Int, _ y: Int, _ z: Int) -> Vec3 {
        (Vec3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5) - localCOM) * voxelSize
    }
}
