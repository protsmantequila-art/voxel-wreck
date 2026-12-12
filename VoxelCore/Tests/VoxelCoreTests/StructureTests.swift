import XCTest
@testable import VoxelCore

/// P0 回归测试：不依赖 Metal，可在 Linux / CI 无头运行。
/// 任何一条失败都应阻止出 IPA。
final class StructureTests: XCTestCase {

    private func set(_ g: VoxelGrid, _ x: Int, _ y: Int, _ z: Int, _ m: Material) {
        g.set(Int32(x), Int32(y), Int32(z), m)
    }
    private func idx(_ g: VoxelGrid, _ x: Int, _ y: Int, _ z: Int) -> Int {
        g.index(Int32(x), Int32(y), Int32(z))
    }

    private func makeSim(spec: BuildingSpec = BuildingSpec(),
                         config: SolverConfig = SolverConfig(),
                         seed: UInt64 = 20261212) -> (Simulation, Int) {
        let size = Scenario.worldSize(for: spec)
        let grid = VoxelGrid(sx: size.sx, sy: size.sy, sz: size.sz)
        let built = BuildingBuilder.build(grid: grid, spec: spec)
        let sim = Simulation(grid: grid, config: config, seed: seed)
        return (sim, built)
    }

    private func run(_ sim: Simulation, events: [ScenarioEvent], seconds: Float, dt: Float = 1.0 / 60.0) {
        var next = 0
        for _ in 0..<Int(seconds / dt) {
            while next < events.count && events[next].time <= sim.time {
                events[next].action(sim)
                next += 1
            }
            sim.step(dt: dt)
        }
    }

    /// 断言模拟结束后没有悬空体素、没有悬空刚体、没有卡住的预兆区域。
    private func assertNoFloating(_ sim: Simulation, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let r = sim.floatingReport()
        XCTAssertEqual(r.floatingStaticVoxels, 0, "\(label): 仍有 \(r.floatingStaticVoxels) 个悬空体素，样本 \(r.unsupportedSamples)", file: file, line: line)
        XCTAssertEqual(r.floatingBodies, 0, "\(label): 仍有 \(r.floatingBodies) 个悬空刚体", file: file, line: line)
        XCTAssertEqual(r.regionsPending, 0, "\(label): 仍有 \(r.regionsPending) 个预兆区域卡住", file: file, line: line)
    }

    // MARK: - 结构正确性

    func testIntactBuildingStands() {
        let (sim, _) = makeSim()
        XCTAssertEqual(sim.solver.countUnsupported(), 0, "完好的 8 层楼不应有无支撑体素")
        XCTAssertEqual(sim.solver.findOverloaded().count, 0, "完好的 8 层楼不应有超载体素")
        let u = sim.solver.maxUtilization()
        XCTAssertLessThan(u.vertical, 0.95, "静置利用率应留有余量（实际 \(u.vertical)）")
    }

    /// 单体素宽的细连接必须视为断裂：1×1 的柱子撑不住任何东西。
    func testThinLinkBreaks() {
        let grid = VoxelGrid(sx: 32, sy: 32, sz: 48)
        for x in 0..<32 { for y in 0..<32 { set(grid, x, y, 0, .ground) } }
        // 4×4 柱 + 顶板
        for z in 1..<20 { for y in 14..<18 { for x in 14..<18 { set(grid, x, y, z, .concrete) } } }
        for y in 10..<22 { for x in 10..<22 { set(grid, x, y, 20, .concrete) } }
        let sim = Simulation(grid: grid)
        XCTAssertEqual(sim.solver.countUnsupported(), 0)
        // 削成 1×1
        var removed: [Int] = []
        for z in 1..<20 { for y in 14..<18 { for x in 14..<18 {
            if !(x == 15 && y == 15) { removed.append(idx(grid, x, y, z)) }
        }}}
        sim.removeVoxels(removed, reason: "削成 1×1")
        XCTAssertGreaterThan(sim.regions.count, 0, "单体素宽的柱子必须被判为断裂")
    }

    /// 悬挑上限：单向支撑超过上限必须断。
    func testCantileverLimit() {
        let grid = VoxelGrid(sx: 64, sy: 32, sz: 48)
        for x in 0..<64 { for y in 0..<32 { set(grid, x, y, 0, .ground) } }
        // 一堵墙 + 水平伸出的楼板（悬挑 30 体素 > 混凝土上限 12）
        for z in 1..<20 { for y in 10..<14 { for x in 10..<14 { set(grid, x, y, z, .concrete) } } }
        for x in 14..<44 { for y in 10..<14 { set(grid, x, y, 19, .concrete) } }
        let sim = Simulation(grid: grid)
        let broken = sim.solver.findOverloaded()
        XCTAssertGreaterThan(broken.count, 0, "超过悬挑上限的楼板必须断裂")
    }

