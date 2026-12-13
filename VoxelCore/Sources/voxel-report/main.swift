import Foundation
import VoxelCore

/// 无头场景统计与性能基准：CI 与本地都能跑。
/// 关键门禁：城市地图初始 solve 后悬空体素必须为 0（否则一进去自己塌）。
let t0 = Date().timeIntervalSince1970
let world = StageScene.makeCity()
let t1 = Date().timeIntervalSince1970

let solver = StructureSolver(config: SolverConfig(maxCantilever: Gridhaven.maxCantilever,
                                                   loadEnabled: false))
let support = solver.solve(world)
let t2 = Date().timeIntervalSince1970

let meshes = GreedyMesh.buildAll(world: world)
let t3 = Date().timeIntervalSince1970
let quads = meshes.reduce(0) { $0 + GreedyMesh.quadCount(vertices: $1.vertices) }
let vertices = meshes.reduce(0) { $0 + $1.vertices.count / GreedyMesh.floatsPerVertex }

print("格栅湾 Gridhaven · 场景统计")
print("  体素数        : \(world.solidCount)")
print("  分块数        : \(world.chunkCount)")
print("  网格分块数    : \(meshes.count)")
print("  合并后四边形  : \(quads)")
print("  顶点数        : \(vertices)")
let naive = world.solidCount * 6
let ratio = Double(naive) / Double(max(quads, 1))
print("  合并比        : \(String(format: "%.1f", ratio))x")
print("  初始悬空体素  : \(support.unsupportedCount(in: world))  ← 必须为 0")
print("  生成耗时      : \(String(format: "%.0f", (t1 - t0) * 1000)) ms")
print("  支撑求解耗时  : \(String(format: "%.0f", (t2 - t1) * 1000)) ms")
print("  网格生成耗时  : \(String(format: "%.0f", (t3 - t2) * 1000)) ms")

// 悬挑上限敏感度：确认放宽后初始稳定、且收紧会开始产生悬空
print("  悬挑上限扫描  :")
for limit in [8, 12, 16, 20, 24, 28] {
    let s = StructureSolver(config: SolverConfig(maxCantilever: limit, loadEnabled: false))
    let r = s.solve(world)
    print("    maxCantilever=\(limit) → 悬空 \(r.unsupportedCount(in: world))")
}

// 破坏核心无头冒烟：炸一次并跑到稳定（小场景，快速）
var small = VoxelWorld()
small.fill(x0: -8, x1: 8, y0: 0, y1: 0, z0: -8, z1: 8, material: Material.ground.rawValue)
for f in 1...6 {
    let y = f * 4
    small.fill(x0: -5, x1: 5, y0: y, y1: y, z0: -5, z1: 5, material: Material.concrete.rawValue)
    for (cx, cz) in [(-4, -4), (4, -4), (-4, 4), (4, 4)] {
        small.fill(x0: cx, x1: cx, y0: y - 3, y1: y - 1, z0: cz, z1: cz,
                   material: Material.concrete.rawValue)
    }
}
let sim = DestructionSim(world: small, config: SolverConfig(loadEnabled: false))
sim.explode(at: VoxelCoord(-4, 2, -4), radius: 4, power: 6000)
let report = sim.drain()
print("破坏核心       : 悬空体素 \(report.unsupportedVoxels)，悬空碎块 \(report.floatingDebris)，卡死预兆 \(report.stuckOmens)")
print("               : 收敛=\(report.isClean)，日志 \(sim.log.count) 条，剩余体素 \(sim.world.solidCount)")

// 城市破坏冒烟：用「拆楼铁球」级威力炸一栋楼底部，确认主动破坏仍能触发坍塌
print("  城市破坏灵敏度 :")
for limit in [16, 18, 20, 24, 28] {
    let city = StageScene.makeCity()
    let cs = DestructionSim(world: city,
                            config: SolverConfig(maxCantilever: limit, loadEnabled: false))
    let px = Gridhaven.towerFootprint(0).0 + 1
    let pz = Gridhaven.towerFootprint(0).0 + 1
    cs.explode(at: VoxelCoord(px, 4, pz), radius: 9, power: 26000)
    cs.processPending(budget: Int.max)
    print("    maxCantilever=\(limit) → 坍塌碎块 \(cs.debris.count) 组，悬空 \(cs.floatingReport().unsupportedVoxels)")
}
