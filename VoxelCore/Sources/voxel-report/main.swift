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
