import XCTest
@testable import VoxelCore

final class Stage1Tests: XCTestCase {
    // MARK: - 分块世界

    func testChunkKeyHandlesNegativeCoordinates() {
        XCTAssertEqual(VoxelWorld.chunkCoord(-1), -1)
        XCTAssertEqual(VoxelWorld.localCoord(-1), 15)
        XCTAssertEqual(VoxelWorld.chunkCoord(-16), -1)
        XCTAssertEqual(VoxelWorld.localCoord(-16), 0)
        XCTAssertEqual(VoxelWorld.chunkCoord(16), 1)
        XCTAssertEqual(VoxelWorld.localCoord(16), 0)
    }

    func testWorldReadsAcrossChunkBoundary() {
        var w = VoxelWorld()
        w.set(15, 0, 0, Material.brick.rawValue)
        w.set(16, 0, 0, Material.glass.rawValue)
        XCTAssertEqual(w.get(15, 0, 0), Material.brick.rawValue)
        XCTAssertEqual(w.get(16, 0, 0), Material.glass.rawValue)
        XCTAssertEqual(w.get(17, 0, 0), 0)
        XCTAssertEqual(w.chunkCount, 2)
        XCTAssertEqual(w.solidCount, 2)
        w.set(16, 0, 0, 0)
        XCTAssertEqual(w.chunkCount, 1)
    }

    func testEmptyChunkIsRemovedOnLastDeletion() {
        var w = VoxelWorld()
        w.set(-3, 5, 7, Material.wood.rawValue)
        XCTAssertEqual(w.chunkCount, 1)
        w.set(-3, 5, 7, 0)
        XCTAssertEqual(w.chunkCount, 0)
        XCTAssertEqual(w.get(-3, 5, 7), 0)
    }

    // MARK: - 贪心合并网格

    func testSingleVoxelProducesExactlySixQuads() {
        var w = VoxelWorld()
        w.set(0, 0, 0, Material.concrete.rawValue)
        let v = GreedyMesh.build(world: w, key: ChunkKey(0, 0, 0))
        XCTAssertEqual(GreedyMesh.quadCount(vertices: v), 6)
        XCTAssertEqual(v.count, 6 * 6 * GreedyMesh.floatsPerVertex)
    }

    func testLongStripIsMergedIntoOneQuadPerFace() {
        var w = VoxelWorld()
        for x in 0..<8 { w.set(x, 0, 0, Material.brick.rawValue) }
        let v = GreedyMesh.build(world: w, key: ChunkKey(0, 0, 0))
        // 6 个朝向各合并成一个矩形，而不是 8×6 个面
        XCTAssertEqual(GreedyMesh.quadCount(vertices: v), 6)
    }

    func testFilledCubeOnlyExposesOuterSurface() {
        var w = VoxelWorld()
        let n = 8
        for z in 0..<n { for y in 0..<n { for x in 0..<n {
            w.set(x, y, z, Material.concrete.rawValue)
        } } }
        let v = GreedyMesh.build(world: w, key: ChunkKey(0, 0, 0))
        // 实心 n³ 立方体：6 个 n×n 面，各 1 个四边形
        XCTAssertEqual(GreedyMesh.quadCount(vertices: v), 6)
    }

    func testDifferentMaterialsAreNotMergedTogether() {
        var w = VoxelWorld()
        w.set(0, 0, 0, Material.brick.rawValue)
        w.set(1, 0, 0, Material.glass.rawValue)
        let v = GreedyMesh.build(world: w, key: ChunkKey(0, 0, 0))
        // 内部接触面不生成；两种材质各自的外表面无法合成同一个矩形
        XCTAssertEqual(GreedyMesh.quadCount(vertices: v), 10)
    }

