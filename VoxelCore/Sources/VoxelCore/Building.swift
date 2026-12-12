/// 参数化建筑生成。阶段 1 先用它造一栋 8 层测试楼作为第一人称场景。
///
/// 全部为确定性循环，不使用随机数种子之外的任何外部资源，
/// 因此 Linux 无头测试可以直接断言体素数与材质分布。
public struct BuildingSpec: Sendable {
    public var floors: Int
    public var floorHeight: Int      // 每层高度（体素）
    public var width: Int            // x 方向（体素）
    public var depth: Int            // z 方向（体素）
    public var columnSpacing: Int    // 柱距（体素）
    public var columnHalf: Int       // 柱截面半宽
    public var frame: UInt8          // 柱 / 梁
    public var wall: UInt8
    public var slab: UInt8

    public init(floors: Int = 8,
                floorHeight: Int = 20,
                width: Int = 60,
                depth: Int = 60,
                columnSpacing: Int = 18,
                columnHalf: Int = 1,
                frame: UInt8 = Material.concrete.rawValue,
                wall: UInt8 = Material.brick.rawValue,
                slab: UInt8 = Material.concrete.rawValue) {
        self.floors = floors
        self.floorHeight = floorHeight
        self.width = width
        self.depth = depth
        self.columnSpacing = columnSpacing
        self.columnHalf = columnHalf
        self.frame = frame
        self.wall = wall
        self.slab = slab
    }

    /// 柱中心坐标（闭区间内均匀布置，含两侧边柱）
    public func columnCenters(extent: Int) -> [Int] {
        let half = extent / 2
        var out: [Int] = []
        var p = -half + columnHalf + 2
        while p <= half - columnHalf - 2 {
            out.append(p)
            p += columnSpacing
        }
        if let last = out.last, last < half - columnHalf - 2 {
            out.append(half - columnHalf - 2)
        }
        return out
    }
}

public enum StageScene {
    /// 阶段 1 场景：8 层测试楼 + 一栋小附楼 + 地面道路。
    public static func makeStage1(spec: BuildingSpec = BuildingSpec()) -> VoxelWorld {
        var w = VoxelWorld()

        // 地面：3 体素厚（30 cm），足够大的广场；y=0 层是承重求解器的地基源
        w.fill(x0: -80, x1: 80, y0: 0, y1: 2, z0: -80, z1: 80,
               material: Material.ground.rawValue)

        // 原创配色道路：横穿广场的浅色混凝土带 + 两侧钢质路缘
        w.fill(x0: -80, x1: 80, y0: 3, y1: 3, z0: -6, z1: 6,
               material: Material.concrete.rawValue)
        w.fill(x0: -80, x1: 80, y0: 3, y1: 3, z0: -7, z1: -7,
               material: Material.steel.rawValue)
        w.fill(x0: -80, x1: 80, y0: 3, y1: 3, z0: 7, z1: 7,
               material: Material.steel.rawValue)

        buildTower(&w, spec: spec, originX: -spec.width / 2, originZ: -spec.depth / 2)

        // 旁边一栋低矮附楼：原创砖木结构，作为场景参照物
        var annex = BuildingSpec(floors: 3, floorHeight: 16, width: 28, depth: 28,
                                columnSpacing: 12, columnHalf: 1,
                                frame: Material.wood.rawValue,
                                wall: Material.brick.rawValue,
                                slab: Material.wood.rawValue)
        annex.columnSpacing = 12
        buildTower(&w, spec: annex, originX: 40, originZ: -14)

        return w
    }

    /// 生成单栋楼：楼板、柱、外墙窗带、边梁、屋顶设备。
    public static func buildTower(_ w: inout VoxelWorld, spec: BuildingSpec,
                                  originX: Int, originZ: Int) {
        let x0 = originX, x1 = originX + spec.width - 1
        let z0 = originZ, z1 = originZ + spec.depth - 1
        let top = spec.floors * spec.floorHeight

        // 楼板（含屋顶）
        for f in 1...spec.floors {
            let y = f * spec.floorHeight
            w.fill(x0: x0, x1: x1, y0: y, y1: y + 1, z0: z0, z1: z1,
                   material: spec.slab)
            // 边梁：沿楼板外圈一圈钢 / 木色构件
            w.fill(x0: x0, x1: x1, y0: y + 2, y1: y + 2, z0: z0, z1: z0,
                   material: spec.frame)
            w.fill(x0: x0, x1: x1, y0: y + 2, y1: y + 2, z0: z1, z1: z1,
                   material: spec.frame)
            w.fill(x0: x0, x1: x0, y0: y + 2, y1: y + 2, z0: z0, z1: z1,
                   material: spec.frame)
            w.fill(x0: x1, x1: x1, y0: y + 2, y1: y + 2, z0: z0, z1: z1,
                   material: spec.frame)
        }

        // 柱：从上到下贯通，截面 (2*columnHalf+1)²
        let cxs = spec.columnCenters(extent: spec.width)
        let czs = spec.columnCenters(extent: spec.depth)
        for cx in cxs {
            for cz in czs {
                let ax = x0 + spec.width / 2 + cx
                let az = z0 + spec.depth / 2 + cz
                w.fill(x0: ax - spec.columnHalf, x1: ax + spec.columnHalf,
                       y0: 3, y1: top + 1,
                       z0: az - spec.columnHalf, z1: az + spec.columnHalf,
                       material: spec.frame)
            }
        }

        // 外墙 + 玻璃窗带（每层中段开窗）
        for f in 0..<spec.floors {
            let base = f * spec.floorHeight + 3
            let height = spec.floorHeight - 4
            let yTop = base + height - 1
            // 前后两面
            for y in base...yTop {
                for x in x0...x1 {
                    let isWindow = (y >= base + 5 && y <= base + 10) && (x % 10 >= 3 && x % 10 <= 6)
                    let m: UInt8 = isWindow ? Material.glass.rawValue : spec.wall
                    w.set(x, y, z0, m)
                    w.set(x, y, z1, m)
                }
            }
            // 左右两面
            for y in base...yTop {
                for z in z0...z1 {
                    let isWindow = (y >= base + 5 && y <= base + 10) && (z % 10 >= 3 && z % 10 <= 6)
                    let m: UInt8 = isWindow ? Material.glass.rawValue : spec.wall
                    w.set(x0, y, z, m)
                    w.set(x1, y, z, m)
                }
            }
        }

        // 屋顶设备：木色箱体 + 钢天线
        let cx = (x0 + x1) / 2, cz = (z0 + z1) / 2
        w.fill(x0: cx - 4, x1: cx + 4, y0: top + 2, y1: top + 6,
               z0: cz - 4, z1: cz + 4, material: spec.frame)
        w.fill(x0: cx, x1: cx, y0: top + 7, y1: top + 14,
               z0: cz, z1: cz, material: Material.steel.rawValue)
    }
}
