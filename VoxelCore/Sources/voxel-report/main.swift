import Foundation
import VoxelCore

/// 无头场景统计：CI 与本地都能跑，用来核对网格规模是否退化。
let world = StageScene.makeStage1()
let meshes = GreedyMesh.buildAll(world: world)
let quads = meshes.reduce(0) { $0 + GreedyMesh.quadCount(vertices: $1.vertices) }
let vertices = meshes.reduce(0) { $0 + $1.vertices.count / GreedyMesh.floatsPerVertex }

print("阶段 1 场景统计")
print("  体素数        : \(world.solidCount)")
print("  分块数        : \(world.chunkCount)")
print("  网格分块数    : \(meshes.count)")
print("  合并后四边形  : \(quads)")
print("  顶点数        : \(vertices)")
print("  朴素面数      : \(world.solidCount * 6)")
let naive = world.solidCount * 6
let ratio = Double(naive) / Double(max(quads, 1))
print("  合并比        : \(String(format: "%.1f", ratio))x")

// 阶段 2 破坏核心的无头冒烟：炸一次并跑到稳定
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
let sim = DestructionSim(world: small)
sim.explode(at: VoxelCoord(-4, 2, -4), radius: 4, power: 6000)
let report = sim.drain()
print("破坏核心       : 悬空体素 \(report.unsupportedVoxels)，悬空碎块 \(report.floatingDebris)，卡死预兆 \(report.stuckOmens)")
print("               : 收敛=\(report.isClean)，日志 \(sim.log.count) 条，剩余体素 \(sim.world.solidCount)")
