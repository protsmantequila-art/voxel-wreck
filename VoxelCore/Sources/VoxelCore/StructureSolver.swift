import Foundation

/// 求解器配置。每一项都对应 P0 清单里的一条；关掉即退回“朴素实现”，用于 A/B 对照实测真凶。
public struct SolverConfig {
    // —— 支撑与连通性 ——
    /// true: 6 邻接（仅面相邻）。false: 26 邻接，含斜角（错误实现）。
    public var sixNeighborOnly = true
    /// true: 世界边界（侧面/顶面）也提供支撑（错误实现）。
    public var worldBoundsSupport = false
    /// true: 已被毁的体素仍被当作支撑（错误实现）。
    public var destroyedStillSupports = false
    /// true: 单体素宽的细连接视为断裂。
    public var thinLinkBreaks = true
    /// true: 启用悬挑长度上限，超过即断。
    public var cantileverLimitEnabled = true

    // —— 重算调度 ——
    /// true: 改动区域排队处理并受每帧预算限制，可能饿死（错误实现）。
    public var queueStarvable = false
    /// 饿死模式下每帧最多处理的节点数。
    public var refillBudgetPerTick = 400
    /// true: 沿支撑树向下追踪失效并重算受影响区域。false: 只清被毁体素的直接邻居（错误实现，
    /// 后代体素会留在半空）。
    public var chainInvalidation = true
    /// true: 每次破坏后对新分出的碎块重新做结构检查。
    public var recheckNewFragments = true

    // —— 预兆状态机 ——
    /// true: 预兆倒计时可被后续破坏取消（错误实现）。
    public var omenCancellable = false
    /// true: 预兆有超时，到点强制转动力学刚体。
    public var omenTimeout = true
    /// 预兆时长范围（秒）。
    public var omenMin = 1.0
    public var omenMax = 3.0

    // —— 休眠 ——
    /// true: 一接触就允许休眠（错误实现）。
    public var eagerSleep = false
    /// true: 碎块互相搭拱架桥也算稳定（错误实现）。
    public var archBridgeCountsAsStable = false
    /// 连续静止多久才允许休眠（秒）。
    public var sleepSettleTime = 0.6

    // —— 兜底 ——
    public var watchdogEnabled = true
    public var watchdogScanInterval = 0.5
    public var watchdogWakeAfter = 1.5
    public var watchdogShatterAfter = 3.0
    public var minFragmentVoxels = 6

    // —— 刚体上限 ——
    public var maxActiveBodies = 96

    public init() {}
}

/// 结构求解器：连通性（支撑路径）+ 细连接 + 悬挑 + 荷载传递 + 超载断裂。
public final class StructureSolver {
    public static let inf: Float32 = 1.0e30

    public let grid: VoxelGrid
    public var config: SolverConfig

    /// 支撑距离：到达地基的最小“悬挑步数”。竖直受压 0，水平 1，悬挂 2。inf = 无支撑。
    public private(set) var dist: [Float32]
    private var parent: [Int32]
    private var loadV: [Float32]      // 来自正上方子节点的荷载
    private var loadL: [Float32]      // 来自水平/悬挂子节点的荷载
    private var runA: [Int16]         // 悬挑 DP 临时数组
    private var runB: [Int16]
    public private(set) var overhangX: [Int16]  // x 方向单侧悬挑长度（双向支撑为 0）
    public private(set) var overhangY: [Int16]
    private var queued: [UInt8]
    private var ghost: [UInt8]        // 已毁体素（仅 destroyedStillSupports 时作为支撑）
    private var refillQueue: [Int] = []    // 饿死模式下的残留队列
    private var scratchTargets: [Int] = []
    private var refillHead = 0

    private var structureVoxels: [Int] = []
    private var structureDirty = true
    private var dirtyLayers: Set<Int32> = []

    public private(set) var pendingUnsupported: [Int] = []