    /// 支撑只来自地面和地基：贴着世界边界的体素不因为“靠着边界”而获得支撑。
    func testWorldBoundsAreNotSupport() {
        let grid = VoxelGrid(sx: 32, sy: 32, sz: 32)
        for x in 0..<32 { for y in 0..<32 { set(grid, x, y, 0, .ground) } }
        // 一块悬在空中的板，贴着世界顶面和侧面
        for z in 28..<31 { for y in 0..<6 { for x in 0..<6 { set(grid, x, y, z, .concrete) } } }
        let sim = Simulation(grid: grid)
        XCTAssertGreaterThan(sim.regions.count, 0, "贴着世界边界的悬空板必须被判为无支撑")
    }

    // MARK: - 场景回归

    func testBlastColumns() {
        let sc = Scenarios.blastColumns()
        let (sim, _) = makeSim(spec: sc.spec)
        run(sim, events: sc.events, seconds: 30)
        _ = sim.drain(maxSeconds: 60)
        assertNoFloating(sim, "炸底层承重柱")
    }

    func testSingleLeg() {
        let sc = Scenarios.singleLeg()
        let (sim, _) = makeSim(spec: sc.spec)
        run(sim, events: sc.events, seconds: 30)
        _ = sim.drain(maxSeconds: 60)
        assertNoFloating(sim, "削成单点支撑")
    }

    func testDiagonalCut() {
        let sc = Scenarios.diagonalCut()
        let (sim, _) = makeSim(spec: sc.spec)
        run(sim, events: sc.events, seconds: 30)
        _ = sim.drain(maxSeconds: 60)
        assertNoFloating(sim, "斜切")
    }

    func testBlastFoundation() {
        let sc = Scenarios.blastFoundation()
        let (sim, _) = makeSim(spec: sc.spec)
        run(sim, events: sc.events, seconds: 30)
        _ = sim.drain(maxSeconds: 60)
        assertNoFloating(sim, "炸地基")
    }

    func testChainExplosion() {
        let sc = Scenarios.chainExplosion()
        let (sim, _) = makeSim(spec: sc.spec)
        run(sim, events: sc.events, seconds: 30)
        _ = sim.drain(maxSeconds: 60)
        assertNoFloating(sim, "连锁爆炸")
    }

    func testDebrisStacking() {
        let sc = Scenarios.debrisStacking()
        let (sim, _) = makeSim(spec: sc.spec)
        run(sim, events: sc.events, seconds: 30)
        _ = sim.drain(maxSeconds: 60)
        assertNoFloating(sim, "碎块堆叠")
    }

    // MARK: - 预兆状态机

    /// 预兆倒计时不能被后续破坏取消，到点必须转为动力学刚体。
    func testOmenCannotBeCancelledOrStuck() {
        let (sim, _) = makeSim()
        // 炸掉底层全部承重柱：一定会产生预兆区域
        run(sim, events: Scenarios.blastColumns().events, seconds: 1.5)
        XCTAssertGreaterThan(sim.regions.count, 0, "炸掉底层承重柱后应产生预兆区域")
        let deadlines = sim.regions.map { $0.deadline }
        // 连续破坏：预兆只能提前
        for _ in 0..<3 {
            sim.explode(center: Vec3(6.5, 6.5, 2.0), radius: 1.5, power: 4)
        }
        for (i, r) in sim.regions.enumerated() where r.state == .omen {
            XCTAssertLessThanOrEqual(r.deadline, deadlines[i], "预兆截止时间只能提前，不能被后续破坏推迟")
        }
        run(sim, events: [], seconds: 5)
        // 预兆必须有超时：任何区域停留在预兆态的时间都不能超过上限
        for r in sim.regions where r.state == .omen {
            XCTAssertLessThanOrEqual(sim.time - r.startedAt, Float(sim.config.omenMax) + 0.1,
                                     "预兆区域#\(r.id) 停留在预兆态 \(sim.time - r.startedAt) 秒，超过上限")
        }
        XCTAssertGreaterThan(sim.bodies.count + sim.mergeCount, 0, "预兆到点后必须转为动力学刚体")
    }

    /// 看门狗：悬空的静态体素团必须被强制转下落。
    func testWatchdogCatchesFloatingVoxels() {
        var cfg = SolverConfig()
        cfg.recheckNewFragments = false      // 制造悬空体素
        cfg.watchdogEnabled = true
        let (sim, _) = makeSim(config: cfg)
        run(sim, events: [ScenarioEvent(time: 0.5) { s in
            s.explode(center: Vec3(6.0, 6.0, 1.5), radius: 2.5, power: 6)
        }], seconds: 12)
        let r = sim.floatingReport()
        XCTAssertEqual(r.floatingStaticVoxels, 0, "看门狗应在 12 秒内清掉全部悬空体素")
    }

