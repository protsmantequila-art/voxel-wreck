import Foundation

/// 体素世界坐标（整数体素单位）
public struct VoxelCoord: Hashable, Comparable, Sendable {
    public let x: Int
    public let y: Int
    public let z: Int

    public init(_ x: Int, _ y: Int, _ z: Int) {
        self.x = x; self.y = y; self.z = z
    }

    public static func < (a: VoxelCoord, b: VoxelCoord) -> Bool {
        if a.y != b.y { return a.y < b.y }
        if a.z != b.z { return a.z < b.z }
        return a.x < b.x
    }

    @inline(__always)
    public func offset(_ dx: Int, _ dy: Int, _ dz: Int) -> VoxelCoord {
        VoxelCoord(x + dx, y + dy, z + dz)
    }

    /// 6 邻接方向，固定顺序保证 BFS 确定性
    public static let neighbors: [(Int, Int, Int)] = [
        (1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)
    ]
}

/// 消融开关，用于定位「坍塌卡半空」的真凶
public struct SolverConfig: Sendable {
    /// 悬挑长度上限（体素）。默认 8 是阶段 1/2 小塔场景的值，保持不变以维持旧测试语义。
    /// 城市地图 `Gridhaven` 的楼板 / 屋顶跨度更大，App 必须显式使用
    /// `Gridhaven.maxCantilever`（16）——实测 16 时初始悬空为 0 且主动破坏仍能坍塌，
    /// 12 会产生 756 个初始悬空（一进去自己塌），18 以上则炸了也不塌。
    public var maxCantilever: Int = 8
    public var thinLinkBreaks: Bool = true   // 单体素宽的细连接视为断裂
    /// 超载连锁。运行时（App）关闭：坍塌完全由 6 邻接连通性驱动，
    /// 确定性、可控，且不会因逐列累加把整栋楼判成超载而引发雪崩。
    public var loadEnabled: Bool = true
    public var groundLevel: Int = 0          // 地基所在层

    public init(maxCantilever: Int = 8, thinLinkBreaks: Bool = true,
                loadEnabled: Bool = true, groundLevel: Int = 0) {
        self.maxCantilever = maxCantilever
        self.thinLinkBreaks = thinLinkBreaks
        self.loadEnabled = loadEnabled
        self.groundLevel = groundLevel
    }
}

/// 调试视图用的支撑状态色
public enum SupportMark: UInt8, Sendable {
    case supported = 0   // 绿
    case pending = 1     // 黄（预兆 / 即将坍塌）
    case floating = 2    // 红（悬空 / 下落中）
    case sleeping = 3    // 蓝（休眠）
}

public enum MaterialStrength {
    /// 单个体素的重量（以「体素个数」为单位，确定性整数）
    public static func weight(_ m: UInt8) -> Int {
        switch Material(rawValue: m) ?? .concrete {
        case .air: return 0
        case .glass: return 1
        case .wood: return 2
        case .brick: return 3
        case .ground: return 4
        case .concrete: return 5
        case .steel: return 6
        }
    }

    /// 承重上限；地面/钢筋极高，玻璃极低
    public static func limit(_ m: UInt8) -> Int {
        switch Material(rawValue: m) ?? .concrete {
        case .air: return 0
        case .glass: return 12
        case .wood: return 90
        case .brick: return 260
        case .ground: return 100_000
        case .concrete: return 700
        case .steel: return 2_400
        }
    }
}

public struct SupportResult {
    /// 到地基的 6 邻接距离；nil 表示无支撑
    public var dist: [VoxelCoord: Int] = [:]
    /// 水平悬挑距离
    public var horizontal: [VoxelCoord: Int] = [:]

    public func isSupported(_ c: VoxelCoord) -> Bool { dist[c] != nil }

    /// O(分块数) 的悬空计数。`dist` 只收录实体素，因此
    /// 「实体素总数 − 已支撑数」精确等于悬空数，无需逐格全量扫描。
    /// HUD / 看门狗每 0.5 秒都要读它，避免 20 万格 × 字典查找的空转。
    public func unsupportedCount(in world: VoxelWorld) -> Int {
        max(0, world.solidCount - dist.count)
    }

    /// 实体素中所有无支撑者（稳定顺序）
    public func unsupported(in world: VoxelWorld) -> [VoxelCoord] {
        var out: [VoxelCoord] = []
        for key in world.sortedChunkKeys {
            guard let chunk = world.chunk(at: key) else { continue }
            for z in 0..<Chunk.size {
                for y in 0..<Chunk.size {
                    for x in 0..<Chunk.size {
                        let m = chunk.get(x, y, z)
                        guard m != 0 else { continue }
                        let c = VoxelCoord(key.x * Chunk.size + x,
                                           key.y * Chunk.size + y,
                                           key.z * Chunk.size + z)
                        if dist[c] == nil { out.append(c) }
                    }
                }
            }
        }
        return out
    }
}

