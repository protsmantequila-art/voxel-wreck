import Foundation

/// 预兆 / 碎块。预兆使用绝对超时，到点强制转下落，不能被取消或卡住。
public struct Debris {
    public let id: Int
    /// 相对 anchor 的偏移（非负）+ 材质
    public var cells: [(VoxelCoord, UInt8)]
    public var anchor: VoxelCoord
    public var velocity: Double = 0          // 体素/秒
    public var stillTime: Double = 0
    public var bornTime: Double = 0
    public var isOmen: Bool = true
    public var omenDeadline: Double = 0      // 绝对时间点

    public var worldCells: [(VoxelCoord, UInt8)] {
        cells.map { (VoxelCoord(anchor.x + $0.0.x,
                                anchor.y + $0.0.y,
                                anchor.z + $0.0.z), $0.1) }
    }
}

public struct FloatingReport {
    public var unsupportedVoxels: Int = 0
    public var floatingDebris: Int = 0
    public var stuckOmens: Int = 0
    public var isClean: Bool { unsupportedVoxels == 0 && floatingDebris == 0 && stuckOmens == 0 }
}

public struct DebugSnapshot {
    public var chunkMarks: [ChunkKey: SupportMark] = [:]
    public var floatingVoxels: Int = 0
    public var debrisCount: Int = 0
    public var log: [String] = []
}

/// 破坏、承重坍塌与看门狗的确定性模拟（纯 Swift，Linux / CI 无头可测）。
///
/// 收敛保证：无支撑体素一律转碎块，碎块最终按列压实沉积到地面或被删除，
/// 因此 drain 之后不可能留下悬空体素 / 悬空碎块 / 卡住的预兆。
///
/// 性能约定（阶段 3 修复「巨卡」）：
///  - 初始场景设计为 100% 稳定，`init` 默认**不做破坏性收敛**（不 spawn、不连锁）；
///  - 静止时（无碎块 / 无待处理区域）`step` 直接返回，CPU 开销 O(1)；
///  - 悬空列表与计数只在支撑重算时更新一次，HUD / 看门狗读缓存；
///  - 动态碎块数量封顶，避免破坏后产生雪崩式开销。
public final class DestructionSim {
    public private(set) var world: VoxelWorld
    public var solver = StructureSolver()
    public private(set) var support: SupportResult
    public private(set) var debris: [Debris] = []
    public private(set) var time: Double = 0
    public var log: [String] = []

    /// 可见状态版本号：world 体素或碎块位置变化才递增。
    /// 渲染层据此门控网格重建，静止帧完全跳过。
    public private(set) var revision: Int = 0

    /// 同时存在的动态碎块上限；超出者直接压实沉积成废墟
    private let maxDebris = 48

    /// 改动区域排队，按预算分批处理，不会被分帧预算饿死
    private var pending: Set<VoxelCoord> = []
    private var needsSolve = false
    private var lastWatchdog: Double = 0
    private var nextDebrisID = 1
    private var chainGuard = 0

    /// 缓存：只在 `recomputeSupport()` 里更新一次
    private var cachedUnsupported: [VoxelCoord] = []
    private var cachedUnsupportedCount: Int = 0

    /// `settleInitial` 默认 false：地图保证初始稳定，构造时只做一次支撑求解。
    /// 早期版本在这里强制收敛，导致玩家还没操作整栋楼就变成碎块下落。
    public init(world: VoxelWorld, config: SolverConfig = SolverConfig(),
                settleInitial: Bool = false) {
        self.world = world
        self.solver = StructureSolver(config: config)
        self.support = SupportResult()
        recomputeSupport()
        log.append("init: solid=\(world.solidCount) chunks=\(world.chunkCount) unsupported=\(cachedUnsupportedCount)")
        if settleInitial {
            needsSolve = true
            processPending(budget: Int.max)
        }
    }

    private func recomputeSupport() {
        support = solver.solve(world)
        cachedUnsupported = support.unsupported(in: world)
        cachedUnsupportedCount = cachedUnsupported.count
    }

    // MARK: - 破坏

