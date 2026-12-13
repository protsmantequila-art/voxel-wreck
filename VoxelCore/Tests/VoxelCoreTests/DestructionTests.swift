import XCTest
@testable import VoxelCore

/// 阶段 2 硬门禁：六类场景 + 灾难 + 看门狗，drain 后不得有悬空体素 / 碎块 / 卡死预兆。
final class DestructionTests: XCTestCase {

    /// 小型 8 层测试楼：地基 + 楼板 + 四角 1×1 柱，规模适合无头快速模拟
    private func makeTower() -> VoxelWorld {
        var w = VoxelWorld()
        w.fill(x0: -10, x1: 10, y0: 0, y1: 0, z0: -10, z1: 10,
               material: Material.ground.rawValue)
        for f in 1...8 {
            let y = f * 4
            w.fill(x0: -6, x1: 6, y0: y, y1: y, z0: -6, z1: 6,
                   material: Material.concrete.rawValue)
            for (cx, cz) in [(-5, -5), (5, -5), (-5, 5), (5, 5)] {
                w.fill(x0: cx, x1: cx, y0: y - 3, y1: y - 1, z0: cz, z1: cz,
                       material: Material.concrete.rawValue)
            }
        }
        return w
    }

    private func assertClean(_ sim: DestructionSim, file: StaticString = #filePath,
                             line: UInt = #line) {
        let r = sim.drain(maxSeconds: 30)
        XCTAssertTrue(r.isClean,
                      "存在悬空：体素 \(r.unsupportedVoxels)，碎块 \(r.floatingDebris)，卡死预兆 \(r.stuckOmens)",
                      file: file, line: line)
        XCTAssertEqual(sim.support.unsupported(in: sim.world).count, 0, file: file, line: line)
    }

    // MARK: - 六类场景

    func testExplodeColumn() {
        let sim = DestructionSim(world: makeTower())
        sim.explode(at: VoxelCoord(-5, 2, -5), radius: 3, power: 4000)
        assertClean(sim)
    }

    func testExplodeFoundation() {
        let sim = DestructionSim(world: makeTower())
        sim.explode(at: VoxelCoord(0, 0, 0), radius: 6, power: 9000)
        assertClean(sim)
    }

    func testShaveToSingleLeg() {
        let sim = DestructionSim(world: makeTower())
        var hits: [VoxelCoord] = []
        for f in 1...8 {
            let y = f * 4
            for (cx, cz) in [(5, -5), (-5, 5), (5, 5)] {
                for yy in y - 3...y - 1 { hits.append(VoxelCoord(cx, yy, cz)) }
            }
        }
        sim.remove(hits)
        assertClean(sim)
    }

    func testDiagonalCut() {
        let sim = DestructionSim(world: makeTower())
        var hits: [VoxelCoord] = []
        for y in 0...32 {
            for x in -6...6 {
                let z = x + (y % 5) - 2
                hits.append(VoxelCoord(x, y, z))
                hits.append(VoxelCoord(x, y, z + 1))
            }
        }
        sim.remove(hits)
        assertClean(sim)
    }

    func testChainExplosions() {
        let sim = DestructionSim(world: makeTower())
        for (x, y, z) in [(-5, 2, -5), (5, 6, 5), (0, 12, 0), (-3, 24, 3), (2, 30, -2)] {
            sim.explode(at: VoxelCoord(x, y, z), radius: 4, power: 6000)
            sim.step(dt: 0.2)
        }
        assertClean(sim)
    }

    func testDebrisStackingKeepsRubble() {
        let sim = DestructionSim(world: makeTower())
        let before = sim.world.solidCount
        sim.explode(at: VoxelCoord(0, 16, 0), radius: 8, power: 12000)
        assertClean(sim)
        XCTAssertGreaterThan(sim.world.solidCount, 0, "废墟应被保留")
        XCTAssertLessThanOrEqual(sim.world.solidCount, before)
    }

    // MARK: - 预兆 / 看门狗 / 调试视图

    func testOmenHasAbsoluteTimeout() {
        let sim = DestructionSim(world: makeTower())
        sim.explode(at: VoxelCoord(-5, 2, -5), radius: 4, power: 6000)
        // 初始场景现在是稳定的，破坏后必须显式重算才生成碎块
        // （旧版靠 init 强制收敛产生的碎块蒙混过关，那正是「一进去自己塌」的 bug）
        sim.processPending(budget: Int.max)
        XCTAssertFalse(sim.debris.isEmpty)
        let initialIDs = Set(sim.debris.map { $0.id })
        XCTAssertTrue(sim.debris.allSatisfy { $0.isOmen })
        let deadline = sim.debris.map { $0.omenDeadline }.max() ?? 0
        while sim.time < deadline + 0.2 { sim.step(dt: 1.0 / 30.0) }
        // 只断言初始那批预兆已到点转动力学（过程中可能又生成新碎块的新预兆）
        let remaining = sim.debris.filter { initialIDs.contains($0.id) }
        XCTAssertTrue(remaining.allSatisfy { !$0.isOmen }, "预兆到点必须强制转动力学")
    }

