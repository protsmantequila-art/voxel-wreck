import Foundation

/// 确定性随机数（复现场景必须可重复）。
public struct DeterministicRNG {
    private var state: UInt64
    public init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    public mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    public mutating func float() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * float() }
}

/// 预兆区域：已判定失稳、等待坍塌的体素团。体素已从网格移除，因此不可能再支撑别人，
/// 也不存在“重新获得支撑”的路径 —— 预兆只能被提前，不能被取消。
public final class OmenRegion {
    public enum State { case omen, dynamic, done }
    public let id: Int
    public var voxels: [(x: Int32, y: Int32, z: Int32, m: Material)]
    public var deadline: Float
    public let startedAt: Float
    public var state: State = .omen
    public var bodyIDs: [Int] = []
    public var splitDepth = 0
    public var generation = 0

    init(id: Int, voxels: [(x: Int32, y: Int32, z: Int32, m: Material)], deadline: Float, now: Float) {
        self.id = id
        self.voxels = voxels
        self.deadline = deadline
        self.startedAt = now
    }
}

public struct FloatingReport: Codable {
    public var time: Float
    public var floatingStaticVoxels: Int
    public var floatingBodies: Int
    public var regionsPending: Int
    public var bodies: Int
    public var sleepingBodies: Int
    public var solidVoxels: Int
    public var particlesConverted: Int
    public var watchdogWakes: Int
    public var watchdogShatters: Int
    public var unsupportedSamples: [String]
}

public struct DebugSnapshot: Codable {
    public var time: Float
    public var counts: [String: Int]
    public var floatingStaticVoxels: Int
    public var floatingBodies: Int
    public var bodies: [[String: Float]]
    public var regions: [[String: Float]]
    public var log: [String]
}

/// 模拟总控：破坏事件 → 结构重算 → 预兆 → 刚体 → 休眠/并回 → 看门狗。
public final class Simulation {
    public let grid: VoxelGrid
    public let solver: StructureSolver
    public let world: BodyWorld
    public var config: SolverConfig {
        didSet { solver.config = config }
    }
    public private(set) var time: Float = 0
    public private(set) var regions: [OmenRegion] = []
    public var rng: DeterministicRNG
    public private(set) var log: [String] = []
    public private(set) var particlesConverted = 0
    public private(set) var watchdogWakes = 0
    public private(set) var watchdogShatters = 0
    public private(set) var mergeCount = 0
    /// 并回场景时因目标格已被占用而向上堆叠仍找不到空位、最终丢弃的体素数（应尽量为 0）。
    public private(set) var voxelsCompacted = 0
    /// 由玩家/场景直接移除的体素数（爆炸、切割、炸地基）。
    public private(set) var voxelsDestroyed = 0
    /// 预兆区域转刚体失败而丢弃的体素数（应恒为 0）。
    public private(set) var voxelsLostInConversion = 0
    public private(set) var statRegionsIn = 0
    public private(set) var statBodiesCreated = 0
    public private(set) var statSplitIn = 0
    public private(set) var statSplitOut = 0
    public private(set) var statMergeIn = 0
    public private(set) var statMergeWritten = 0
    /// 超载断裂的体素数（断裂处碎成碎屑）。
    public private(set) var voxelsBrokenByOverload = 0
    /// 事件钩子：音效 / 粒子 / 镜头震动从这里取（阶段 4 使用）。
    public var onEvent: ((String, Vec3, Float) -> Void)?

    private var nextBodyID = 1
    private var nextRegionID = 1
    private var watchdogTimer: Float = 0
    private var fullScanTimer: Float = 0
    private var mask: [UInt8]
    private var staticSuspects: Set<Int> = []
    private var mergeAttempts: [Int: Int] = [:]

    public init(grid: VoxelGrid, config: SolverConfig = SolverConfig(), seed: UInt64 = 20261212) {
        self.grid = grid
        self.config = config
        self.solver = StructureSolver(grid: grid, config: config)
        self.world = BodyWorld(grid: grid)
        self.rng = DeterministicRNG(seed: seed)
        self.mask = [UInt8](repeating: 0, count: grid.count)
        solver.rebuild()
        // 场景一开始就存在的无支撑体素也必须转成预兆区域，否则会永久悬空
        var unsupported: [Int] = []
        for i in 0..<grid.count where grid.isSolid(i) && solver.dist[i] == StructureSolver.inf {
            unsupported.append(i)
        }
        if !unsupported.isEmpty {
            createRegions(from: unsupported, reason: "初始无支撑")
        }
    }

    public var bodies: [RigidBody] { world.bodies }

    public func note(_ s: String) {
        log.append(String(format: "[%.2f] %@", time, s))
        if log.count > 4000 { log.removeFirst(log.count - 4000) }
    }

    // MARK: - 破坏入口