    /// 球形爆炸：按材质强度决定哪些体素被摧毁
    @discardableResult
    public func explode(at center: VoxelCoord, radius: Int, power: Int = 500) -> Int {
        var removed: [VoxelCoord] = []
        let r2 = radius * radius
        for dz in -radius...radius {
            for dy in -radius...radius {
                for dx in -radius...radius {
                    if dx * dx + dy * dy + dz * dz > r2 { continue }
                    let c = center.offset(dx, dy, dz)
                    let m = world.get(c.x, c.y, c.z)
                    guard m != 0 else { continue }
                    let d2 = max(dx * dx + dy * dy + dz * dz, 1)
                    let force = power / d2
                    if force >= MaterialStrength.limit(m) / 4 {
                        removed.append(c)
                    }
                }
            }
        }
        remove(removed)
        log.append("explode at (\(center.x),\(center.y),\(center.z)) r=\(radius) removed=\(removed.count)")
        return removed.count
    }

    /// 删除体素并把受影响区域（含 6 邻居）排队重算
    public func remove(_ cells: [VoxelCoord]) {
        var changed = false
        for c in cells {
            if world.get(c.x, c.y, c.z) != 0 {
                world.set(c.x, c.y, c.z, 0)
                changed = true
            }
            pending.insert(c)
            for (dx, dy, dz) in VoxelCoord.neighbors {
                pending.insert(c.offset(dx, dy, dz))
            }
        }
        if changed {
            needsSolve = true
            revision += 1
        }
    }

    /// 按预算处理排队区域；返回本轮是否做了重算
    @discardableResult
    public func processPending(budget: Int) -> Bool {
        guard needsSolve || !pending.isEmpty else { return false }
        // 预算用于「排队区域」的逐项处理，重算本身一次完成，避免被饿死
        let batch = pending.sorted().prefix(budget)
        for c in batch { pending.remove(c) }
        needsSolve = false
        recomputeSupport()
        spawnUnsupported()

        // 超载连锁：移除超载体素 → 再 solve → 再分组，直到稳定
        // App 运行时 loadEnabled=false，这里会立刻短路，不会引发雪崩。
        chainGuard = 0
        while chainGuard < 16 {
            chainGuard += 1
            let over = solver.overloaded(world, support: support)
            if over.isEmpty { break }
            remove(over)
            pending = []
            recomputeSupport()
            spawnUnsupported()
            log.append("overload chain #\(chainGuard): \(over.count) voxels")
        }
        return true
    }

    /// 把无支撑体素按 6 邻接分量转成碎块；小碎块直接删除
    private func spawnUnsupported() {
        let unsupported = cachedUnsupported
        guard !unsupported.isEmpty else { return }
        let groups = solver.components(Set(unsupported))
        for group in groups {
            if group.count <= 2 {
                remove(group)   // 转粒子 / 删除
                continue
            }
            let minC = group.min()!
            let cells: [(VoxelCoord, UInt8)] = group.map {
                (VoxelCoord($0.x - minC.x, $0.y - minC.y, $0.z - minC.z),
                 world.get($0.x, $0.y, $0.z))
            }
            for c in group { world.set(c.x, c.y, c.z, 0) }
            for c in group {
                for (dx, dy, dz) in VoxelCoord.neighbors {
                    pending.insert(c.offset(dx, dy, dz))
                }
            }
            let seed = abs(minC.x &* 7 &+ minC.y &* 13 &+ minC.z &* 17)
            let omenTime = 1.0 + Double(seed % 20) / 10.0   // 1 ~ 2.9 秒预兆
            let d = Debris(id: nextDebrisID, cells: cells, anchor: minC,
                           bornTime: time, isOmen: true,
                           omenDeadline: time + omenTime)
            nextDebrisID += 1
            if debris.count >= maxDebris {
                // 碎块已达上限：直接压实成废墟，不再产生动态实体
                settle(d)
            } else {
                debris.append(d)
            }
        }
        // 这些体素已全部转为碎块 / 删除，缓存必须同步清零：
        // 否则 HUD 会显示已经不存在的悬空数，看门狗还会对同一批重复 spawn。
        // 删除后可能新产生的悬空由下一帧 processPending 统一重算。
        cachedUnsupported = []
        cachedUnsupportedCount = 0
        needsSolve = true
        revision += 1
        log.append("spawn \(groups.count) debris groups from \(unsupported.count) unsupported voxels")
    }