    /// 测试本身要有鉴别力：朴素实现必须被测试抓到。
    func testNaiveImplementationIsCaught() {
        var cfg = SolverConfig()
        cfg.sixNeighborOnly = false
        cfg.worldBoundsSupport = true
        cfg.destroyedStillSupports = true
        cfg.thinLinkBreaks = false
        cfg.cantileverLimitEnabled = false
        cfg.chainInvalidation = false
        cfg.recheckNewFragments = false
        cfg.queueStarvable = true
        cfg.omenCancellable = true
        cfg.omenTimeout = false
        cfg.eagerSleep = true
        cfg.archBridgeCountsAsStable = true
        cfg.watchdogEnabled = false
        let sc = Scenarios.singleLeg()
        let (sim, _) = makeSim(spec: sc.spec, config: cfg)
        run(sim, events: sc.events, seconds: 12)
        let r = sim.floatingReport()
        XCTAssertGreaterThan(r.floatingStaticVoxels + r.regionsPending, 0,
                             "朴素实现应当留下悬空体素或卡住的预兆区域（否则测试没有鉴别力）")
    }

    // MARK: - 碰撞体与质心

    /// 复合盒体必须与体素集合完全一致：既没有幽灵盒体，也没有漏覆盖。
    func testCompoundBoxesMatchVoxels() {
        let grid = VoxelGrid(sx: 32, sy: 32, sz: 32)
        for x in 0..<32 { for y in 0..<32 { set(grid, x, y, 0, .ground) } }
        var indices: [Int] = []
        for z in 1..<8 { for y in 8..<20 { for x in 8..<16 {
            if (x + y + z) % 7 != 0 {
                set(grid, x, y, z, (x + y) % 3 == 0 ? .steel : .concrete)
                indices.append(idx(grid, x, y, z))
            }
        }}}
        guard let f = Fragment(grid: grid, indices: indices) else { return XCTFail("碎块构造失败") }
        XCTAssertEqual(f.validateBoxes(), [], "复合盒体必须与体素集合严格一致")
        XCTAssertEqual(f.voxelCount, indices.count)
    }

    /// 质心必须是真实质心（按材质密度加权）。
    func testTrueCenterOfMass() {
        let grid = VoxelGrid(sx: 16, sy: 16, sz: 16)
        // 左半混凝土、右半钢
        for z in 1..<3 { for y in 4..<8 {
            for x in 4..<6 { set(grid, x, y, z, .concrete) }
            for x in 6..<8 { set(grid, x, y, z, .steel) }
        }}
        var indices: [Int] = []
        for z in 1..<3 { for y in 4..<8 { for x in 4..<8 { indices.append(idx(grid, x, y, z)) } } }
        guard let f = Fragment(grid: grid, indices: indices) else { return XCTFail("碎块构造失败") }
        // 局部坐标：x 0..1 是混凝土，2..3 是钢。钢更重，质心应偏向钢一侧（局部 x > 2.0）
        XCTAssertGreaterThan(f.localCOM.x, 2.0, "质心必须按密度加权，偏向钢一侧")
        XCTAssertLessThan(f.localCOM.x, 3.0)
    }

    /// 体素被删除后碰撞数据同步更新：碎块再被炸掉一部分，盒体不能残留。
    func testNoGhostCollidersAfterDestruction() {
        let (sim, _) = makeSim(spec: BuildingSpec())
        run(sim, events: [ScenarioEvent(time: 0.3) { s in
            s.explode(center: Vec3(6.0, 6.0, 1.2), radius: 2.0, power: 5)
        }], seconds: 4)
        for b in sim.bodies {
            XCTAssertEqual(b.fragment.validateBoxes(), [], "刚体#\(b.id) 存在幽灵盒体或漏覆盖")
        }
    }

    // MARK: - 质量守恒

    /// 体素数量必须守恒（允许压实丢弃的碎屑，但不允许凭空消失）。
    func testMassIsConserved() {
        let sc = Scenarios.chainExplosion()
        let (sim, _) = makeSim(spec: sc.spec)
        let initial = sim.grid.solidVoxels
        run(sim, events: sc.events, seconds: 20)
        let ledger = sim.ledger()
        XCTAssertLessThan(abs(ledger - initial), initial / 50, "质量账本偏差过大：初始 \(initial) 账本 \(ledger)")
    }

    // MARK: - 确定性

    /// 同一场景两次运行必须完全一致（复现能力）。
    func testDeterminism() {
        func runOnce() -> String {
            let sc = Scenarios.chainExplosion()
            let (sim, _) = makeSim(spec: sc.spec, seed: 4242)
            run(sim, events: sc.events, seconds: 8)
            var parts: [String] = []
            parts.append("grid=\(sim.grid.solidVoxels)")
            parts.append("bodies=\(sim.bodies.count)")
            parts.append("particles=\(sim.particlesConverted)")
            parts.append("regions=\(sim.regions.count)")
            for b in sim.bodies.sorted(by: { $0.id < $1.id }) {
                parts.append(String(format: "#%d(%.4f,%.4f,%.4f)", b.id, b.position.x, b.position.y, b.position.z))
            }
            return parts.joined(separator: "|")
        }
        XCTAssertEqual(runOnce(), runOnce(), "同一场景两次运行结果必须完全一致（确定性复现）")
    }
}
