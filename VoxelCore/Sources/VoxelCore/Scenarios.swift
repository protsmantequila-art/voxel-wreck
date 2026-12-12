import Foundation

/// 建筑生成器 + 确定性复现场景。
public struct BuildingSpec {
    public var footprint: Int32 = 100     // 平面边长（体素）
    public var floors: Int32 = 8
    public var floorHeight: Int32 = 30    // 层高（体素）= 3 m
    public var slabThickness: Int32 = 2
    public var columnSize: Int32 = 4      // 柱截面边长 = 40 cm
    public var columnsPerSide: Int32 = 4
    public var origin: Int32 = 14

    public init() {}
}

public enum BuildingBuilder {
    /// 生成 8 层楼。返回占用的体素数。
    @discardableResult
    public static func build(grid: VoxelGrid, spec: BuildingSpec = BuildingSpec()) -> Int {
        let o = spec.origin
        let f = spec.footprint
        // 地基层：整层
        for x in 0..<grid.sx { for y in 0..<grid.sy {
            grid.set(x, y, 0, .ground)
        }}
        var count = 0
        let colOffsets: [Int32] = {
            let n = spec.columnsPerSide
            let usable = f - spec.columnSize
            return (0..<n).map { o + 2 + Int32(Double(usable - 2) * Double($0) / Double(max(n - 1, 1))) }
        }()

        for floor in 0..<spec.floors {
            let base = 1 + floor * spec.floorHeight
            let top = base + spec.floorHeight - 1
            let slabStart = top - spec.slabThickness + 1

            // 楼板（混凝土）
            for z in slabStart...top {
                for y in o..<(o + f) { for x in o..<(o + f) {
                    if grid.set(x, y, z, .concrete) { count += 1 }
                }}
            }
            // 柱（混凝土，底部两层用钢骨）
            let colMat: Material = floor < 2 ? .steel : .concrete
            for cx in colOffsets { for cy in colOffsets {
                for z in base..<slabStart {
                    for y in cy..<(cy + spec.columnSize) { for x in cx..<(cx + spec.columnSize) {
                        if grid.set(x, y, z, colMat) { count += 1 }
                    }}
                }
            }}
            // 外墙（砖）+ 玻璃窗
            for z in base..<slabStart {
                let isWindowBand = (z - base) >= 8 && (z - base) < 20
                for i in 0..<f {
                    let a = o + i
                    let edge = i < 2 || i >= f - 2
                    let m: Material = (isWindowBand && !edge && (i % 10 >= 3 && i % 10 < 8)) ? .glass : .brick
                    for (x, y) in [(a, o), (a, o + f - 1), (o, a), (o + f - 1, a)] {
                        if grid.set(x, y, z, m) { count += 1 }
                    }
                }
            }
            // 钢梁（楼板下方沿柱网）
            for z in (slabStart - 2)..<slabStart {
                for cy in colOffsets {
                    for x in o..<(o + f) { for dy in 0..<spec.columnSize {
                        if grid.set(x, cy + dy, z, .steel) { count += 1 }
                    }}
                }
                for cx in colOffsets {
                    for y in o..<(o + f) { for dx in 0..<spec.columnSize {
                        if grid.set(cx + dx, y, z, .steel) { count += 1 }
                    }}
                }
            }
        }
        return count
    }
}

/// 场景事件：时间 + 动作。
public struct ScenarioEvent {
    public let time: Float
    public let action: (Simulation) -> Void
    public init(time: Float, action: @escaping (Simulation) -> Void) { self.time = time; self.action = action }
}

public struct Scenario {
    public let name: String
    public let summary: String
    public let events: [ScenarioEvent]
    public let spec: BuildingSpec
    public let duration: Float

    public init(name: String, summary: String, spec: BuildingSpec = BuildingSpec(),
                duration: Float = 30, events: [ScenarioEvent]) {
        self.name = name
        self.summary = summary
        self.spec = spec
        self.duration = duration
        self.events = events
    }

    public static func worldSize(for spec: BuildingSpec) -> (sx: Int32, sy: Int32, sz: Int32) {
        let side = spec.origin + spec.footprint + spec.origin
        let height = 1 + spec.floors * spec.floorHeight + 8
        return (side, side, height)
    }
}

public enum Scenarios {
    /// Int → Int32 的索引便捷方法。
    private static func idx(_ g: VoxelGrid, _ x: Int, _ y: Int, _ z: Int) -> Int {
        g.index(Int32(x), Int32(y), Int32(z))
    }
    /// 炸底层承重柱：炸掉底层全部 16 根柱，楼体只能靠外墙承重 → 逐层连锁坍塌。
    public static func blastColumns() -> Scenario {
        Scenario(name: "炸底层承重柱", summary: "8 层楼，炸掉底层全部 16 根承重柱，荷载转给外墙后逐层连锁坍塌", events: [
            ScenarioEvent(time: 0.5) { sim in
                var removed: [Int] = []
                for cx in [16, 47, 78, 108] { for cy in [16, 47, 78, 108] {
                    for z in 1..<29 { for y in cy..<(cy + 4) { for x in cx..<(cx + 4) {
                        removed.append(Scenarios.idx(sim.grid, x, y, z))
                    }}}
                }}
                sim.removeVoxels(removed, reason: "炸底层承重柱")
            }
        ])
    }