    func testNormalsAreUnitAxisVectors() {
        var w = VoxelWorld()
        for x in 0..<3 { w.set(x, 0, 0, Material.steel.rawValue) }
        let v = GreedyMesh.build(world: w, key: ChunkKey(0, 0, 0))
        let f = GreedyMesh.floatsPerVertex
        for i in stride(from: 0, to: v.count, by: f) {
            let n = SIMD3<Float>(v[i + 3], v[i + 4], v[i + 5])
            XCTAssertEqual(sqrt(n.x * n.x + n.y * n.y + n.z * n.z), 1.0, accuracy: 1e-5)
            let nonZero = [n.x, n.y, n.z].filter { $0 != 0 }
            XCTAssertEqual(nonZero.count, 1)
            XCTAssertEqual(abs(nonZero[0]), 1.0, accuracy: 1e-5)
        }
    }

    func testMeshGenerationIsDeterministic() {
        var w = VoxelWorld()
        w.fill(x0: -4, x1: 9, y0: 0, y1: 5, z0: -2, z1: 3, material: Material.brick.rawValue)
        let a = GreedyMesh.buildAll(world: w)
        let b = GreedyMesh.buildAll(world: w)
        XCTAssertEqual(a.count, b.count)
        for i in 0..<a.count {
            XCTAssertEqual(a[i].key, b[i].key)
            XCTAssertEqual(a[i].vertices, b[i].vertices)
        }
    }

    func testCrossChunkBoundaryHasNoInternalFace() {
        var w = VoxelWorld()
        w.fill(x0: 14, x1: 17, y0: 0, y1: 0, z0: 0, z1: 0, material: Material.concrete.rawValue)
        let a = GreedyMesh.build(world: w, key: ChunkKey(0, 0, 0))
        let b = GreedyMesh.build(world: w, key: ChunkKey(1, 0, 0))
        // 跨块的 x=16 处不应产生朝向 ±x 的内部面
        let f = GreedyMesh.floatsPerVertex
        for v in [a, b] {
            for i in stride(from: 0, to: v.count, by: f) {
                let nx = v[i + 3]
                let px = v[i]
                if abs(nx) > 0.5 {
                    XCTAssertFalse(abs(px - 1.6) < 1e-5, "跨块边界出现了内部面")
                }
            }
        }
    }

    // MARK: - 阶段 1 场景

    func testStage1SceneIsDeterministicAndNonTrivial() {
        let a = StageScene.makeStage1()
        let b = StageScene.makeStage1()
        XCTAssertEqual(a.solidCount, b.solidCount)
        XCTAssertEqual(a.chunkCount, b.chunkCount)
        XCTAssertEqual(a.sortedChunkKeys, b.sortedChunkKeys)
        XCTAssertGreaterThan(a.solidCount, 50_000)
        XCTAssertGreaterThan(a.chunkCount, 20)
        XCTAssertEqual(a.get(0, 0, 0), Material.ground.rawValue)
    }

    func testStage1SceneUsesAllMaterials() {
        let w = StageScene.makeStage1()
        var seen = Set<UInt8>()
        for key in w.sortedChunkKeys {
            guard let c = w.chunk(at: key) else { continue }
            for z in 0..<Chunk.size { for y in 0..<Chunk.size { for x in 0..<Chunk.size {
                let m = c.get(x, y, z)
                if m != 0 { seen.insert(m) }
            } } }
        }
        for m in [Material.ground, .wood, .brick, .concrete, .steel, .glass] {
            XCTAssertTrue(seen.contains(m.rawValue), "场景缺少材质 \(m)")
        }
    }

    func testGreedyMeshActuallyReducesFaceCount() {
        let w = StageScene.makeStage1()
        let meshes = GreedyMesh.buildAll(world: w)
        let quads = meshes.reduce(0) { $0 + GreedyMesh.quadCount(vertices: $1.vertices) }
        let naive = w.solidCount * 6
        XCTAssertGreaterThan(quads, 0)
        XCTAssertLessThan(quads, naive / 20, "贪心合并没有显著减少面数（\(quads) vs \(naive)）")
    }
}
