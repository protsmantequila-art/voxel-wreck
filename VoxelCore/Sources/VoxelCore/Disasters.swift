import Foundation

/// 灾难类型：每种独立成模块，共用破坏与承重系统，强度可调、可叠加。
public enum DisasterKind: String, CaseIterable, Sendable {
    case earthquake    // 地震：来回晃动，薄弱楼层先垮
    case tornado       // 龙卷风：卷起碎块再甩出
    case meteor        // 陨石雨：砸坑加冲击波，震碎玻璃
    case fire          // 火灾：沿木头蔓延，钢梁受热变软
    case sinkhole      // 天坑
    case volcano       // 火山喷发
    case tsunami       // 海啸 / 溃坝（简化水面）
    case blackHole     // 彩蛋：黑洞
    case orbitalLaser  // 彩蛋：轨道激光
    case giantMonster  // 彩蛋：原创巨型怪兽
}

public enum Disaster {
    /// 确定性 hash，用于让灾难形态可复现
    private static func hash(_ x: Int, _ y: Int, _ z: Int, _ salt: Int) -> Int {
        abs(x &* 73856093 ^ y &* 19349663 ^ z &* 83492791 ^ salt &* 2654435761)
    }

    /// 应用一次灾难。intensity 建议 0.2 ~ 3.0；可连续调用实现叠加。
    public static func apply(_ kind: DisasterKind, to sim: DestructionSim,
                             intensity: Float = 1.0) {
        let k = max(min(intensity, 4.0), 0.05)
        switch kind {
        case .earthquake: earthquake(sim, k)
        case .tornado: tornado(sim, k)
        case .meteor: meteor(sim, k)
        case .fire: fire(sim, k)
        case .sinkhole: sinkhole(sim, k)
        case .volcano: volcano(sim, k)
        case .tsunami: tsunami(sim, k)
        case .blackHole: blackHole(sim, k)
        case .orbitalLaser: orbitalLaser(sim, k)
        case .giantMonster: giantMonster(sim, k)
        }
        sim.processPending(budget: Int.max)
    }

    /// 世界边界（按分块范围估计）
    private static func bounds(_ sim: DestructionSim) -> (minX: Int, maxX: Int, minY: Int, maxY: Int, minZ: Int, maxZ: Int) {
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        var minZ = Int.max, maxZ = Int.min
        for key in sim.world.sortedChunkKeys {
            minX = min(minX, key.x * Chunk.size); maxX = max(maxX, key.x * Chunk.size + Chunk.size - 1)
            minY = min(minY, key.y * Chunk.size); maxY = max(maxY, key.y * Chunk.size + Chunk.size - 1)
            minZ = min(minZ, key.z * Chunk.size); maxZ = max(maxZ, key.z * Chunk.size + Chunk.size - 1)
        }
        if minX == Int.max { return (0, 0, 0, 0, 0, 0) }
        return (minX, maxX, minY, maxY, minZ, maxZ)
    }

    /// 所有实体素（稳定顺序）
    private static func solids(_ sim: DestructionSim) -> [VoxelCoord] {
        var out: [VoxelCoord] = []
        for key in sim.world.sortedChunkKeys {
            guard let c = sim.world.chunk(at: key) else { continue }
            for z in 0..<Chunk.size {
                for y in 0..<Chunk.size {
                    for x in 0..<Chunk.size {
                        guard c.get(x, y, z) != 0 else { continue }
                        out.append(VoxelCoord(key.x * Chunk.size + x,
                                              key.y * Chunk.size + y,
                                              key.z * Chunk.size + z))
                    }
                }
            }
        }
        return out
    }

    // 第一批

    private static func earthquake(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        // 薄弱楼层：每隔 20 体素取一层，晃动造成局部断裂
        var hits: [VoxelCoord] = []
        for y in stride(from: b.minY + 20, through: b.maxY, by: 20) {
            for z in stride(from: b.minZ, through: b.maxZ, by: 6) {
                for x in stride(from: b.minX, through: b.maxX, by: 6) {
                    if hash(x, y, z, 11) % 100 < Int(k * 18) {
                        hits.append(VoxelCoord(x, y, z))
                    }
                }
            }
        }
        sim.remove(hits)
        sim.log.append("disaster earthquake intensity=\(k) hits=\(hits.count)")
    }

    private static func tornado(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        let cx = (b.minX + b.maxX) / 2, cz = (b.minZ + b.maxZ) / 2
        let radius = max(4, Int(10 * k))
        var hits: [VoxelCoord] = []
        for (x, y, z) in solids(sim).map({ ($0.x, $0.y, $0.z) }) {
            let dx = x - cx, dz = z - cz
            if dx * dx + dz * dz < radius * radius && hash(x, y, z, 23) % 100 < 45 {
                hits.append(VoxelCoord(x, y, z))
            }
        }
        sim.remove(hits)
        // 卷起碎块再甩出：把下落中的碎块水平抛开
        sim.scatterDebris(dx: radius, dy: 2)
        sim.log.append("disaster tornado intensity=\(k) lifted=\(hits.count)")
    }