    /// 削成单点支撑：底层只留一根柱，并且削成单体素宽。
    public static func singleLeg() -> Scenario {
        Scenario(name: "削成单点支撑", summary: "底层只保留一根柱且削成单体素宽（细连接必须断）", events: [
            ScenarioEvent(time: 0.5) { sim in
                var removed: [Int] = []
                let g = sim.grid
                for z in 1..<29 {
                    for y in 14..<114 { for x in 14..<114 {
                        let idx = Scenarios.idx(g, x, y, z)
                        // 保留 (16..17,16..17) 这一个 2×2 柱位，其余全部移除
                        let keep = (x >= 16 && x < 18 && y >= 16 && y < 18)
                        if !keep { removed.append(idx) }
                    }}
                }
                sim.removeVoxels(removed, reason: "削成单点支撑")
                // 再把这根柱削成单体素宽
                var thin: [Int] = []
                for z in 1..<29 { for y in 16..<18 { for x in 16..<18 {
                    if !(x == 16 && y == 16) { thin.append(Scenarios.idx(g, x, y, z)) }
                }}}
                sim.removeVoxels(thin, reason: "削成单体素宽")
            }
        ])
    }

    /// 斜切：沿斜面切掉下半部分。
    public static func diagonalCut() -> Scenario {
        Scenario(name: "斜切", summary: "沿 45° 斜面切掉楼体下半部分，制造悬挑与偏心荷载", events: [
            ScenarioEvent(time: 0.5) { sim in
                let g = sim.grid
                var removed: [Int] = []
                for z in 1..<60 {
                    for y in 14..<114 { for x in 14..<114 {
                        if Int32(z) < 1 + (x - 14) {   // 斜面：越高越靠右
                            removed.append(Scenarios.idx(g, x, y, z))
                        }
                    }}
                }
                sim.removeVoxels(removed, reason: "斜切")
            }
        ])
    }

    /// 炸地基：炸掉建筑下方一块地基，验证“支撑只来自地基、不含世界边界”。
    public static func blastFoundation() -> Scenario {
        Scenario(name: "炸地基", summary: "炸掉建筑下方一块地基，验证支撑只来自地基、不含世界边界", events: [
            ScenarioEvent(time: 0.5) { sim in
                var removed: [Int] = []
                for y in 34..<94 { for x in 34..<94 {
                    removed.append(Scenarios.idx(sim.grid, x, y, 0))
                }}
                sim.removeGroundVoxels(removed, reason: "炸地基")
            }
        ])
    }

    /// 连锁爆炸：三处依次引爆。
    public static func chainExplosion() -> Scenario {
        Scenario(name: "连锁爆炸", summary: "三处炸点依次引爆，验证连锁坍塌与预兆不可取消", events: [
            ScenarioEvent(time: 0.5) { sim in
                sim.explode(center: Vec3(3.0, 3.0, 1.5), radius: 1.6, power: 4)
            },
            ScenarioEvent(time: 1.2) { sim in
                sim.explode(center: Vec3(9.0, 3.0, 1.5), radius: 1.6, power: 4)
            },
            ScenarioEvent(time: 1.9) { sim in
                sim.explode(center: Vec3(6.0, 9.0, 1.5), radius: 1.8, power: 5)
            },
            ScenarioEvent(time: 2.6) { sim in
                sim.explode(center: Vec3(6.0, 6.0, 9.0), radius: 2.2, power: 6)
            }
        ])
    }

    /// 碎块堆叠：多层楼板整体下坠后堆叠。
    public static func debrisStacking() -> Scenario {
        Scenario(name: "碎块堆叠", summary: "整层楼板脱落并层层堆叠，验证堆叠稳定与并回场景", events: [
            ScenarioEvent(time: 0.5) { sim in
                let g = sim.grid
                var removed: [Int] = []
                // 移除 1~2 层的所有柱和墙，只留楼板 → 楼板整体下坠堆叠
                for z in 1..<59 {
                    for y in 14..<114 { for x in 14..<114 {
                        let m = g.material(Int32(x), Int32(y), Int32(z))
                        if m == .steel || m == .concrete || m == .brick || m == .glass {
                            let inSlab = (z >= 28 && z <= 29) || (z >= 58 && z <= 59)
                            if !inSlab { removed.append(Scenarios.idx(g, x, y, z)) }
                        }
                    }}
                }
                sim.removeVoxels(removed, reason: "拆掉柱墙只留楼板")
            }
        ])
    }

    public static func all() -> [Scenario] {
        [blastColumns(), singleLeg(), diagonalCut(), blastFoundation(), chainExplosion(), debrisStacking()]
    }
}