    public init(grid: VoxelGrid, config: SolverConfig = SolverConfig()) {
        self.grid = grid
        self.config = config
        let n = grid.count
        dist = [Float32](repeating: StructureSolver.inf, count: n)
        parent = [Int32](repeating: -1, count: n)
        loadV = [Float32](repeating: 0, count: n)
        loadL = [Float32](repeating: 0, count: n)
        runA = [Int16](repeating: 0, count: n)
        runB = [Int16](repeating: 0, count: n)
        overhangX = [Int16](repeating: 0, count: n)
        overhangY = [Int16](repeating: 0, count: n)
        queued = [UInt8](repeating: 0, count: n)
        ghost = [UInt8](repeating: 0, count: n)
    }

    // MARK: - 邻接与转移规则

    @inline(__always) private func transferCost(from v: Int, to u: Int) -> Float32 {
        let dz = grid.z(u) - grid.z(v)
        if dz > 0 { return 0 }      // u 压在 v 上
        if dz == 0 { return 1 }     // 水平搭接
        return 2                    // u 悬挂在 v 下方
    }

    /// 该体素在水平 4 方向上是否至少有一个实体邻居（用于判定截面宽度）。
    private func hasHorizontalNeighbor(_ i: Int) -> Bool {
        let sxs = Int(grid.sx), sys = Int(grid.sy)
        let cx = i % sxs
        let row = (i / sxs) % sys
        if cx > 0 && grid.isSolid(i - 1) { return true }
        if cx < sxs - 1 && grid.isSolid(i + 1) { return true }
        if row > 0 && grid.isSolid(i - sxs) { return true }
        if row < sys - 1 && grid.isSolid(i + sxs) { return true }
        return false
    }

    /// 该体素在 y、z 方向上是否至少有一个实体邻居（用于判定水平连接沿 x 的截面宽度）。
    private func hasYZNeighbor(_ i: Int) -> Bool {
        let sxs = Int(grid.sx), sys = Int(grid.sy)
        let row = (i / sxs) % sys
        let zz = Int(grid.z(i))
        if row > 0 && grid.isSolid(i - sxs) { return true }
        if row < sys - 1 && grid.isSolid(i + sxs) { return true }
        if zz > 0 && grid.isSolid(i - sxs * sys) { return true }
        if zz < Int(grid.sz) - 1 && grid.isSolid(i + sxs * sys) { return true }
        return false
    }

    /// 该体素在 x、z 方向上是否至少有一个实体邻居（用于判定水平连接沿 y 的截面宽度）。
    private func hasXZNeighbor(_ i: Int) -> Bool {
        let sxs = Int(grid.sx), sys = Int(grid.sy)
        let cx = i % sxs
        let zz = Int(grid.z(i))
        if cx > 0 && grid.isSolid(i - 1) { return true }
        if cx < sxs - 1 && grid.isSolid(i + 1) { return true }
        if zz > 0 && grid.isSolid(i - sxs * sys) { return true }
        if zz < Int(grid.sz) - 1 && grid.isSolid(i + sxs * sys) { return true }
        return false
    }

    /// 细连接判定：连接两端在垂直于连接方向的截面上都是单体素宽 → 视为断裂。
    private func linkIsThickEnough(v: Int, u: Int) -> Bool {
        guard config.thinLinkBreaks else { return true }
        let dv = grid.z(u) - grid.z(v)
        if dv != 0 {
            return hasHorizontalNeighbor(u) && hasHorizontalNeighbor(v)
        }
        // 水平连接：判断轴向
        let sxs = Int(grid.sx)
        let dx = (u - v)
        if dx == 1 || dx == -1 {   // 沿 x
            return hasYZNeighbor(u) && hasYZNeighbor(v)
        } else {                   // 沿 y
            return hasXZNeighbor(u) && hasXZNeighbor(v)
        }
    }

    /// 悬挑上限（体素数）。
    @inline(__always) private func limit(of i: Int) -> Float32 {
        Float32(MaterialProps.of(grid.materialAt(i)).cantileverLimit)
    }

