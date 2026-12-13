import Foundation

/// 原创网格大都会「格栅湾」（Gridhaven）。
///
/// 借鉴曼哈顿式棋盘街区、南北大道 / 东西街、退台塔冠与中央绿廊的**意象**，
/// 但街区编号、楼体、配色、地标、名称全部原创，不还原任何真实城市、街区或建筑，
/// 也不使用任何受版权保护的素材。
///
/// 与 `StructureSolver` 的硬性约定（保证「一进去绝不自动坍塌」）：
///  1. `y = 0` 整层铺满 `ground`，每个地面体素都是支撑源；
///  2. 每栋楼四角有从 `y = 1` **贯通到屋顶**的 2×2 承重柱，竖直路径 hv 恒为 0；
///  3. 楼板、立面、屋顶的最大水平跨度 ≤ 20，小于求解器的悬挑上限 28；
///  4. 玻璃窗带始终嵌在连续墙带内，不会被误判为「细连接断裂」。
///
/// 全部为确定性整数 hash + 循环，Linux / CI 无头可复现、可断言。
public enum Gridhaven {
    /// 城区半径（体素）。世界坐标 × 0.1 即米，故城区约 14.4 m × 14.4 m。
    public static let half = 72
    /// 街区节距
    public static let pitch = 36
    /// 4 × 4 棋盘街区
    public static let blocks = 4
    /// 层高（体素）
    public static let floorHeight = 9
    /// 与本地图配套的求解器悬挑上限。实测：16 时初始悬空 0 且破坏仍能坍塌；
    /// 12 会让初始悬空 756（一进去自己塌），18 以上炸了也不塌。
    /// App 构造 `DestructionSim` 时必须显式传 `SolverConfig(maxCantilever: Gridhaven.maxCantilever, loadEnabled: false)`。
    public static let maxCantilever = 16

    /// 街区基准坐标
    @inline(__always)
    public static func blockOrigin(_ i: Int) -> Int { -half + i * pitch }

    /// 街区内域（含人行道与楼），闭区间
    @inline(__always)
    public static func blockInner(_ i: Int) -> (Int, Int) {
        let b = blockOrigin(i)
        return (b + 5, b + 30)
    }

    /// 楼 footprint（街区内退界 3 格），闭区间
    @inline(__always)
    public static func towerFootprint(_ i: Int) -> (Int, Int) {
        let b = blockOrigin(i)
        return (b + 8, b + 27)
    }

    /// 中央 2×2 街区做成原创「长绿廊」（Meridian Green）
    @inline(__always)
    public static func isPark(_ i: Int, _ j: Int) -> Bool {
        (i == 1 || i == 2) && (j == 1 || j == 2)
    }

    /// 确定性整数 hash（非负、无溢出未定义行为）
    @inline(__always)
    public static func hash(_ a: Int, _ b: Int, _ salt: Int) -> Int {
        let v = a &* 73856093 ^ b &* 19349663 ^ salt &* 2654435761
        return Int(UInt(bitPattern: v) & 0x7fff_ffff)
    }

    /// 四栋原创立面方案：全部原创配色，只是体素材质组合
    public enum Facade: UInt8, CaseIterable {
        case brickLoft      // 红砖 loft + 玻璃窗带
        case glassCurtain   // 玻璃幕墙 + 混凝土竖梃
        case concreteGrid   // 混凝土网格 + 深窗
        case steelFrame     // 钢框架 + 青玻璃
    }
}

extension StageScene {
    /// 阶段 3 主场景：原创网格大都会。App 用它替代阶段 1 的孤楼广场。
    public static func makeCity() -> VoxelWorld { Gridhaven.make() }
}

extension Gridhaven {
    public static func make() -> VoxelWorld {
        var w = VoxelWorld()

        // 1) 地基：y = 0 单整层 ground，每个格点都是支撑源
        w.fill(x0: -half, x1: half - 1, y0: 0, y1: 0,
               z0: -half, z1: half - 1, material: Material.ground.rawValue)

        // 2) 棋盘街道（y = 1）：沥青路面 + 人行道 + 车道中线 + 路口斑马线
        buildStreets(&w)

        // 3) 街区：中央 2×2 绿廊，其余 12 个街区各一栋错落楼
        for i in 0..<blocks {
            for j in 0..<blocks {
                if isPark(i, j) {
                    buildPark(&w, i: i, j: j)
                } else {
                    buildTower(&w, i: i, j: j)
                }
            }
        }
        return w
    }