    /// 删除一批体素（调用方指定索引），随后做结构重算与连锁。
    public func removeVoxels(_ indices: [Int], reason: String) {
        guard !indices.isEmpty else { return }
        var removed: [Int] = []
        removed.reserveCapacity(indices.count)
        for i in indices where grid.isSolid(i) {
            let x = grid.x(i), y = grid.y(i), z = grid.z(i)
            grid.set(x, y, z, .air)
            removed.append(i)
        }
        voxelsDestroyed += removed.count
        note("破坏: \(reason) 移除 \(removed.count) 体素")
        wakeBodiesNear(removed)
        settleStructure(removed: removed, reason: reason)
    }

    /// 爆炸：球形移除 + 冲击波抛飞刚体 + 预兆只能提前。
    public func explode(center: Vec3, radius: Float, power: Float) {
        let c = center / voxelSize
        let r = radius / voxelSize
        var removed: [Int] = []
        let x0 = max(Int32(floor(c.x - r)), 0), x1 = min(Int32(ceil(c.x + r)), grid.sx - 1)
        let y0 = max(Int32(floor(c.y - r)), 0), y1 = min(Int32(ceil(c.y + r)), grid.sy - 1)
        let z0 = max(Int32(floor(c.z - r)), 0), z1 = min(Int32(ceil(c.z + r)), grid.sz - 1)
        var z = z0
        while z <= z1 {
            var y = y0
            while y <= y1 {
                var x = x0
                while x <= x1 {
                    let d = Vec3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5) - c
                    let m = grid.material(x, y, z)
                    if m != .air && m != .ground {
                        let resist: Float = m == .steel ? 0.6 : 1.0
                        if d.length <= r * resist + rng.range(-0.4, 0.4) {
                            removed.append(grid.index(x, y, z))
                        }
                    }
                    x += 1
                }
                y += 1
            }
            z += 1
        }
        if !removed.isEmpty {
            voxelsDestroyed += removed.count
            for i in removed { grid.set(grid.x(i), grid.y(i), grid.z(i), .air) }
            note("爆炸: 中心(\(Int(c.x)),\(Int(c.y)),\(Int(c.z))) 半径\(Int(r)) 移除 \(removed.count) 体素")
        }
        // 冲击波：抛飞刚体
        for b in world.bodies where !b.isSleeping {
            let d = b.position - center
            let dist = max(d.length, 0.2)
            if dist < radius * 3 {
                let strength = power * (1 - dist / (radius * 3)) / max(b.fragment.mass, 0.1)
                let dir = (d.normalized + Vec3(0, 0, 0.6)).normalized
                b.linearVelocity = b.linearVelocity + dir * strength
                b.angularVelocity = b.angularVelocity + Vec3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1)) * strength * 0.5
                b.isSleeping = false
                b.settleTime = 0
            }
        }
        // 预兆只能提前，不能取消
        for r in regions where r.state == .omen {
            var hit = false
            for v in r.voxels {
                let dv = Vec3(Float(v.x), Float(v.y), Float(v.z)) * voxelSize - center
                if dv.length < radius * 1.5 { hit = true; break }
            }
            if hit {
                r.deadline = min(r.deadline, time + 0.15)
            } else if config.omenCancellable {
                r.deadline = time + Float(config.omenMax) + 1.0   // 错误实现：被后续破坏推迟
            }
        }
        wakeBodiesNear(removed)
        settleStructure(removed: removed, reason: "爆炸")
        onEvent?("explosion", center, power)
    }

    // MARK: - 结构重算

    /// 炸地基：锚点集合改变，必须全量重算，然后所有失稳体素转预兆。
    public func removeGroundVoxels(_ indices: [Int], reason: String) {
        var removed: [Int] = []
        for i in indices where grid.isSolid(i) {
            grid.set(grid.x(i), grid.y(i), grid.z(i), .air)
            removed.append(i)
        }
        voxelsDestroyed += removed.count
        note("破坏: \(reason) 移除地基 \(removed.count) 体素")
        solver.rebuild()
        wakeBodiesNear(removed)
        var unsupported: [Int] = []
        for i in 0..<grid.count where grid.isSolid(i) && solver.dist[i] == StructureSolver.inf {
            unsupported.append(i)
        }
        if !unsupported.isEmpty { createRegions(from: unsupported, reason: reason) }
        runOverloadChain(reason: reason)
    }

    /// 超载连锁：断裂 → 荷载转移 → 继续，直到稳定。
    private func runOverloadChain(reason: String) {
        var guardCount = 0
        while guardCount < 64 {
            guardCount += 1
            let overloaded = solver.findOverloaded()
            if overloaded.isEmpty { break }
            var broken: [Int] = []
            for i in overloaded where grid.isSolid(i) {
                grid.set(grid.x(i), grid.y(i), grid.z(i), .air)
                broken.append(i)
            }
            if broken.isEmpty { break }
            voxelsBrokenByOverload += broken.count
            particlesConverted += broken.count
            note("超载断裂: \(broken.count) 体素 (连锁第\(guardCount)轮)")
            onEvent?("structuralBreak", Vec3.zero, Float(broken.count))
            let unsupported = solver.invalidate(broken)
            if !unsupported.isEmpty { createRegions(from: unsupported, reason: "超载连锁") }
        }
    }

    /// 增量重算 + 连锁：失效 → 新碎块转预兆 → 超载断裂 → 循环到稳定。
    private func settleStructure(removed: [Int], reason: String) {
        var pendingRemoval = removed
        var guardCount = 0
        while guardCount < 64 {
            guardCount += 1
            let unsupported = pendingRemoval.isEmpty ? [] : solver.invalidate(pendingRemoval)
            if !unsupported.isEmpty {
                createRegions(from: unsupported, reason: reason)
            }
            let overloaded = solver.findOverloaded()
            if overloaded.isEmpty { break }
            // 超载断裂：荷载转移给邻近结构后继续连锁
            var broken: [Int] = []
            for i in overloaded where grid.isSolid(i) {
                let x = grid.x(i), y = grid.y(i), z = grid.z(i)
                grid.set(x, y, z, .air)
                broken.append(i)
            }
            if broken.isEmpty { break }
            voxelsBrokenByOverload += broken.count
            particlesConverted += broken.count
            note("超载断裂: \(broken.count) 体素 (连锁第\(guardCount)轮)")
            onEvent?("structuralBreak", Vec3.zero, Float(broken.count))
            pendingRemoval = broken
        }
    }

    /// 把无支撑体素按 6 邻接连通分量分组，每组建一个预兆区域。
    private func createRegions(from indices: [Int], reason: String, generation: Int = 0) {
        for i in indices { mask[i] = 1 }
        var groups: [[Int]] = []
        for start in indices {
            guard mask[start] == 1 else { continue }
            var comp: [Int] = []
            var stack = [start]
            mask[start] = 2
            while let v = stack.popLast() {
                comp.append(v)
                grid.forEachNeighbor(v) { n, _ in
                    if mask[n] == 1 {
                        mask[n] = 2
                        stack.append(n)
                    }
                }
            }
            groups.append(comp)
        }
        for i in indices { mask[i] = 0 }

        for comp in groups {
            let nonSolid = comp.filter { !grid.isSolid($0) }.count
            if nonSolid > 0 {
                note("泄漏预警: 预兆区域含 \(nonSolid) 个已被删除的体素（共 \(comp.count)）")
            }
            if comp.count < config.minFragmentVoxels {
                // 过小碎块直接转粒子
                for i in comp { grid.set(grid.x(i), grid.y(i), grid.z(i), .air) }
                particlesConverted += comp.count
                continue
            }
            var voxels: [(x: Int32, y: Int32, z: Int32, m: Material)] = []
            voxels.reserveCapacity(comp.count)
            for i in comp {
                let m = grid.materialAt(i)
                voxels.append((grid.x(i), grid.y(i), grid.z(i), m))
                grid.set(grid.x(i), grid.y(i), grid.z(i), .air)   // 从网格移除，不再支撑别人
            }
            let duration = rng.range(Float(config.omenMin), Float(config.omenMax))
            statRegionsIn += voxels.count
            let region = OmenRegion(id: nextRegionID, voxels: voxels, deadline: time + duration, now: time)
            region.generation = generation
            nextRegionID += 1
            regions.append(region)
            staticSuspects.remove(comp[0])
            note("预兆: 区域#\(region.id) \(voxels.count) 体素, 倒计时 \(String(format: "%.2f", duration))s, 原因=\(reason)")
            onEvent?("omen", regionCenter(voxels), Float(voxels.count))
        }
        if !config.recheckNewFragments {
            // 错误实现：新碎块不重新检查，留一部分体素在网格里悬着
            for comp in groups where comp.count > 8 {
                for i in comp.prefix(comp.count / 2) {
                    let v = voxelsOf(index: i)
                    grid.set(v.0, v.1, v.2, v.3)
                    staticSuspects.insert(grid.index(v.0, v.1, v.2))
                }
            }
        }
    }

    private func voxelsOf(index i: Int) -> (Int32, Int32, Int32, Material) {
        (grid.x(i), grid.y(i), grid.z(i), Material.concrete)
    }

    private func regionCenter(_ voxels: [(x: Int32, y: Int32, z: Int32, m: Material)]) -> Vec3 {
        var c = Vec3.zero
        for v in voxels { c = c + Vec3(Float(v.x), Float(v.y), Float(v.z)) }
        return c / Float(max(voxels.count, 1)) * voxelSize
    }

    // MARK: - 预兆 → 刚体

    private func convertDueRegions() {
        for r in regions where r.state == .omen {
            if config.omenTimeout && time >= r.deadline {
                convertRegion(r)
            }
            // omenTimeout == false 时永远不转 → 卡在预兆（错误实现）
        }
        regions.removeAll { $0.state == .done }
    }

    private func convertRegion(_ r: OmenRegion) {
        var indices: [Int] = []
        indices.reserveCapacity(r.voxels.count)
        // 临时写回网格以复用 Fragment 构造（同一连通分量）
        for v in r.voxels { grid.set(v.x, v.y, v.z, v.m) }
        for v in r.voxels { indices.append(grid.index(v.x, v.y, v.z)) }
        guard let fragment = Fragment(grid: grid, indices: indices) else {
            for v in r.voxels { grid.set(v.x, v.y, v.z, .air) }
            voxelsLostInConversion += r.voxels.count
            r.state = .done
            return
        }
        for v in r.voxels { grid.set(v.x, v.y, v.z, .air) }
        let errors = fragment.validateBoxes()
        if !errors.isEmpty { note("碰撞体校验失败: \(errors.prefix(3).joined(separator: "; "))") }
        if r.generation >= 3 {
            // 反复悬停的碎块：不再生成刚体，直接转粒子
            for v in r.voxels { grid.set(v.x, v.y, v.z, .air) }
            particlesConverted += r.voxels.count
            r.state = .done
            note("反复悬停: 区域#\(r.id) 转粒子")
            return
        }
        if fragment.voxelCount != r.voxels.count {
            note("泄漏预警: 区域#\(r.id) 体素=\(r.voxels.count) 但碎块只有 \(fragment.voxelCount)")
        }
        statBodiesCreated += fragment.voxelCount
        let body = RigidBody(id: nextBodyID, fragment: fragment)
        body.generation = r.generation
        nextBodyID += 1
        body.linearVelocity = Vec3(0, 0, -0.2)
        world.bodies.append(body)
        r.bodyIDs.append(body.id)
        r.state = .dynamic
        note("转刚体: 区域#\(r.id) → 刚体#\(body.id) \(fragment.voxelCount) 体素, 盒体 \(fragment.boxes.count) 个, 质量 \(String(format: "%.1f", fragment.mass))kg")
        onEvent?("collapseStart", body.position, fragment.mass)
        enforceBodyLimit()
    }

    // MARK: - 步进

    public func step(dt: Float) {
        time += dt
        convertDueRegions()
        world.generateContacts()
        world.propagateSupport()
        world.solve(dt: dt)
        world.integrate(dt: dt)
        handleImpacts()
        updateSleep(dt: dt)
        mergeBackSleepers()
        if config.watchdogEnabled {
            watchdogTimer += dt
            if watchdogTimer >= Float(config.watchdogScanInterval) {
                watchdogTimer = 0
                runWatchdog()
            }
        }
    }

    /// 撞击分裂：大块先整体下坠，撞击时才碎开。
    private func handleImpacts() {
        var toSplit: [Int] = []
        for (idx, b) in world.bodies.enumerated() where !b.isSleeping {
            if b.splitCooldown > 0 { b.splitCooldown -= 1.0 / 60.0 }
            guard b.peakImpulse > 0, b.splitCooldown <= 0 else { continue }
            let toughness = b.fragment.boxes.map { MaterialProps.of($0.material).impactToughness }.min() ?? 5
            // 撞击剧烈程度用速度改变量衡量（冲量 / 质量），而不是原始冲量
            let deltaV = b.peakImpulse * b.invMass
            if deltaV > toughness && b.fragment.voxelCount >= config.minFragmentVoxels * 2 {
                toSplit.append(idx)
            }
        }
        // 每步只处理一个：分裂会增删刚体，多个同时处理会让索引失效
        if let idx = toSplit.first { splitBody(at: idx, depth: 0) }
    }

    private func splitBody(at index: Int, depth: Int) {
        guard index < world.bodies.count else { return }
        let body = world.bodies[index]
        guard depth < 3, body.fragment.voxelCount >= config.minFragmentVoxels * 2 else { return }
        let f = body.fragment
        let planePoint = f.localCOM + Vec3(rng.range(-0.2, 0.2), rng.range(-0.2, 0.2), rng.range(-0.2, 0.2)) * Float(max(f.lx, f.ly, f.lz))
        var n = Vec3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-0.3, 0.3))
        if n.length < 0.05 { n = Vec3(1, 0, 0) }
        n = n.normalized

        var sideA: [(x: Int, y: Int, z: Int, m: Material)] = []
        var sideB: [(x: Int, y: Int, z: Int, m: Material)] = []
        f.forEachSolidVoxel { x, y, z, m in
            let p = Vec3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5) - planePoint
            if p.dot(n) >= 0 { sideA.append((x, y, z, m)) } else { sideB.append((x, y, z, m)) }
        }
        guard !sideA.isEmpty, !sideB.isEmpty else { return }

        let pieces = connectedPieces(sideA) + connectedPieces(sideB)
        guard pieces.count > 1 else { return }
        statSplitIn += f.voxelCount

        world.bodies.remove(at: index)
        for piece in pieces {
            guard let frag = Fragment(localVoxels: piece, origin: Vec3.zero) else {
                particlesConverted += piece.count
                continue
            }
            let offset = (frag.localCOM - f.localCOM) * voxelSize
            let pos = body.position + body.rot.mul(offset)
            let nb = RigidBody(id: nextBodyID, fragment: frag, position: pos, orientation: body.orientation)
            nextBodyID += 1
            nb.linearVelocity = body.linearVelocity + body.angularVelocity.cross(pos - body.position)
            nb.angularVelocity = body.angularVelocity
            nb.isRagdoll = body.isRagdoll
            nb.splitCooldown = 0.25
            statSplitOut += frag.voxelCount
            world.bodies.append(nb)
            if frag.voxelCount < config.minFragmentVoxels {
                // 过小碎块转粒子
                particlesConverted += frag.voxelCount
                world.bodies.removeLast()
            }
        }
        onEvent?("impactShatter", body.position, f.mass)
        enforceBodyLimit()
    }

    /// 局部体素集合按 6 邻接拆成连通块。
    private func connectedPieces(_ voxels: [(x: Int, y: Int, z: Int, m: Material)]) -> [[(x: Int, y: Int, z: Int, m: Material)]] {
        var map: [Int: Int] = [:]
        for (i, v) in voxels.enumerated() {
            // 键必须覆盖整个坐标范围，否则冲突会静默丢体素
            map[v.x &* 1_000_000 &+ v.y &* 1_000 &+ v.z] = i
        }
        var visited = [Bool](repeating: false, count: voxels.count)
        var result: [[(x: Int, y: Int, z: Int, m: Material)]] = []
        for start in voxels.indices where !visited[start] {
            var comp: [(x: Int, y: Int, z: Int, m: Material)] = []
            var stack = [start]
            visited[start] = true
            while let i = stack.popLast() {
                let v = voxels[i]
                comp.append(v)
                for d in [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)] {
                    let key = (v.x + d.0) &* 1_000_000 &+ (v.y + d.1) &* 1_000 &+ (v.z + d.2)
                    if let j = map[key], !visited[j] {
                        visited[j] = true
                        stack.append(j)
                    }
                }
            }
            result.append(comp)
        }
        return result
    }

    // MARK: - 休眠与唤醒

    private func updateSleep(dt: Float) {
        for b in world.bodies {
            if b.isSleeping { b.asleepTime += dt; continue }
            let slow = b.speed < 0.25 && b.angularSpeed < 0.8
            if slow { b.settleTime += dt } else { b.settleTime = 0 }
            // 稳定 = 有静态支撑，或传递支撑（压在有支撑的刚体上）；搭拱架桥不算
            let stable = b.supportedTransitively || (config.archBridgeCountsAsStable && b.touchingDynamic)
            if config.eagerSleep {
                // 错误实现：一接触就休眠
                if b.supportedByStatic || b.touchingDynamic {
                    b.isSleeping = true
                    b.linearVelocity = Vec3.zero
                    b.angularVelocity = Vec3.zero
                    b.asleepTime = 0
                }
            } else if stable && b.settleTime >= Float(config.sleepSettleTime) {
                b.isSleeping = true
                b.linearVelocity = Vec3.zero
                b.angularVelocity = Vec3.zero
                b.asleepTime = 0
            }
        }
    }

    /// 支撑被移除时唤醒周围刚体。
    public func wakeBodiesNear(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        for i in indices {
            let p = Vec3(Float(grid.x(i)), Float(grid.y(i)), Float(grid.z(i))) * voxelSize
            for b in world.bodies {
                let pad: Float = 0.15
                if p.x >= b.aabbMin.x - pad && p.x <= b.aabbMax.x + pad &&
                   p.y >= b.aabbMin.y - pad && p.y <= b.aabbMax.y + pad &&
                   p.z >= b.aabbMin.z - pad && p.z <= b.aabbMax.z + pad {
                    if b.isSleeping { b.isSleeping = false; b.settleTime = 0 }
                }
            }
        }
        // 唤醒搭在其上的其它刚体
        for b in world.bodies where !b.isSleeping && b.touchingDynamic {
            for o in world.bodies where o.isSleeping && o.touchingDynamic {
                if abs(o.position.z - b.position.z) < Float(max(b.fragment.lz, o.fragment.lz)) * voxelSize * 1.5 {
                    o.isSleeping = false
                    o.settleTime = 0
                }
            }
        }
    }

    // MARK: - 并回场景

    /// 把刚体按当前姿态体素化回场景，并让结构求解器重新判定支撑。
    /// 失稳的体素会变成新的预兆区域继续下落；反复失稳（代数 ≥ 3）则转粒子。
    private func mergeBody(_ b: RigidBody, reason: String) -> [Int] {
        if b.generation >= 3 {
            particlesConverted += b.fragment.voxelCount
            note("反复悬停: 刚体#\(b.id) 体素=\(b.fragment.voxelCount) 转粒子")
            return []
        }
        // 1) 先算出每个体素的目标格
        var cells: [(gx: Int32, gy: Int32, gz: Int32, m: Material)] = []
        cells.reserveCapacity(b.fragment.voxelCount)
        b.fragment.forEachSolidVoxel { x, y, z, m in
            let w = b.worldPoint(localVoxelX: x, y, z)
            // 越界的体素钳制到世界边界内，保证质量不丢
            let gx = min(max(Int32(floor(w.x / voxelSize)), 0), grid.sx - 1)
            let gy = min(max(Int32(floor(w.y / voxelSize)), 0), grid.sy - 1)
            let gz = min(max(Int32(floor(w.z / voxelSize)), 0), grid.sz - 1)
            cells.append((gx, gy, gz, m))
        }
        // 2) 整体上移，直到与已有结构的重叠足够少（避免把碎块“写进”矗立的楼体里）
        var shift: Int32 = 0
        var collisions = 0
        let tolerance = max(4, cells.count / 20)
        while shift < 80 {
            collisions = 0
            for c in cells where grid.material(c.gx, c.gy, c.gz + shift) != .air { collisions += 1 }
            if collisions <= tolerance { break }
            shift += 1
        }
        // 3) 写入
        statMergeIn += cells.count
        var added: [Int] = []
        added.reserveCapacity(cells.count)
        for c in cells {
            let gz = c.gz + shift
            guard grid.inBounds(c.gx, c.gy, gz) else { voxelsCompacted += 1; continue }
            if grid.material(c.gx, c.gy, gz) != .air {
                // 仍然重叠的少量体素：就近找空位，找不到才算压实
                var placed = false
                search: for dz in 1...8 {
                    for dx in -1...1 { for dy in -1...1 {
                        let nx = c.gx + Int32(dx), ny = c.gy + Int32(dy), nz = gz + Int32(dz)
                        guard grid.inBounds(nx, ny, nz), grid.material(nx, ny, nz) == .air else { continue }
                        grid.set(nx, ny, nz, c.m)
                        added.append(grid.index(nx, ny, nz))
                        placed = true
                        break search
                    }}
                }
                if !placed { voxelsCompacted += 1 }
                continue
            }
            grid.set(c.gx, c.gy, gz, c.m)
            added.append(grid.index(c.gx, c.gy, gz))
        }
        statMergeWritten += added.count
        if cells.count > 500 || voxelsCompacted > 0 {
            note("并回: 刚体#\(b.id) 体素=\(cells.count) 上移=\(shift) 写入=\(added.count) 累计压实=\(voxelsCompacted) 位置=(\(String(format: "%.1f", b.position.x)),\(String(format: "%.1f", b.position.y)),\(String(format: "%.1f", b.position.z))) 数值复位=\(b.nanResets)")
        }
        return added
    }

    /// 把一批并回场景的体素交给结构求解器判定支撑；失稳的转预兆区域。
    private func commitMerge(_ added: [Int], reason: String, generation: Int) {
        guard !added.isEmpty else { return }
        let unsupported = solver.insert(added)
        if !unsupported.isEmpty {
            createRegions(from: unsupported, reason: reason, generation: generation)
        }
    }

    /// 静止且有支撑的碎块并回场景（废墟保留）。
    private func mergeBackSleepers() {
        var mergedAny = false
        var batchAdded: [Int] = []
        var batchGeneration = 0
        var removedBodies: [RigidBody] = []
        var i = 0
        while i < world.bodies.count {
            let b = world.bodies[i]
            if b.isSleeping && b.asleepTime >= 1.0 && b.supportedTransitively && !b.isRagdoll {
                let attempts = mergeAttempts[b.id] ?? 0
                if attempts >= 3 {
                    // 反复并回失败：打碎成粒子
                    particlesConverted += b.fragment.voxelCount
                    removedBodies.append(b)
                    world.bodies.remove(at: i)
                    continue
                }
                mergeAttempts[b.id] = attempts + 1
                removedBodies.append(b)
                world.bodies.remove(at: i)
                let added = mergeBody(b, reason: "休眠并回")
                if !added.isEmpty {
                    batchAdded.append(contentsOf: added)
                    batchGeneration = max(batchGeneration, b.generation)
                    mergedAny = true
                    mergeCount += 1
                }
                continue
            }
            i += 1
        }
        if !batchAdded.isEmpty {
            // 一帧内所有并回的体素只做一次结构更新
            commitMerge(batchAdded, reason: "并回后失稳", generation: batchGeneration + 1)
            let overloaded = solver.findOverloaded()
            if !overloaded.isEmpty {
                var broken: [Int] = []
                for v in overloaded where grid.isSolid(v) {
                    grid.set(grid.x(v), grid.y(v), grid.z(v), .air)
                    broken.append(v)
                }
                voxelsBrokenByOverload += broken.count
                particlesConverted += broken.count
                if !broken.isEmpty {
                    let un = solver.invalidate(broken)
                    if !un.isEmpty { createRegions(from: un, reason: "并回后超载") }
                }
            }
        }
        wakeBodiesAbove(removed: removedBodies)
        if mergedAny { onEvent?("mergeBack", Vec3.zero, 0) }
    }

    // MARK: - 看门狗

    private func runWatchdog() {
        let interval = Float(config.watchdogScanInterval)
        // 1) 静态悬空体素团：强制转为下落
        // Set 的遍历顺序在 Swift 里按进程随机，必须排序才能保证确定性复现
        var suspects = Set(staticSuspects.filter { grid.isSolid($0) && solver.dist[$0] == StructureSolver.inf })
        fullScanTimer += interval
        if fullScanTimer >= 2.0 {
            fullScanTimer = 0
            // 用独立于求解器的真实连通性扫描：增量更新可能留下过期的“已支撑”标记
            let truly = countTrulyFloating()
            if truly.count > 0 {
                var visited = [UInt8](repeating: 0, count: grid.count)
                var stack: [Int] = []
                let layer = Int(grid.sx) * Int(grid.sy)
                for i in 0..<layer where grid.isSolid(i) { visited[i] = 1; stack.append(i) }
                while let v = stack.popLast() {
                    grid.forEachNeighbor(v) { n, _ in
                        if visited[n] == 0 && grid.isSolid(n) { visited[n] = 1; stack.append(n) }
                    }
                }
                for i in 0..<grid.count where grid.isSolid(i) && visited[i] == 0 {
                    suspects.insert(i)
                }
            }
        }
        if !suspects.isEmpty {
            let list = suspects.sorted()
            staticSuspects.removeAll()
            note("看门狗: 发现 \(list.count) 个静态悬空体素，强制转下落")
            createRegions(from: list, reason: "看门狗")
            for r in regions where r.state == .omen { r.deadline = min(r.deadline, time + 0.1) }
        }

        // 2) 刚体（含布娃娃）
        var toShatter: [Int] = []
        for (idx, b) in world.bodies.enumerated() {
            if b.isSleeping {
                if !b.supportedTransitively { b.floatingTime += interval } else { b.floatingTime = 0 }
            } else {
                // 悬空 = 没有传递支撑，且没有在自由下落（速度很小却没落地）
                let hovering = b.speed < 1.5 && b.angularSpeed < 3.0
                if hovering && !b.supportedTransitively { b.floatingTime += interval } else { b.floatingTime = 0 }
            }
            if b.floatingTime >= Float(config.watchdogWakeAfter) && b.floatingTime < Float(config.watchdogShatterAfter) {
                if b.isSleeping { b.isSleeping = false; b.asleepTime = 0 }
                b.settleTime = 0
                b.linearVelocity = b.linearVelocity + Vec3(rng.range(-0.3, 0.3), rng.range(-0.3, 0.3), -0.5)
                b.angularVelocity = b.angularVelocity + Vec3(rng.range(-0.5, 0.5), rng.range(-0.5, 0.5), 0)
                watchdogWakes += 1
                note("看门狗: 唤醒刚体#\(b.id)（无支撑静止 \(String(format: "%.1f", b.floatingTime))s）")
            } else if b.floatingTime >= Float(config.watchdogShatterAfter) {
                toShatter.append(idx)
            }
        }
        for idx in toShatter.reversed() {
            let b = world.bodies[idx]
            watchdogShatters += 1
            note("看门狗: 强制落位刚体#\(b.id)（悬空 3 秒仍不动）")
            world.bodies.remove(at: idx)
            let added = mergeBody(b, reason: "看门狗强制落位")
            commitMerge(added, reason: "强制落位后失稳", generation: b.generation + 1)
        }
        // 寿命兜底：长时间不休眠的刚体强制落位，保证系统收敛
        var i = 0
        while i < world.bodies.count {
            let b = world.bodies[i]
            if !b.isSleeping && b.age > 6.0 {
                note("寿命兜底: 刚体#\(b.id) 强制落位")
                world.bodies.remove(at: i)
                let added = mergeBody(b, reason: "寿命兜底")
                commitMerge(added, reason: "寿命兜底后失稳", generation: b.generation + 1)
                continue
            }
            i += 1
        }
    }

    /// 活动刚体数量上限：超出时把最小的碎块转成粒子。
    /// 刚体被移除（并回 / 转粒子 / 打碎）后，唤醒压在它上面的刚体。
    private func wakeBodiesAbove(removed: [RigidBody]) {
        guard !removed.isEmpty else { return }
        for r in removed {
            for b in world.bodies where b.isSleeping {
                let pad: Float = 0.2
                if r.aabbMax.x + pad >= b.aabbMin.x && r.aabbMin.x - pad <= b.aabbMax.x &&
                   r.aabbMax.y + pad >= b.aabbMin.y && r.aabbMin.y - pad <= b.aabbMax.y &&
                   r.aabbMax.z + pad >= b.aabbMin.z && r.aabbMin.z - pad <= b.aabbMax.z {
                    b.isSleeping = false
                    b.settleTime = 0
                    b.asleepTime = 0
                }
            }
        }
    }

    private func enforceBodyLimit() {
        var guardCount = 0
        while world.bodies.count > config.maxActiveBodies && guardCount < 64 {
            guardCount += 1
            var smallest = 0
            for (i, b) in world.bodies.enumerated() where b.fragment.voxelCount < world.bodies[smallest].fragment.voxelCount {
                smallest = i
            }
            let b = world.bodies[smallest]
            note("刚体上限: 刚体#\(b.id)(\(b.fragment.voxelCount) 体素) 体素化回场景")
            world.bodies.remove(at: smallest)
            let added = mergeBody(b, reason: "刚体上限")
            commitMerge(added, reason: "刚体上限后失稳", generation: b.generation + 1)
        }
    }

    // MARK: - 报告与调试

    /// 当前悬空统计。
    public func floatingReport() -> FloatingReport {
        let truly = countTrulyFloating()
        let floatingVoxels = truly.count
        let samples = truly.samples
        var floatingBodies = 0
        var sleeping = 0
        for b in world.bodies {
            if b.isSleeping { sleeping += 1 }
            let hovering = !b.supportedTransitively && b.speed < 0.3 && b.angularSpeed < 1.0
                && b.floatingTime >= Float(config.watchdogScanInterval)
            if hovering { floatingBodies += 1 }
        }
        return FloatingReport(
            time: time,
            floatingStaticVoxels: floatingVoxels,
            floatingBodies: floatingBodies,
            regionsPending: regions.filter { $0.state == .omen }.count,
            bodies: world.bodies.count,
            sleepingBodies: sleeping,
            solidVoxels: grid.solidVoxels,
            particlesConverted: particlesConverted,
            watchdogWakes: watchdogWakes,
            watchdogShatters: watchdogShatters,
            unsupportedSamples: samples
        )
    }

    /// 真实悬空体素数：独立于求解器内部状态，直接从地基层做 6 邻接 BFS 统计不可达的实体体素。
    /// 求解器自身的 dist 可能在某些错误实现下保留过期标记，只有这个指标能发现。
    public func countTrulyFloating() -> (count: Int, samples: [String]) {
        var visited = [UInt8](repeating: 0, count: grid.count)
        var stack: [Int] = []
        let layer = Int(grid.sx) * Int(grid.sy)
        for i in 0..<layer where grid.isSolid(i) {
            visited[i] = 1
            stack.append(i)
        }
        while let v = stack.popLast() {
            grid.forEachNeighbor(v) { n, _ in
                if visited[n] == 0 && grid.isSolid(n) {
                    visited[n] = 1
                    stack.append(n)
                }
            }
        }
        var count = 0
        var samples: [String] = []
        for i in 0..<grid.count where grid.isSolid(i) && visited[i] == 0 {
            count += 1
            if samples.count < 6 {
                samples.append("(\(grid.x(i)),\(grid.y(i)),\(grid.z(i)))")
            }
        }
        return (count, samples)
    }

    /// 调试视图用：单个体素的支撑分类。
    public func supportClass(of i: Int) -> SupportClass {
        if !grid.isSolid(i) { return .unsupported }
        if solver.dist[i] == StructureSolver.inf { return .unsupported }
        return .supported
    }

    /// 一键导出场景状态与日志（JSON）。
    public func exportSnapshot() -> String {
        var counts: [String: Int] = [:]
        var i = 0
        while i < grid.count {
            if grid.isSolid(i) {
                let c = supportClass(of: i).label
                counts[c, default: 0] += 1
            }
            i += 1
        }
        for r in regions where r.state == .omen { counts["待坍塌", default: 0] += r.voxels.count }
        for b in world.bodies {
            let key = b.isSleeping ? "休眠" : "运动"
            counts[key, default: 0] += b.fragment.voxelCount
        }
        let snap = DebugSnapshot(
            time: time,
            counts: counts,
            floatingStaticVoxels: floatingReport().floatingStaticVoxels,
            floatingBodies: floatingReport().floatingBodies,
            bodies: world.bodies.map { b in
                ["id": Float(b.id), "x": b.position.x, "y": b.position.y, "z": b.position.z,
                 "vx": b.linearVelocity.x, "vy": b.linearVelocity.y, "vz": b.linearVelocity.z,
                 "voxels": Float(b.fragment.voxelCount), "sleeping": b.isSleeping ? 1 : 0,
                 "floatingTime": b.floatingTime]
            },
            regions: regions.map { r in
                ["id": Float(r.id), "voxels": Float(r.voxels.count), "deadline": r.deadline,
                 "state": r.state == .omen ? 0 : 1]
            },
            log: Array(log.suffix(200))
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(data: enc.encode(snap), encoding: .utf8)) ?? "{}"
    }

    /// 质量账本：网格 + 刚体 + 待坍塌区域 + 粒子 + 直接破坏 + 转换丢失。必须恒等于初始体素数。
    public func ledger() -> Int {
        var total = grid.solidVoxels + particlesConverted + voxelsDestroyed + voxelsLostInConversion
        for b in world.bodies { total += b.fragment.voxelCount }
        for r in regions where r.state == .omen { total += r.voxels.count }
        return total
    }

    /// 收尾：强制把剩余预兆转刚体、让所有碎块落地并回场景，直到稳定或超时。
    public func drain(maxSeconds: Float, dt: Float = 1.0 / 60.0) -> Bool {
        let end = time + maxSeconds
        while time < end {
            if regions.allSatisfy({ $0.state != .omen }) && world.bodies.isEmpty { return true }
            for r in regions where r.state == .omen { r.deadline = min(r.deadline, time) }
            step(dt: dt)
        }
        return regions.allSatisfy({ $0.state != .omen }) && world.bodies.isEmpty
    }
}