    // MARK: - 每帧推进

    public func step(dt: Double) {
        time += dt

        // 静止时零开销：玩家没破坏、没有碎块、没有待处理区域，
        // 直接返回。早期版本这里仍会全量 solve + 看门狗扫描，造成「巨卡」。
        guard !debris.isEmpty || !pending.isEmpty || needsSolve else { return }

        // 碎块数量封顶：多余的立刻压实沉积
        if debris.count > maxDebris {
            let overflow = Array(debris.suffix(debris.count - maxDebris))
            for d in overflow { settle(d) }
            let ids = Set(overflow.map { $0.id })
            debris.removeAll { ids.contains($0.id) }
            needsSolve = true
            revision += 1
        }

        var visualChanged = false

        // 1) 预兆绝对超时：到点强制转动力学，不检查任何取消条件
        for i in debris.indices {
            if debris[i].isOmen && time >= debris[i].omenDeadline {
                debris[i].isOmen = false
                debris[i].velocity = 1.0
                debris[i].stillTime = 0
                visualChanged = true
            }
        }

        // 2) 碎块按整数体素步下落，撞到地面 / 已有体素就压实沉积
        var settled: [Int] = []
        for i in debris.indices {
            if debris[i].isOmen { continue }
            debris[i].velocity += 24.0 * dt
            let drop = Int(floor(debris[i].velocity * dt))
            if drop <= 0 {
                debris[i].stillTime += dt
                continue
            }
            let target = debris[i].anchor.offset(0, -drop, 0)
            let wouldCollide = debris[i].worldCells.contains { cell, _ in
                let y = cell.y - drop
                return y <= solver.config.groundLevel ||
                       world.get(cell.x, y, cell.z) != 0
            }
            if wouldCollide {
                settled.append(debris[i].id)
            } else {
                debris[i].anchor = target
                debris[i].stillTime = 0
                visualChanged = true
            }
        }
        if !settled.isEmpty {
            for id in settled {
                if let d = debris.first(where: { $0.id == id }) { settle(d) }
            }
            debris.removeAll { settled.contains($0.id) }
            needsSolve = true
        }

        // 3) 看门狗：每 0.5 秒扫描（静止帧已被上面的 guard 挡掉）
        if time - lastWatchdog >= 0.5 {
            lastWatchdog = time
            runWatchdog()
        }

        // 4) 排队区域按预算处理（不会被饿死；预算小则下帧继续）
        processPending(budget: 20_000)

        if visualChanged { revision += 1 }
    }

    private func runWatchdog() {
        log.append("watchdog scan t=\(String(format: "%.1f", time)) unsupported=\(cachedUnsupportedCount) debris=\(debris.count)")

        // 无支撑且静止超 1.5 秒的碎块强制唤醒下落
        for i in debris.indices where !debris[i].isOmen {
            if debris[i].stillTime > 1.5 && time - debris[i].bornTime > 3.0 {
                // 存在超 3 秒仍不动就打碎：缩成小碎屑，落地后由沉积逻辑删除
                debris[i].cells = Array(debris[i].cells.prefix(1))
                debris[i].velocity += 12
                debris[i].stillTime = 0
                log.append("watchdog: shattered debris #\(debris[i].id)")
            } else if debris[i].stillTime > 1.5 {
                // 无支撑且静止超 1.5 秒，强制唤醒下落
                debris[i].velocity += 6
                debris[i].stillTime = 0
            }
        }
        // 世界里残留的无支撑体素团立刻转碎块（读缓存，不再全量遍历）
        if cachedUnsupportedCount > 0 {
            log.append("watchdog: \(cachedUnsupportedCount) unsupported voxels at t=\(String(format: "%.1f", time))")
            spawnUnsupported()
        }
    }