    // MARK: - 街道

    private static func buildStreets(_ w: inout VoxelWorld) {
        // 街道 = 城区减去所有街区内域。逐街区画「街区右侧 + 上侧」的 5 格宽道路带，
        // 再加上城区最外圈的边框街道。
        for i in 0..<blocks {
            let b = blockOrigin(i)
            let laneX0 = b + pitch - 5      // 该街区右侧道路
            let laneX1 = b + pitch - 1
            w.fill(x0: laneX0, x1: laneX1, y0: 1, y1: 1,
                   z0: -half, z1: half - 1, material: Material.steel.rawValue)
            w.fill(x0: -half, x1: half - 1, y0: 1, y1: 1,
                   z0: laneX0, z1: laneX1, material: Material.steel.rawValue)
        }
        // 南侧 / 西侧边框街
        w.fill(x0: -half, x1: -half + 4, y0: 1, y1: 1,
               z0: -half, z1: half - 1, material: Material.steel.rawValue)
        w.fill(x0: -half, x1: half - 1, y0: 1, y1: 1,
               z0: -half, z1: -half + 4, material: Material.steel.rawValue)

        // 人行道：每个街区内域最外一圈
        for i in 0..<blocks {
            let (a, b) = blockInner(i)
            for j in 0..<blocks {
                let (c, d) = blockInner(j)
                w.fill(x0: a, x1: b, y0: 1, y1: 1, z0: c, z1: c,
                       material: Material.concrete.rawValue)
                w.fill(x0: a, x1: b, y0: 1, y1: 1, z0: d, z1: d,
                       material: Material.concrete.rawValue)
                w.fill(x0: a, x1: a, y0: 1, y1: 1, z0: c + 1, z1: d - 1,
                       material: Material.concrete.rawValue)
                w.fill(x0: b, x1: b, y0: 1, y1: 1, z0: c + 1, z1: d - 1,
                       material: Material.concrete.rawValue)
            }
        }

        // 车道中线：每条道路中心画虚线（每 4 格亮 2 格）
        for i in 0..<blocks {
            let b = blockOrigin(i)
            let mx = b + pitch - 3
            for z in stride(from: -half, to: half, by: 4) {
                w.fill(x0: mx, x1: mx, y0: 1, y1: 1, z0: z, z1: min(z + 1, half - 1),
                       material: Material.concrete.rawValue)
            }
            for x in stride(from: -half, to: half, by: 4) {
                w.fill(x0: x, x1: min(x + 1, half - 1), y0: 1, y1: 1, z0: mx, z1: mx,
                       material: Material.concrete.rawValue)
            }
        }

        // 路口斑马线：街区交点处的横向亮条
        for i in 0..<blocks {
            for j in 0..<blocks {
                let bx = blockOrigin(i) + pitch - 3
                let bz = blockOrigin(j) + pitch - 3
                for t in -2...2 {
                    w.fill(x0: bx - 4, x1: bx - 2, y0: 1, y1: 1,
                           z0: bz + t, z1: bz + t, material: Material.concrete.rawValue)
                    w.fill(x0: bx + 2, x1: bx + 4, y0: 1, y1: 1,
                           z0: bz + t, z1: bz + t, material: Material.concrete.rawValue)
                    w.fill(x0: bx + t, x1: bx + t, y0: 1, y1: 1,
                           z0: bz - 4, z1: bz - 2, material: Material.concrete.rawValue)
                    w.fill(x0: bx + t, x1: bx + t, y0: 1, y1: 1,
                           z0: bz + 2, z1: bz + 4, material: Material.concrete.rawValue)
                }
            }
        }
    }

    // MARK: - 中央绿廊