    /// 枚举 v 的所有可作为“支撑来源”的邻居 n（即 n 能把支撑传给 v）。
    private func forEachSupportSource(of v: Int, _ body: (Int) -> Void) {
        let sxs = Int(grid.sx), sys = Int(grid.sy)
        let cx = v % sxs
        let row = (v / sxs) % sys
        let zz = Int(grid.z(v))
        let cands: [Int] = [
            cx > 0 ? v - 1 : -1,
            cx < sxs - 1 ? v + 1 : -1,
            row > 0 ? v - sxs : -1,
            row < sys - 1 ? v + sxs : -1,
            zz > 0 ? v - sxs * sys : -1,
            zz < Int(grid.sz) - 1 ? v + sxs * sys : -1
        ]
        for n in cands where n >= 0 {
            if grid.isSolid(n) {
                body(n)
            } else if config.destroyedStillSupports && ghost[n] != 0 {
                body(n)   // 错误实现：已毁体素仍提供支撑
            }
        }
        if !config.sixNeighborOnly {
            // 错误实现：26 邻接，含斜角
            for dz in -1...1 { for dy in -1...1 { for dx in -1...1 {
                if dx == 0 && dy == 0 && dz == 0 { continue }
                let x = Int(cx) + dx, y = row + dy, z = zz + dz
                if x >= 0 && y >= 0 && z >= 0 && x < sxs && y < sys && z < Int(grid.sz) {
                    let n = grid.index(Int32(x), Int32(y), Int32(z))
                    if grid.isSolid(n) { body(n) }
                }
            }}}
        }
    }

    /// 朴素实现里“世界边界也算支撑”。
    private func isWorldBoundAnchor(_ i: Int) -> Bool {
        guard config.worldBoundsSupport else { return false }
        let sxs = Int(grid.sx), sys = Int(grid.sy)
        return i % sxs == 0 || i % sxs == sxs - 1
            || (i / sxs) % sys == 0 || (i / sxs) % sys == sys - 1
            || Int(grid.z(i)) == Int(grid.sz) - 1
    }

    // MARK: - 支撑求解

    /// 全量重建（场景生成后调用一次）。
    public func rebuild() {
        let n = grid.count
        for i in 0..<n {
            dist[i] = StructureSolver.inf
            parent[i] = -1
            queued[i] = 0
        }
        refillQueue.removeAll(keepingCapacity: true)
        refillHead = 0
        var seeds: [Int] = []
        let layer = Int(grid.sx) * Int(grid.sy)
        for i in 0..<layer where grid.isAnchor(i) {
            dist[i] = 0
            seeds.append(i)
        }
        if config.worldBoundsSupport {
            for i in 0..<n where grid.isSolid(i) && isWorldBoundAnchor(i) {
                if dist[i] > 0 { dist[i] = 0; seeds.append(i) }
            }
        }
        structureDirty = true
        labelCorrecting(seeds: seeds, budget: Int.max)
        for z in 1..<grid.sz { dirtyLayers.insert(z) }
        computeOverhangDirtyLayers()
    }

    /// 新增一批体素（碎块并回场景）。调用方已写入网格。
    @discardableResult
    public func insert(_ added: [Int]) -> [Int] {
        var seeds: [Int] = []
        var fresh: [Int] = []
        for v in added {
            dist[v] = StructureSolver.inf
            parent[v] = -1
            fresh.append(v)
            dirtyLayers.insert(grid.z(v))
        }
        for v in added {
            forEachSupportSource(of: v) { n in
                if dist[n] != StructureSolver.inf && queued[n] == 0 {
                    queued[n] = 1
                    seeds.append(n)
                }
            }
            if grid.isAnchor(v) { dist[v] = 0; queued[v] = 1; seeds.append(v) }
        }
        let budget = config.queueStarvable ? config.refillBudgetPerTick : Int.max
        labelCorrecting(seeds: seeds, budget: budget)
        structureDirty = true
        return fresh.filter { grid.isSolid($0) && dist[$0] == StructureSolver.inf }
    }

