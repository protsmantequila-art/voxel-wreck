import Foundation
import VoxelCore

/// 用法: voxel-report [场景名] [--naive] [--seconds N]
/// 输出每个场景模拟 30 秒后的悬空报告。

func runScenario(_ scenario: Scenario, config: SolverConfig, label: String, seconds: Float, verbose: Bool) -> (FloatingReport, Simulation) {
    let size = Scenario.worldSize(for: scenario.spec)
    let grid = VoxelGrid(sx: size.sx, sy: size.sy, sz: size.sz)
    let built = BuildingBuilder.build(grid: grid, spec: scenario.spec)
    let sim = Simulation(grid: grid, config: config)
    let dt: Float = 1.0 / 60.0
    var nextEvent = 0
    let steps = Int(seconds / dt)
    print("── \(label) │ \(scenario.name) │ 建筑 \(built) 体素 │ 模拟 \(seconds)s")
    let initial = grid.solidVoxels
    var ledgerBroken = false
    for _ in 0..<steps {
        while nextEvent < scenario.events.count && scenario.events[nextEvent].time <= sim.time {
            scenario.events[nextEvent].action(sim)
            nextEvent += 1
        }
        sim.step(dt: dt)
        if !ledgerBroken && sim.ledger() != initial {
            ledgerBroken = true
            print("   ⚠️ 账本失衡 t=\(String(format: "%.2f", sim.time)): 账本=\(sim.ledger()) 初始=\(initial) 差=\(sim.ledger() - initial)")
            for line in sim.log.suffix(6) { print("      | " + line) }
        }
    }
    let report = sim.floatingReport()
    let drained = sim.drain(maxSeconds: 25)
    print(String(format: "   t=%.1fs  悬空体素=%d  悬空刚体=%d  预兆区域=%d  刚体=%d(休眠%d)  粒子=%d  看门狗唤醒=%d 打碎=%d  并回=%d",
                 report.time, report.floatingStaticVoxels, report.floatingBodies, report.regionsPending,
                 report.bodies, report.sleepingBodies, report.particlesConverted,
                 report.watchdogWakes, report.watchdogShatters, sim.mergeCount))
    // 刚体状态诊断
    var moving = 0, maxSpeed: Float = 0, belowGround = 0, highZ: Float = 0, noSupport = 0
    for b in sim.bodies {
        if b.speed > 0.05 { moving += 1 }
        maxSpeed = max(maxSpeed, b.speed)
        if b.position.z < 0 { belowGround += 1 }
        highZ = max(highZ, b.position.z)
        if !b.supportedByStatic { noSupport += 1 }
    }
    print(String(format: "   刚体诊断: 运动中=%d 无静态支撑=%d 最大速度=%.2f 低于地面=%d 最高z=%.2f",
                 moving, noSupport, maxSpeed, belowGround, highZ))
    let top = sim.bodies.sorted { $0.position.z > $1.position.z }.prefix(8)
    for b in top {
        print(String(format: "   刚体#%d z=%.2f v=%.2f w=%.2f 体素=%d 年龄=%.1fs 静态支撑=%@ 接触动体=%@ 沉降=%.2f",
                     b.id, b.position.z, b.speed, b.angularSpeed, b.fragment.voxelCount, b.age,
                     b.supportedByStatic ? "是" : "否", b.touchingDynamic ? "是" : "否", b.settleTime))
    }
    if !report.unsupportedSamples.isEmpty {
        print("   悬空样本: " + report.unsupportedSamples.joined(separator: " "))
    }
    let final = sim.floatingReport()
    let inBodies = sim.bodies.reduce(0) { $0 + $1.fragment.voxelCount }
    print(String(format: "   收尾后: 稳定=%@ 悬空体素=%d 悬空刚体=%d 预兆区域=%d 剩余刚体=%d 场景体素=%d",
                 drained ? "是" : "否", final.floatingStaticVoxels, final.floatingBodies,
                 final.regionsPending, final.bodies, final.solidVoxels))
    let total = final.solidVoxels + inBodies + final.particlesConverted + sim.voxelsCompacted + sim.voxelsDestroyed + sim.voxelsLostInConversion
    var regionVoxels = 0
    for r in sim.regions { regionVoxels += r.voxels.count }
    print("   流水: 进预兆=\(sim.statRegionsIn) 转刚体=\(sim.statBodiesCreated) 分裂入=\(sim.statSplitIn) 分裂出=\(sim.statSplitOut) 并回入=\(sim.statMergeIn) 并回写入=\(sim.statMergeWritten) 残留区域体素=\(regionVoxels)")
    print("   统计: 并回次数=\(sim.mergeCount) 看门狗唤醒=\(final.watchdogWakes) 强制落位=\(final.watchdogShatters) 日志条数=\(sim.log.count)")
    print("   质量守恒: 初始=\(built) = 场景\(final.solidVoxels) + 刚体\(inBodies) + 粒子\(final.particlesConverted) + 压实\(sim.voxelsCompacted) + 直接破坏\(sim.voxelsDestroyed) + 转换丢失\(sim.voxelsLostInConversion) = \(total)  (其中超载断裂碎屑=\(sim.voxelsBrokenByOverload))  差=\(built - total)")
    if verbose {
        for line in sim.log.suffix(25) { print("   | " + line) }
    }
    return (report, sim)
}