/// 6 邻接 flood fill：支撑只来自地基；细连接断裂、悬挑上限、荷载超载都在这里判定。
public struct StructureSolver {
    public var config: SolverConfig

    public init(config: SolverConfig = SolverConfig()) { self.config = config }

    /// 全量重算。确定性 BFS，邻居顺序固定。
    public func solve(_ world: VoxelWorld) -> SupportResult {
        var result = SupportResult()
        var queue: [VoxelCoord] = []

        // 支撑源只有地基层
        for key in world.sortedChunkKeys {
            guard let chunk = world.chunk(at: key) else { continue }
            for z in 0..<Chunk.size {
                for y in 0..<Chunk.size {
                    for x in 0..<Chunk.size {
                        // 支撑只来自地基：地基层的地面材质，而不是「y=0 的一切实体素」
                        guard chunk.get(x, y, z) == Material.ground.rawValue else { continue }
                        let gy = key.y * Chunk.size + y
                        guard gy == config.groundLevel else { continue }
                        let c = VoxelCoord(key.x * Chunk.size + x, gy,
                                           key.z * Chunk.size + z)
                        result.dist[c] = 0
                        result.horizontal[c] = 0
                        queue.append(c)
                    }
                }
            }
        }

        var head = 0
        while head < queue.count {
            let u = queue[head]
            head += 1
            let du = result.dist[u] ?? 0
            let hu = result.horizontal[u] ?? 0
            for (dx, dy, dz) in VoxelCoord.neighbors {
                let v = u.offset(dx, dy, dz)
                guard world.get(v.x, v.y, v.z) != 0 else { continue }
                guard result.dist[v] == nil else { continue }
                let hv = hu + (dy == 0 ? 1 : 0)
                if hv > config.maxCantilever { continue }
                if config.thinLinkBreaks && dy == 0 && !isThick(world, v, dx: dx, dz: dz) {
                    continue
                }
                result.dist[v] = du + 1
                result.horizontal[v] = hv
                queue.append(v)
            }
        }
        return result
    }

    /// 垂直于扩散方向的厚度检查：细于 2 格的水平连接不能传递支撑
    private func isThick(_ world: VoxelWorld, _ v: VoxelCoord,
                         dx: Int, dz: Int) -> Bool {
        let lateral: [(Int, Int, Int)]
        if dx != 0 {
            lateral = [(0, 0, 1), (0, 0, -1), (0, 1, 0), (0, -1, 0)]
        } else {
            lateral = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0)]
        }
        for (ax, ay, az) in lateral {
            if world.get(v.x + ax, v.y + ay, v.z + az) != 0 { return true }
        }
        return false
    }

    /// 逐列从上向下累加荷载，找出超载体素（断裂候选）。
    /// 移除它们后由调用方重新 solve，形成逐层连锁坍塌。
    public func overloaded(_ world: VoxelWorld, support: SupportResult) -> [VoxelCoord] {
        guard config.loadEnabled else { return [] }
        struct ColumnKey: Hashable { let x: Int; let z: Int }
        var columns: [ColumnKey: [VoxelCoord]] = [:]
        for key in world.sortedChunkKeys {
            guard let chunk = world.chunk(at: key) else { continue }
            for z in 0..<Chunk.size {
                for y in 0..<Chunk.size {
                    for x in 0..<Chunk.size {
                        guard chunk.get(x, y, z) != 0 else { continue }
                        let c = VoxelCoord(key.x * Chunk.size + x,
                                           key.y * Chunk.size + y,
                                           key.z * Chunk.size + z)
                        columns[ColumnKey(x: c.x, z: c.z), default: []].append(c)
                    }
                }
            }
        }
        var out: [VoxelCoord] = []
        for (_, var cells) in columns {
            cells.sort { $0.y > $1.y }
            var load = 0
            for c in cells {
                let m = world.get(c.x, c.y, c.z)
                load += MaterialStrength.weight(m)
                if load > MaterialStrength.limit(m) && c.y > config.groundLevel {
                    out.append(c)
                }
            }
        }
        return out.sorted()
    }

    /// 6 邻接连通分量（把新分出的碎块分组）
    public func components(_ cells: Set<VoxelCoord>) -> [[VoxelCoord]] {
        var remaining = cells
        var out: [[VoxelCoord]] = []
        while let seed = remaining.min() {
            remaining.remove(seed)
            var group = [seed]
            var queue = [seed]
            var head = 0
            while head < queue.count {
                let u = queue[head]; head += 1
                for (dx, dy, dz) in VoxelCoord.neighbors {
                    let v = u.offset(dx, dy, dz)
                    if remaining.remove(v) != nil {
                        group.append(v)
                        queue.append(v)
                    }
                }
            }
            out.append(group.sorted())
        }
        return out
    }
}