    /// 标记体素已被删除（调用方已从网格移除），执行增量失效 + 重算。
    /// 返回本次新出现、且重算后仍无支撑路径的体素索引。
    @discardableResult
    public func invalidate(_ removed: [Int]) -> [Int] {
        var invalidated: [Int] = []
        invalidated.reserveCapacity(removed.count * 4)

        var stack: [Int] = []
        stack.reserveCapacity(removed.count * 6)
        for r in removed {
            if dist[r] != StructureSolver.inf {
                dist[r] = StructureSolver.inf
                parent[r] = -1
            }
            if config.destroyedStillSupports { ghost[r] = 1 }
            forEachSupportSource(of: r) { n in stack.append(n) }
        }
        if !config.chainInvalidation || config.worldBoundsSupport || !config.sixNeighborOnly {
            // 朴素实现：只清直接邻居，不沿支撑树追踪后代
            for r in removed {
                forEachSupportSource(of: r) { n in
                    if dist[n] != StructureSolver.inf {
                        dist[n] = StructureSolver.inf
                        parent[n] = -1
                        invalidated.append(n)
                    }
                }
            }
        }

        // 沿 parent 链向外失效：只有 parent 失效的节点才需要重算。
        if config.chainInvalidation {
        while let v = stack.popLast() {
            if !grid.isSolid(v) { continue }
            if dist[v] == StructureSolver.inf { continue }
            let p = Int(parent[v])
            if p >= 0 && grid.isSolid(p) && dist[p] != StructureSolver.inf {
                // 破坏可能让原本够粗的连接变成单体素宽：必须重新判定
                if !linkIsThickEnough(v: p, u: v) {
                    dist[v] = StructureSolver.inf
                    parent[v] = -1
                    invalidated.append(v)
                    forEachSupportSource(of: v) { n in stack.append(n) }
                }
                continue
            }
            if p < 0 && grid.isAnchor(v) { continue }        // 地基锚定仍然有效
            if p < 0 && isWorldBoundAnchor(v) { continue }   // 朴素实现
            dist[v] = StructureSolver.inf
            parent[v] = -1
            invalidated.append(v)
            forEachSupportSource(of: v) { n in stack.append(n) }
        }
        }

        for r in removed { dirtyLayers.insert(grid.z(r)) }
        for v in invalidated { dirtyLayers.insert(grid.z(v)) }

        // 重新填充：种子 = 失效体素的仍有效邻居 + 地基
        var seeds: [Int] = []
        seeds.reserveCapacity(invalidated.count * 2 + 64)
        for v in invalidated {
            forEachSupportSource(of: v) { n in
                if dist[n] != StructureSolver.inf && queued[n] == 0 {
                    queued[n] = 1
                    seeds.append(n)
                }
            }
        }
        let layer = Int(grid.sx) * Int(grid.sy)
        for i in 0..<layer where grid.isAnchor(i) && queued[i] == 0 {
            queued[i] = 1
            seeds.append(i)
        }

        let budget = config.queueStarvable ? config.refillBudgetPerTick : Int.max
        labelCorrecting(seeds: seeds, budget: budget)

        // 仍是 inf 的失效体素 = 新分出的无支撑体素
        var unsupported: [Int] = []
        unsupported.reserveCapacity(invalidated.count)
        for v in invalidated where grid.isSolid(v) && dist[v] == StructureSolver.inf {
            unsupported.append(v)
        }
        structureDirty = true
        return unsupported
    }