    /// 碎块落地：按 (x,z) 列从地面向上找空位压实，保证沉积后一定有支撑
    private func settle(_ d: Debris) {
        var dropped = 0
        for (cell, m) in d.worldCells {
            var y = solver.config.groundLevel
            while world.get(cell.x, y, cell.z) != 0 { y += 1 }
            // 地基被天坑 / 激光挖穿时，落地的第一层要补成地面材质，
            // 否则沉积体素没有支撑源，会被反复判为悬空而永远收不住。
            let placed: UInt8 = (y == solver.config.groundLevel)
                ? Material.ground.rawValue : m
            world.set(cell.x, y, cell.z, placed)
            dropped += 1
            pending.insert(VoxelCoord(cell.x, y, cell.z))
        }
        needsSolve = true
        revision += 1
        log.append("settle debris #\(d.id): \(dropped) voxels")
    }

    /// 跑到稳定（或超时），返回最终报告
    @discardableResult
    public func drain(maxSeconds: Double = 60) -> FloatingReport {
        let limit = time + maxSeconds
        let stepDt = 1.0 / 30.0
        while time < limit {
            step(dt: stepDt)
            if floatingReport().isClean && pending.isEmpty { break }
        }
        // 兜底：仍有残留就多轮强制压实，直到干净或达到硬上限
        var guardCount = 0
        while !floatingReport().isClean && guardCount < 8 {
            for d in debris { settle(d) }
            debris.removeAll()
            pending = []
            needsSolve = true
            processPending(budget: Int.max)
            guardCount += 1
        }
        return floatingReport()
    }

    /// 供渲染层使用的世界快照：静态体素 + 正在下落 / 预兆中的碎块。
    /// 返回的是值拷贝，调用方可以安全地做网格 diff。
    /// 渲染层只在 `revision` 变化时调用它，静止帧不会触发。
    public func renderWorld() -> VoxelWorld {
        var w = world
        for d in debris {
            for (c, m) in d.worldCells {
                w.set(c.x, c.y, c.z, m)
            }
        }
        return w
    }

    /// 龙卷风等灾难：把下落中的碎块水平甩出并强制唤醒
    public func scatterDebris(dx: Int, dy: Int) {
        for i in debris.indices {
            let h = abs(debris[i].anchor.x &* 7 &+ debris[i].anchor.z &* 13)
            debris[i].anchor = debris[i].anchor.offset(h % 2 == 0 ? dx : -dx, dy, 0)
            debris[i].isOmen = false
            debris[i].velocity = max(debris[i].velocity, 4)
        }
        revision += 1
    }

    // MARK: - 报告 / 调试视图

    /// O(1) 报告：悬空计数读缓存，不再每次全量遍历 20 万格
    public func floatingReport() -> FloatingReport {
        var r = FloatingReport()
        r.unsupportedVoxels = cachedUnsupportedCount
        r.floatingDebris = debris.count
        r.stuckOmens = debris.filter { $0.isOmen && time > $0.omenDeadline + 0.5 }.count
        return r
    }

    /// 每个分块的主要支撑状态，供 Metal 调试视图着色
    public func chunkMarks() -> [ChunkKey: SupportMark] {
        var marks: [ChunkKey: SupportMark] = [:]
        for key in world.sortedChunkKeys {
            marks[key] = .supported
        }
        for c in cachedUnsupported {
            marks[VoxelWorld.key(c.x, c.y, c.z)] = .floating
        }
        for d in debris {
            for (cell, _) in d.worldCells {
                let k = VoxelWorld.key(cell.x, cell.y, cell.z)
                if d.isOmen { marks[k] = .pending }
                else if marks[k] != .pending { marks[k] = .floating }
            }
        }
        return marks
    }

    public func debugSnapshot() -> DebugSnapshot {
        var s = DebugSnapshot()
        s.chunkMarks = chunkMarks()
        s.floatingVoxels = cachedUnsupportedCount
        s.debrisCount = debris.count
        s.log = log
        return s
    }
}