    func testWatchdogScansHalfSecondInterval() {
        let sim = DestructionSim(world: makeTower())
        sim.explode(at: VoxelCoord(0, 8, 0), radius: 5, power: 8000)
        for _ in 0..<90 { sim.step(dt: 1.0 / 30.0) }
        XCTAssertTrue(sim.log.contains { $0.hasPrefix("watchdog") || $0.hasPrefix("settle") })
        XCTAssertTrue(sim.drain(maxSeconds: 30).isClean)
    }

    func testDebugSnapshotHasMarksAndLog() {
        // 用与楼跨度匹配的悬挑上限，让初始场景 100% 稳定（不再靠 init 收敛掩盖）
        let sim = DestructionSim(world: makeTower(),
                                 config: SolverConfig(maxCantilever: 16))
        let snap = sim.debugSnapshot()
        XCTAssertFalse(snap.chunkMarks.isEmpty)
        XCTAssertTrue(snap.chunkMarks.values.contains(.supported))
        XCTAssertFalse(snap.log.isEmpty)
        XCTAssertEqual(snap.floatingVoxels, 0)
    }

    func testPendingIsNeverStarved() {
        let sim = DestructionSim(world: makeTower())
        sim.remove([VoxelCoord(-5, 2, -5), VoxelCoord(5, 2, 5)])
        // 极小预算下多帧推进，仍必须收敛
        for _ in 0..<200 { sim.processPending(budget: 1); sim.step(dt: 1.0 / 30.0) }
        XCTAssertTrue(sim.drain(maxSeconds: 20).isClean)
    }

    // MARK: - 求解器消融

    func testThinLinkDoesNotCarrySupport() {
        var w = VoxelWorld()
        w.fill(x0: -2, x1: 2, y0: 0, y1: 0, z0: 0, z1: 0, material: Material.ground.rawValue)
        for x in 3...12 { w.set(x, 0, 0, Material.steel.rawValue) }  // 1 格宽细连接
        var thin = StructureSolver(config: SolverConfig(thinLinkBreaks: true))
        let a = thin.solve(w)
        XCTAssertFalse(a.isSupported(VoxelCoord(12, 0, 0)))
        var loose = StructureSolver(config: SolverConfig(maxCantilever: 100, thinLinkBreaks: false))
        let b = loose.solve(w)
        XCTAssertTrue(b.isSupported(VoxelCoord(12, 0, 0)))
    }

    func testCantileverLimit() {
        var w = VoxelWorld()
        w.fill(x0: -2, x1: 2, y0: 0, y1: 0, z0: -2, z1: 2, material: Material.ground.rawValue)
        for x in 3...12 {
            for z in -2...2 { w.set(x, 0, z, Material.concrete.rawValue) }
        }
        let solver = StructureSolver(config: SolverConfig(maxCantilever: 4))
        let r = solver.solve(w)
        XCTAssertTrue(r.isSupported(VoxelCoord(4, 0, 0)))
        XCTAssertFalse(r.isSupported(VoxelCoord(12, 0, 0)))
    }

    // MARK: - 灾难（共用破坏与承重系统）

    func testAllDisastersEndClean() {
        for kind in DisasterKind.allCases {
            let sim = DestructionSim(world: makeTower())
            Disaster.apply(kind, to: sim, intensity: 1.0)
            let r = sim.drain(maxSeconds: 30)
            XCTAssertTrue(r.isClean, "灾难 \(kind.rawValue) 后残留悬空：体素 \(r.unsupportedVoxels)，碎块 \(r.floatingDebris)")
        }
    }

    func testDisastersCanStack() {
        let sim = DestructionSim(world: makeTower())
        Disaster.apply(.earthquake, to: sim, intensity: 0.8)
        Disaster.apply(.fire, to: sim, intensity: 0.6)
        Disaster.apply(.meteor, to: sim, intensity: 1.2)
        XCTAssertTrue(sim.drain(maxSeconds: 30).isClean)
    }

    func testSimulationIsDeterministic() {
        func run() -> (Int, [String]) {
            let sim = DestructionSim(world: makeTower())
            sim.explode(at: VoxelCoord(-5, 2, -5), radius: 4, power: 6000)
            sim.drain(maxSeconds: 20)
            return (sim.world.solidCount, sim.log)
        }
        let a = run(), b = run()
        XCTAssertEqual(a.0, b.0)
        XCTAssertEqual(a.1, b.1)
    }
}