    /// label-correcting：权重只有 0/1/2，用双端队列；预算耗尽时残留到下一次调用。
    private func labelCorrecting(seeds: [Int], budget: Int) {
        var front = refillQueue
        // 清理残留队列里已经排过的标记
        for i in refillHead..<front.count { queued[front[i]] = 0 }
        if refillHead < front.count { front.removeSubrange(refillHead..<front.count) }
        refillQueue.removeAll(keepingCapacity: true)
        refillHead = 0

        for s in seeds { front.append(s) }
        var head = 0
        var processed = 0

        while head < front.count {
            if processed >= budget {
                // 饿死模式：把剩余工作留到下一次
                refillQueue = Array(front[head...])
                refillHead = 0
                for i in 0..<refillQueue.count { queued[refillQueue[i]] = 1 }
                return
            }
            let v = front[head]
            head += 1
            queued[v] = 0
            processed += 1
            guard grid.isSolid(v) || (config.destroyedStillSupports && ghost[v] != 0) else { continue }
            let dv = dist[v]
            if dv == StructureSolver.inf { continue }

            // 把支撑从 v 传给它的邻居 u
            let sxs = Int(grid.sx), sys = Int(grid.sy)
            let cx = v % sxs
            let row = (v / sxs) % sys
            let zz = Int(grid.z(v))
            var targets = scratchTargets
            targets.removeAll(keepingCapacity: true)
            if cx > 0 { targets.append(v - 1) }
            if cx < sxs - 1 { targets.append(v + 1) }
            if row > 0 { targets.append(v - sxs) }
            if row < sys - 1 { targets.append(v + sxs) }
            if zz > 0 { targets.append(v - sxs * sys) }
            if zz < Int(grid.sz) - 1 { targets.append(v + sxs * sys) }
            if !config.sixNeighborOnly {
                for dz in -1...1 { for dy in -1...1 { for dx in -1...1 {
                    if dx == 0 && dy == 0 && dz == 0 { continue }
                    let x = cx + dx, y = row + dy, z = zz + dz
                    if x >= 0 && y >= 0 && z >= 0 && x < sxs && y < sys && z < Int(grid.sz) {
                        targets.append(grid.index(Int32(x), Int32(y), Int32(z)))
                    }
                }}}
            }

            for u in targets {
                if !grid.isSolid(u) { continue }
                if !linkIsThickEnough(v: v, u: u) { continue }
                let nd = dv + transferCost(from: v, to: u)
                // 支撑路径长度只做安全上限；真正的悬挑判定在 findOverloaded 里用双向支撑 DP
                if nd > 512 { continue }
                if nd < dist[u] {
                    dist[u] = nd
                    parent[u] = Int32(v)
                    if queued[u] == 0 {
                        queued[u] = 1
                        if nd == dv {           // 权重 0 → 放队首
                            front.insert(u, at: head)
                        } else {
                            front.append(u)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 悬挑

    /// 逐层 DP 求每个体素的单侧悬挑长度：双向都有支撑（跨度）为 0；只有一侧有支撑则为悬挑长度。
    private func computeOverhangDirtyLayers() {
        guard !dirtyLayers.isEmpty else { return }
        let layers = dirtyLayers
        dirtyLayers.removeAll(keepingCapacity: true)
        let sxs = Int(grid.sx), sys = Int(grid.sy), szs = Int(grid.sz)
        let layer = sxs * sys
        let open: Int16 = 32000
        for zI in layers {
            let z = Int(zI)
            if z <= 0 || z >= szs { continue }
            let base = z * layer
            var any = false
            for i in base..<(base + layer) where grid.isSolid(i) { any = true; break }
            if !any {
                for i in base..<(base + layer) { overhangX[i] = 0; overhangY[i] = 0 }
                continue
            }

            // x 方向：正向（+x 侧有支撑）与反向
            for y in 0..<sys {
                let rowBase = base + y * sxs
                var run: Int16 = open
                for x in stride(from: sxs - 1, through: 0, by: -1) {
                    let i = rowBase + x
                    if !grid.isSolid(i) { run = open; runA[i] = open; continue }
                    if grid.isSolid(i - layer) { run = 0 }
                    else if x < sxs - 1 && grid.isSolid(i + 1) && run < open { run += 1 }
                    else { run = open }
                    runA[i] = run
                }
                run = open
                for x in 0..<sxs {
                    let i = rowBase + x
                    if !grid.isSolid(i) { run = open; runB[i] = open; continue }
                    if grid.isSolid(i - layer) { run = 0 }
                    else if x > 0 && grid.isSolid(i - 1) && run < open { run += 1 }
                    else { run = open }
                    runB[i] = run
                }
                for x in 0..<sxs {
                    let i = rowBase + x
                    guard grid.isSolid(i) else { continue }
                    let a = runA[i], b = runB[i]
                    // -1 = 双向支撑（跨度），>=0 = 单侧悬挑长度，open = 该轴无支撑
                    overhangX[i] = (a < open && b < open) ? -1 : (a < open ? a : (b < open ? b : open))
                }
            }
            // y 方向
            for x in 0..<sxs {
                var run: Int16 = open
                for y in stride(from: sys - 1, through: 0, by: -1) {
                    let i = base + y * sxs + x
                    if !grid.isSolid(i) { run = open; runA[i] = open; continue }
                    if grid.isSolid(i - layer) { run = 0 }
                    else if y < sys - 1 && grid.isSolid(i + sxs) && run < open { run += 1 }
                    else { run = open }
                    runA[i] = run
                }
                run = open
                for y in 0..<sys {
                    let i = base + y * sxs + x
                    if !grid.isSolid(i) { run = open; runB[i] = open; continue }
                    if grid.isSolid(i - layer) { run = 0 }
                    else if y > 0 && grid.isSolid(i - sxs) && run < open { run += 1 }
                    else { run = open }
                    runB[i] = run
                }
                for y in 0..<sys {
                    let i = base + y * sxs + x
                    guard grid.isSolid(i) else { continue }
                    let a = runA[i], b = runB[i]
                    overhangY[i] = (a < open && b < open) ? -1 : (a < open ? a : (b < open ? b : open))
                }
            }
            // 合并：任一轴双向支撑（跨度）→ 悬挑 0；否则取到最近支撑的距离
            for i in base..<(base + layer) {
                guard grid.isSolid(i) else { overhangX[i] = 0; continue }
                let ox = overhangX[i], oy = overhangY[i]
                if ox < 0 || oy < 0 { overhangX[i] = 0 }
                else { overhangX[i] = min(ox, oy) }
            }
        }
    }

    /// 悬挑长度：任一轴双向支撑（跨度）为 0；否则为到最近支撑的距离；open 表示完全没有支撑。
    @inline(__always) public func overhang(_ i: Int) -> Int16 { overhangX[i] }

    /// 悬挑是否超限。
    public func isOverhangExceeded(_ i: Int) -> Bool {
        guard config.cantileverLimitEnabled else { return false }
        let o = overhang(i)
        return o >= 32000 || Int32(o) > MaterialProps.of(grid.materialAt(i)).cantileverLimit
    }

    // MARK: - 荷载

    private func refreshStructureVoxels() {
        guard structureDirty else { return }
        structureVoxels.removeAll(keepingCapacity: true)
        let n = grid.count
        for i in 0..<n {
            if grid.isSolid(i) && !grid.isAnchor(i) { structureVoxels.append(i) }
        }
        structureDirty = false
    }

    /// 荷载传递顺序：dist 降序；同 dist 内 z 降序（同 dist 的传递只可能是竖直的，子节点在上）。
    private func orderedForLoad() -> [Int] {
        var byDist = [[Int]](repeating: [], count: 514)
        for v in structureVoxels where dist[v] != StructureSolver.inf {
            let d = Int(dist[v])
            if d >= 0 && d < 514 { byDist[d].append(v) }
        }
        let szs = Int(grid.sz)
        var out: [Int] = []
        out.reserveCapacity(structureVoxels.count)
        var byZ = [[Int]](repeating: [], count: szs)
        for d in stride(from: 513, through: 0, by: -1) {
            let bucket = byDist[d]
            if bucket.isEmpty { continue }
            for z in 0..<szs { byZ[z].removeAll(keepingCapacity: true) }
            for v in bucket { byZ[Int(grid.z(v))].append(v) }
            for z in stride(from: szs - 1, through: 0, by: -1) {
                out.append(contentsOf: byZ[z])
            }
        }
        return out
    }

    /// 荷载扩散：同一层内相邻且有支撑的体素之间传递剪力，避免荷载树把整片楼板的重量
    /// 全部灌进柱顶的单个体素。
    private func spreadLoads() {
        let iterations = 4
        let sxs = Int(grid.sx), sys = Int(grid.sy)
        for _ in 0..<iterations {
            var newV = loadV
            var newL = loadL
            for v in structureVoxels where dist[v] != StructureSolver.inf {
                let cx = v % sxs
                let row = (v / sxs) % sys
                var sumV = loadV[v], sumL = loadL[v]
                var n: Float = 1
                if cx > 0 { let u = v - 1; if grid.isSolid(u) && dist[u] != StructureSolver.inf { sumV += loadV[u]; sumL += loadL[u]; n += 1 } }
                if cx < sxs - 1 { let u = v + 1; if grid.isSolid(u) && dist[u] != StructureSolver.inf { sumV += loadV[u]; sumL += loadL[u]; n += 1 } }
                if row > 0 { let u = v - sxs; if grid.isSolid(u) && dist[u] != StructureSolver.inf { sumV += loadV[u]; sumL += loadL[u]; n += 1 } }
                if row < sys - 1 { let u = v + sxs; if grid.isSolid(u) && dist[u] != StructureSolver.inf { sumV += loadV[u]; sumL += loadL[u]; n += 1 } }
                newV[v] = sumV / n
                newL[v] = sumL / n
            }
            for v in structureVoxels { loadV[v] = newV[v]; loadL[v] = newL[v] }
        }
    }

    /// 荷载分析：自上而下沿支撑树传递，超载或悬挑超限的体素判为断裂。返回应断裂的体素索引。
    public func findOverloaded() -> [Int] {
        computeOverhangDirtyLayers()
        refreshStructureVoxels()

        let list = orderedForLoad()
        for v in list { loadV[v] = 0; loadL[v] = 0 }

        for v in list {
            // v 的所有子节点（dist 更大，或同 dist 但更高）已经在前面处理完
            let total = MaterialProps.of(grid.materialAt(v)).massPerVoxel * gravity + loadV[v] + loadL[v]
            let p = Int(parent[v])
            guard p >= 0, grid.isSolid(p) else { continue }
            if transferCost(from: p, to: v) == 0 {
                loadV[p] += total
            } else {
                loadL[p] += total
            }
        }

        spreadLoads()
        var broken: [Int] = []
        for v in list {
            let props = MaterialProps.of(grid.materialAt(v))
            if isOverhangExceeded(v) { broken.append(v); continue }
            if loadV[v] > props.compressive { broken.append(v); continue }
            // 悬挑越深，水平/悬挂承载越低
            let lim = Float32(props.cantileverLimit)
            let scale = max(0.05, 1.0 - Float32(overhang(v)) / lim)
            if loadL[v] > props.compressive * props.bendFactor * scale { broken.append(v); continue }
        }
        return broken
    }

    /// 当前是否有残留的重算工作（饿死模式下用来观察）。
    public var hasPendingWork: Bool { refillHead < refillQueue.count }

    /// 校准用：最大承重利用率（荷载 / 承载上限）。
    public func maxUtilization() -> (vertical: Float, lateral: Float) {
        computeOverhangDirtyLayers()
        refreshStructureVoxels()
        let list = orderedForLoad()
        for v in list { loadV[v] = 0; loadL[v] = 0 }
        for v in list {
            let total = MaterialProps.of(grid.materialAt(v)).massPerVoxel * gravity + loadV[v] + loadL[v]
            let p = Int(parent[v])
            guard p >= 0, grid.isSolid(p) else { continue }
            if transferCost(from: p, to: v) == 0 {
                loadV[p] += total
            } else {
                loadL[p] += total
            }
        }
        spreadLoads()
        var mv: Float = 0, ml: Float = 0
        var top: [(Float, Int)] = []
        for v in list {
            let props = MaterialProps.of(grid.materialAt(v))
            top.append((loadV[v] / props.compressive, v))
        }
        top.sort { $0.0 > $1.0 }
        for (u, v) in top.prefix(8) {
            let props = MaterialProps.of(grid.materialAt(v))
            print("   竖向利用率 \(String(format: "%.2f", u))  体素(\(grid.x(v)),\(grid.y(v)),\(grid.z(v))) \(props.name) 荷载\(String(format: "%.0f", loadV[v]))N 上限\(String(format: "%.0f", props.compressive))N")
        }
        for v in list {
            let props = MaterialProps.of(grid.materialAt(v))
            mv = max(mv, loadV[v] / props.compressive)
            let lim = Float32(props.cantileverLimit)
            let scale = max(0.05, 1.0 - Float32(overhang(v)) / lim)
            ml = max(ml, loadL[v] / (props.compressive * props.bendFactor * scale))
        }
        return (mv, ml)
    }

    /// 统计无支撑的体素数（调试视图 / 报告用）。
    public func countUnsupported() -> Int {
        var c = 0
        for i in 0..<grid.count where grid.isSolid(i) && dist[i] == StructureSolver.inf { c += 1 }
        return c
    }
}