    private static func buildPark(_ w: inout VoxelWorld, i: Int, j: Int) {
        let (x0, x1) = blockInner(i)
        let (z0, z1) = blockInner(j)

        // 草地
        w.fill(x0: x0 + 1, x1: x1 - 1, y0: 1, y1: 1, z0: z0 + 1, z1: z1 - 1,
               material: Material.ground.rawValue)

        // 原创「镜池」：绿廊内一个矩形浅水池
        let px0 = x0 + 7, px1 = x1 - 7, pz0 = z0 + 7, pz1 = z1 - 7
        w.fill(x0: px0, x1: px1, y0: 1, y1: 1, z0: pz0, z1: pz1,
               material: Material.glass.rawValue)

        // 十字步道（木色）
        let mx = (x0 + x1) / 2, mz = (z0 + z1) / 2
        w.fill(x0: x0 + 1, x1: x1 - 1, y0: 1, y1: 1, z0: mz, z1: mz,
               material: Material.wood.rawValue)
        w.fill(x0: mx, x1: mx, y0: 1, y1: 1, z0: z0 + 1, z1: z1 - 1,
               material: Material.wood.rawValue)

        // 体素树：确定性布点，树干 + 5×5×3 树冠
        for tz in stride(from: z0 + 3, through: z1 - 3, by: 7) {
            for tx in stride(from: x0 + 3, through: x1 - 3, by: 7) {
                let h = hash(tx, tz, 91)
                // 池子与步道上不种树
                if tx >= px0 - 1 && tx <= px1 + 1 && tz >= pz0 - 1 && tz <= pz1 + 1 { continue }
                if tx == mx || tz == mz { continue }
                if h % 5 == 0 { continue }
                let trunk = 3 + h % 3
                w.fill(x0: tx, x1: tx, y0: 1, y1: trunk, z0: tz, z1: tz,
                       material: Material.wood.rawValue)
                w.fill(x0: tx - 2, x1: tx + 2, y0: trunk + 1, y1: trunk + 3,
                       z0: tz - 2, z1: tz + 2, material: Material.ground.rawValue)
            }
        }

        // 绿廊四角的原创凉亭（低矮，混凝土 + 玻璃）
        for (cx, cz) in [(x0 + 3, z0 + 3), (x1 - 3, z0 + 3),
                         (x0 + 3, z1 - 3), (x1 - 3, z1 - 3)] {
            w.fill(x0: cx - 1, x1: cx + 1, y0: 1, y1: 1, z0: cz - 1, z1: cz + 1,
                   material: Material.concrete.rawValue)
            w.fill(x0: cx - 1, x1: cx + 1, y0: 4, y1: 4, z0: cz - 1, z1: cz + 1,
                   material: Material.concrete.rawValue)
            for y in 2...3 {
                w.set(cx - 1, y, cz - 1, Material.concrete.rawValue)
                w.set(cx + 1, y, cz - 1, Material.glass.rawValue)
                w.set(cx - 1, y, cz + 1, Material.glass.rawValue)
                w.set(cx + 1, y, cz + 1, Material.concrete.rawValue)
            }
        }
    }

    // MARK: - 楼