var args = Array(CommandLine.arguments.dropFirst())
var calibrate = false
var ablate = false
var ablateNoWatchdog = false
var onlyName: String? = nil
var seconds: Float = 30
var ablateSeconds: Float = 15
var verbose = false
var runNaive = true
var i = 0
while i < args.count {
    switch args[i] {
    case "--naive": runNaive = true
    case "--fixed": runNaive = false
    case "--verbose": verbose = true
    case "--calibrate": calibrate = true
    case "--ablate": ablate = true
    case "--ablate-nowatchdog": ablate = true; ablateNoWatchdog = true
    case "--seconds":
        if i + 1 < args.count, let v = Float(args[i + 1]) { seconds = v; i += 1 }
    default: onlyName = args[i]
    }
    i += 1
}

let scenarios = Scenarios.all().filter { onlyName == nil || $0.name == onlyName || $0.name.contains(onlyName!) }
if scenarios.isEmpty {
    print("没有匹配的场景。可用: " + Scenarios.all().map { $0.name }.joined(separator: " / "))
    exit(2)
}

var fixedConfig = SolverConfig()
var naiveConfig = SolverConfig()
naiveConfig.sixNeighborOnly = false
naiveConfig.worldBoundsSupport = true
naiveConfig.destroyedStillSupports = true
naiveConfig.thinLinkBreaks = false
naiveConfig.cantileverLimitEnabled = false
naiveConfig.chainInvalidation = false
naiveConfig.recheckNewFragments = false
naiveConfig.queueStarvable = true
naiveConfig.omenCancellable = true
naiveConfig.omenTimeout = false
naiveConfig.eagerSleep = true
naiveConfig.archBridgeCountsAsStable = true
naiveConfig.watchdogEnabled = false

if calibrate {
    let spec = BuildingSpec()
    let size = Scenario.worldSize(for: spec)
    var t0 = Date()
    let grid = VoxelGrid(sx: size.sx, sy: size.sy, sz: size.sz)
    let built = BuildingBuilder.build(grid: grid, spec: spec)
    var t1 = Date()
    print("world \(size.sx)x\(size.sy)x\(size.sz) = \(grid.count) cells, 建筑体素=\(built), 生成 \(String(format: "%.2f", t1.timeIntervalSince(t0)))s")
    let solver = StructureSolver(grid: grid)
    t0 = Date()
    solver.rebuild()
    t1 = Date()
    print("rebuild \(String(format: "%.2f", t1.timeIntervalSince(t0)))s, 无支撑体素=\(solver.countUnsupported())")
    t0 = Date()
    let u = solver.maxUtilization()
    t1 = Date()
    print("最大承重利用率: 竖向=\(String(format: "%.3f", u.vertical))  水平/悬挂=\(String(format: "%.3f", u.lateral))  (\(String(format: "%.2f", t1.timeIntervalSince(t0)))s)")
    t0 = Date()
    let over = solver.findOverloaded()
    t1 = Date()
    print("静置超载体素: \(over.count)  (\(String(format: "%.2f", t1.timeIntervalSince(t0)))s)")
    exit(0)
}

