import XCTest
@testable import VoxelCore

/// 阶段 3 硬门禁：城市地图「一进去绝不自己塌」「规模在流畅预算内」「主动破坏仍能坍塌」。
final class CityTests: XCTestCase {

    /// 与 App 完全一致的运行时配置
    private func cityConfig() -> SolverConfig {
        SolverConfig(maxCantilever: Gridhaven.maxCantilever, loadEnabled: false)
    }

    // MARK: - 一进去绝不自己塌（本次真机反馈的核心）

    func testCityIsInitiallyFullySupported() {
        let w = StageScene.makeCity()
        let r = StructureSolver(config: cityConfig()).solve(w)
        XCTAssertEqual(r.unsupportedCount(in: w), 0)
        XCTAssertEqual(r.unsupported(in: w).count, 0)
        XCTAssertGreaterThan(w.solidCount, 50_000, "城市不能是空场景")
    }

    func testCityDoesNotCollapseOnEntry() {
        let sim = DestructionSim(world: StageScene.makeCity(), config: cityConfig())
        XCTAssertTrue(sim.debris.isEmpty)
        XCTAssertEqual(sim.floatingReport().unsupportedVoxels, 0)
        XCTAssertEqual(sim.revision, 0)

        // 空跑 4 秒：玩家不操作时不得出现任何碎块 / 悬空 / 状态变化 / 看门狗空转
        for _ in 0..<120 { sim.step(dt: 1.0 / 30.0) }
        XCTAssertTrue(sim.debris.isEmpty, "一进去不能自己塌")
        XCTAssertTrue(sim.floatingReport().isClean)
        XCTAssertEqual(sim.revision, 0, "静止帧不得触发任何可见状态变化（渲染层据此跳过重建）")
        XCTAssertLessThan(sim.log.count, 3, "静止帧不得刷看门狗日志")
    }

    // MARK: - 城市布局与原创内容

    func testCityUsesAllOriginalMaterials() {
        let w = StageScene.makeCity()
        var counts: [UInt8: Int] = [:]
        for key in w.sortedChunkKeys {
            guard let c = w.chunk(at: key) else { continue }
            for z in 0..<Chunk.size {
                for y in 0..<Chunk.size {
                    for x in 0..<Chunk.size {
                        let m = c.get(x, y, z)
                        if m != 0 { counts[m, default: 0] += 1 }
                    }
                }
            }
        }
        for m in [Material.ground, .wood, .brick, .concrete, .steel, .glass] {
            XCTAssertGreaterThan(counts[m.rawValue] ?? 0, 0, "城市缺少材质 \(m)")
        }
    }

    func testCityHasDistinctTowerHeights() {
        let w = StageScene.makeCity()
        var tops: Set<Int> = []
        for i in 0..<Gridhaven.blocks {
            for j in 0..<Gridhaven.blocks where !Gridhaven.isPark(i, j) {
                let (x0, _) = Gridhaven.towerFootprint(i)
                let (z0, _) = Gridhaven.towerFootprint(j)
                var y = 160
                while y > 0 && w.get(x0 + 9, y, z0 + 9) == 0 { y -= 1 }
                tops.insert(y)
            }
        }
        XCTAssertGreaterThan(tops.count, 3, "天际线应有错落高度，而不是一排复制楼")
    }

    func testParkIsGreenSpaceNotTower() {
        let w = StageScene.makeCity()
        // 中央绿廊中心（0,1,0）应是草地 / 水池 / 步道，而不是高楼
        let (px0, _) = Gridhaven.blockInner(1)
        XCTAssertEqual(w.get(px0 + 1, 0, px0 + 1), Material.ground.rawValue)
        var tallCount = 0
        for y in 10...40 {
            if w.get(0, y, 0) != 0 { tallCount += 1 }
        }
        XCTAssertEqual(tallCount, 0, "绿廊中心不应有高楼")
    }

    func testCityIsDeterministic() {
        let a = StageScene.makeCity(), b = StageScene.makeCity()
        XCTAssertEqual(a.solidCount, b.solidCount)
        XCTAssertEqual(a.chunkCount, b.chunkCount)
        XCTAssertEqual(a.sortedChunkKeys, b.sortedChunkKeys)
        for (x, y, z) in [(0, 0, 0), (-39, 1, 0), (0, 1, 0),
                          (-63, 5, -63), (20, 40, 20), (-10, 90, 10)] {
            XCTAssertEqual(a.get(x, y, z), b.get(x, y, z), "(\(x),\(y),\(z)) 不确定")
        }
    }

    // MARK: - 流畅预算

    func testCityWithinPerformanceBudget() {
        let w = StageScene.makeCity()
        XCTAssertLessThan(w.solidCount, 130_000, "体素过多会拖慢增量重建")
        XCTAssertLessThan(w.chunkCount, 450)
        let meshes = GreedyMesh.buildAll(world: w)
        let quads = meshes.reduce(0) { $0 + GreedyMesh.quadCount(vertices: $1.vertices) }
        XCTAssertLessThan(quads, 40_000, "四边形过多会拖慢合批绘制")
    }

    // MARK: - 玩法没有被「修稳定」弄丢

    func testCityDestructionStillCollapses() {
        let sim = DestructionSim(world: StageScene.makeCity(), config: cityConfig())
        let px = Gridhaven.towerFootprint(0).0 + 1
        let pz = Gridhaven.towerFootprint(0).0 + 1
        sim.explode(at: VoxelCoord(px, 4, pz), radius: 9, power: 26000)
        sim.processPending(budget: Int.max)
        XCTAssertGreaterThan(sim.debris.count, 0, "主动破坏必须能触发坍塌碎块")
        XCTAssertGreaterThan(sim.revision, 0, "破坏必须让渲染层的 revision 门控失效并重建网格")
        XCTAssertTrue(sim.drain(maxSeconds: 8).isClean)
    }

    func testCitySimIsQuietAfterReset() {
        // 重置后同样不能自己塌
        let sim = DestructionSim(world: StageScene.makeCity(), config: cityConfig())
        for _ in 0..<60 { sim.step(dt: 1.0 / 30.0) }
        XCTAssertTrue(sim.floatingReport().isClean)
        XCTAssertEqual(sim.revision, 0)
    }
}