    private static func buildTower(_ w: inout VoxelWorld, i: Int, j: Int) {
        let (x0, x1) = towerFootprint(i)
        let (z0, z1) = towerFootprint(j)
        let h = hash(i, j, 17)
        let floors = 5 + h % 10                       // 5 ~ 14 层，天际线错落
        let top = floors * floorHeight
        let facade = Facade.allCases[(h / 7) % Facade.allCases.count]

        let frame: UInt8
        let wall: UInt8
        let slab: UInt8
        switch facade {
        case .brickLoft:
            frame = Material.concrete.rawValue; wall = Material.brick.rawValue
            slab = Material.concrete.rawValue
        case .glassCurtain:
            frame = Material.concrete.rawValue; wall = Material.glass.rawValue
            slab = Material.steel.rawValue
        case .concreteGrid:
            frame = Material.concrete.rawValue; wall = Material.concrete.rawValue
            slab = Material.concrete.rawValue
        case .steelFrame:
            frame = Material.steel.rawValue; wall = Material.steel.rawValue
            slab = Material.steel.rawValue
        }

        // 四角 2×2 贯通承重柱：从 y=1 一直到屋顶，竖直支撑路径 hv 恒为 0
        let corners: [(Int, Int)] = [
            (x0 + 1, z0 + 1), (x1 - 2, z0 + 1),
            (x0 + 1, z1 - 2), (x1 - 2, z1 - 2)
        ]
        for (cx, cz) in corners {
            w.fill(x0: cx, x1: cx + 1, y0: 1, y1: top, z0: cz, z1: cz + 1,
                   material: frame)
        }

        for f in 1...floors {
            let y = f * floorHeight

            // 环形楼板（外圈 3 格宽，内部空心，省体素且不影响外观）
            w.fill(x0: x0, x1: x1, y0: y, y1: y, z0: z0, z1: z0 + 2, material: slab)
            w.fill(x0: x0, x1: x1, y0: y, y1: y, z0: z1 - 2, z1: z1, material: slab)
            w.fill(x0: x0, x1: x0 + 2, y0: y, y1: y, z0: z0 + 3, z1: z1 - 3, material: slab)
            w.fill(x0: x1 - 2, x1: x1, y0: y, y1: y, z0: z0 + 3, z1: z1 - 3, material: slab)

            // 立面窗带：3 体素高的外圈环，玻璃按窗位嵌入连续墙带内
            for yy in (y + 1)...(y + 3) {
                let isGlassRow = (yy == y + 2)
                // 前后两面
                for x in x0...x1 {
                    let m = facadeMaterial(facade: facade, wall: wall, frame: frame,
                                           isGlassRow: isGlassRow, along: x - x0)
                    w.set(x, yy, z0, m)
                    w.set(x, yy, z1, m)
                }
                // 左右两面
                for z in (z0 + 1)...(z1 - 1) {
                    let m = facadeMaterial(facade: facade, wall: wall, frame: frame,
                                           isGlassRow: isGlassRow, along: z - z0)
                    w.set(x0, yy, z, m)
                    w.set(x1, yy, z, m)
                }
            }
        }

        // 屋顶：铺满 1 层
        w.fill(x0: x0, x1: x1, y0: top, y1: top, z0: z0, z1: z1, material: slab)

        // 原创退台塔冠：中心 8×8 的空心环向上 8 格 + 顶盖
        let cx = (x0 + x1) / 2, cz = (z0 + z1) / 2
        let tx0 = cx - 4, tx1 = cx + 4, tz0 = cz - 4, tz1 = cz + 4
        for y in (top + 1)...(top + 8) {
            w.fill(x0: tx0, x1: tx1, y0: y, y1: y, z0: tz0, z1: tz0, material: frame)
            w.fill(x0: tx0, x1: tx1, y0: y, y1: y, z0: tz1, z1: tz1, material: frame)
            w.fill(x0: tx0, x1: tx0, y0: y, y1: y, z0: tz0 + 1, z1: tz1 - 1, material: frame)
            w.fill(x0: tx1, x1: tx1, y0: y, y1: y, z0: tz0 + 1, z1: tz1 - 1, material: frame)
        }
        w.fill(x0: tx0, x1: tx1, y0: top + 9, y1: top + 9, z0: tz0, z1: tz1,
               material: slab)

        // 屋顶水箱（原创化纽约意象）+ 钢天线
        w.fill(x0: cx - 1, x1: cx + 1, y0: top + 10, y1: top + 13,
               z0: cz - 1, z1: cz + 1, material: Material.wood.rawValue)
        w.fill(x0: cx, x1: cx, y0: top + 14, y1: top + 20,
               z0: cz, z1: cz, material: Material.steel.rawValue)
    }

    /// 四种原创立面的材质分布：竖梃、实墙、玻璃窗带。
    /// 玻璃始终嵌在连续墙带内，因此不会被求解器误判为「细连接断裂」。
    @inline(__always)
    private static func facadeMaterial(facade: Facade, wall: UInt8, frame: UInt8,
                                       isGlassRow: Bool, along: Int) -> UInt8 {
        let mullion = (along % 5 == 0)   // 每 5 格一根原创竖梃
        switch facade {
        case .glassCurtain:
            // 玻璃幕墙：混凝土竖梃 + 通高玻璃
            return mullion ? frame : Material.glass.rawValue
        case .steelFrame:
            // 钢框架：钢竖梃 + 窗带玻璃
            return mullion ? frame : (isGlassRow ? Material.glass.rawValue : wall)
        case .brickLoft, .concreteGrid:
            // 砖 / 混凝土：实墙 + 窗带玻璃（窗间墙保留）
            return isGlassRow ? (mullion ? wall : Material.glass.rawValue) : wall
        }
    }
}