if ablate {
    print("══ 逐项消融：从修复配置出发，每次只关掉一项 ══")
    let base = SolverConfig()
    var items: [(String, (inout SolverConfig) -> Void)] = []
    items.append(("基准（全部修复）", { _ in }))
    items.append(("连通性用 26 邻接（含斜角）", { c in c.sixNeighborOnly = false }))
    items.append(("世界边界也算支撑", { c in c.worldBoundsSupport = true }))
    items.append(("已被毁的体素仍算支撑", { c in c.destroyedStillSupports = true }))
    items.append(("单体素宽细连接不视为断裂", { c in c.thinLinkBreaks = false }))
    items.append(("不设悬挑上限", { c in c.cantileverLimitEnabled = false }))
    items.append(("只清直接邻居，不追踪后代", { c in c.chainInvalidation = false }))
    items.append(("新分出的碎块不重新检查", { c in c.recheckNewFragments = false }))
    items.append(("改动区域受每帧预算限制（饿死）", { c in c.queueStarvable = true }))
    items.append(("预兆可被后续破坏取消", { c in c.omenCancellable = true }))
    items.append(("预兆没有超时", { c in c.omenTimeout = false }))
    items.append(("一接触就休眠", { c in c.eagerSleep = true }))
    items.append(("碎块搭拱架桥算稳定", { c in c.archBridgeCountsAsStable = true }))
    items.append(("关闭看门狗", { c in c.watchdogEnabled = false }))

    let chosen = Scenarios.all().filter { ["炸底层承重柱", "削成单点支撑", "斜切"].contains($0.name) }
    print("场景: " + chosen.map { $0.name }.joined(separator: "、") + "  （各模拟 \(Int(ablateSeconds))s）" + (ablateNoWatchdog ? "  【全部关闭看门狗】" : "  【看门狗开启】"))
    func pad(_ t: String, _ n: Int) -> String {
        let len = t.reduce(0) { $0 + ($1.unicodeScalars.count > 0x2E80 ? 2 : 1) }
        return t + String(repeating: " ", count: max(0, n - len))
    }
    print(pad("关闭项", 34) + chosen.map { pad($0.name, 26) }.joined())
    for (name, mutate) in items {
        var line = pad(name, 34)
        for sc in chosen {
            var cfg = base
            mutate(&cfg)
            let size = Scenario.worldSize(for: sc.spec)
            let grid = VoxelGrid(sx: size.sx, sy: size.sy, sz: size.sz)
            _ = BuildingBuilder.build(grid: grid, spec: sc.spec)
            let sim = Simulation(grid: grid, config: cfg)
            let dt: Float = 1.0 / 60.0
            var next = 0
            for _ in 0..<Int(ablateSeconds / dt) {
                while next < sc.events.count && sc.events[next].time <= sim.time {
                    sc.events[next].action(sim)
                    next += 1
                }
                sim.step(dt: dt)
            }
            let r = sim.floatingReport()
            line += String(format: "体素%-7d 刚体%-5d 预兆%-5d", r.floatingStaticVoxels, r.floatingBodies, r.regionsPending)
        }
        print(line)
    }
    exit(0)
}

print("══ P0 悬空复现报告 ══")
if runNaive {
    print("\n【A. 朴素实现（对照）】")
    for s in scenarios { _ = runScenario(s, config: naiveConfig, label: "朴素", seconds: seconds, verbose: verbose) }
}
print("\n【B. 修复后实现】")
for s in scenarios { _ = runScenario(s, config: fixedConfig, label: "修复", seconds: seconds, verbose: verbose) }