    private static func meteor(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        let count = max(1, Int(k))
        for i in 0..<count {
            let h = hash(i, 7, 3, 41)
            let x = b.minX + h % max(b.maxX - b.minX, 1)
            let z = b.minZ + (h / 7) % max(b.maxZ - b.minZ, 1)
            sim.explode(at: VoxelCoord(x, b.maxY, z), radius: Int(5 * k), power: Int(4000 * k))
        }
        // 冲击波震碎玻璃
        var glass: [VoxelCoord] = []
        for c in solids(sim) where sim.world.get(c.x, c.y, c.z) == Material.glass.rawValue {
            if hash(c.x, c.y, c.z, 43) % 100 < Int(k * 40) { glass.append(c) }
        }
        sim.remove(glass)
        sim.log.append("disaster meteor intensity=\(k) glass=\(glass.count)")
    }

    // 第二批

    private static func fire(_ sim: DestructionSim, _ k: Float) {
        // 沿木头蔓延，钢梁受热变软（这里表现为强度下降后移除）
        var wood: [VoxelCoord] = []
        var steel: [VoxelCoord] = []
        for c in solids(sim) {
            let m = sim.world.get(c.x, c.y, c.z)
            if m == Material.wood.rawValue { wood.append(c) }
            if m == Material.steel.rawValue && hash(c.x, c.y, c.z, 53) % 100 < Int(k * 12) {
                steel.append(c)
            }
        }
        sim.remove(wood + steel)
        sim.log.append("disaster fire intensity=\(k) wood=\(wood.count) steel=\(steel.count)")
    }

    private static func sinkhole(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        let cx = (b.minX + b.maxX) / 2, cz = (b.minZ + b.maxZ) / 2
        let r = max(3, Int(8 * k))
        var hits: [VoxelCoord] = []
        for z in cz - r...cz + r {
            for x in cx - r...cx + r {
                let dx = x - cx, dz = z - cz
                if dx * dx + dz * dz <= r * r {
                    for y in b.minY...min(b.minY + Int(6 * k), b.maxY) {
                        hits.append(VoxelCoord(x, y, z))
                    }
                }
            }
        }
        sim.remove(hits)
        sim.log.append("disaster sinkhole intensity=\(k) removed=\(hits.count)")
    }

    private static func volcano(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        let cx = (b.minX + b.maxX) / 2, cz = (b.minZ + b.maxZ) / 2
        sim.explode(at: VoxelCoord(cx, b.minY + 2, cz), radius: Int(7 * k), power: Int(6000 * k))
        sim.log.append("disaster volcano intensity=\(k)")
    }

    // 最后

    private static func tsunami(_ sim: DestructionSim, _ k: Float) {
        // 简化水面：低层横向扫过
        let b = bounds(sim)
        let height = max(2, Int(10 * k))
        var hits: [VoxelCoord] = []
        for c in solids(sim) where c.y <= b.minY + height {
            if hash(c.x, c.y, c.z, 61) % 100 < Int(k * 35) { hits.append(c) }
        }
        sim.remove(hits)
        sim.log.append("disaster tsunami intensity=\(k) washed=\(hits.count)")
    }

    // 彩蛋

    private static func blackHole(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        let cx = (b.minX + b.maxX) / 2, cy = (b.minY + b.maxY) / 2, cz = (b.minZ + b.maxZ) / 2
        let r = max(4, Int(9 * k))
        sim.explode(at: VoxelCoord(cx, cy, cz), radius: r, power: Int(9000 * k))
        sim.log.append("disaster blackHole intensity=\(k)")
    }

    private static func orbitalLaser(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        let cx = (b.minX + b.maxX) / 2, cz = (b.minZ + b.maxZ) / 2
        let r = max(1, Int(2 * k))
        var hits: [VoxelCoord] = []
        for dz in -r...r {
            for dx in -r...r {
                for y in b.minY...b.maxY { hits.append(VoxelCoord(cx + dx, y, cz + dz)) }
            }
        }
        sim.remove(hits)
        sim.log.append("disaster orbitalLaser intensity=\(k) column=\(hits.count)")
    }

    private static func giantMonster(_ sim: DestructionSim, _ k: Float) {
        let b = bounds(sim)
        for i in 0..<max(2, Int(3 * k)) {
            let h = hash(i, 5, 9, 71)
            let x = b.minX + h % max(b.maxX - b.minX, 1)
            let z = b.minZ + (h / 11) % max(b.maxZ - b.minZ, 1)
            sim.explode(at: VoxelCoord(x, b.minY + 3, z), radius: Int(4 * k), power: Int(3000 * k))
        }
        sim.log.append("disaster giantMonster intensity=\(k)")
    }
}
