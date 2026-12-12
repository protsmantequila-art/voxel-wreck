import Foundation

/// 刚体（碎块 / 布娃娃）。碰撞形状是体素精确的复合盒体，质心为真实质心。
public final class RigidBody {
    public let id: Int
    public let fragment: Fragment
    public var position: Vec3           // 质心世界坐标
    public var orientation: Quat
    public var linearVelocity = Vec3.zero
    public var angularVelocity = Vec3.zero
    public var isSleeping = false
    public var isRagdoll = false        // 人物布娃娃（看门狗同样监管）
    public var settleTime: Float = 0    // 连续低速时间
    public var floatingTime: Float = 0  // 静止但无有效支撑的累计时间（看门狗）
    public var asleepTime: Float = 0
    public var supportedByStatic = false
    public var supportedTransitively = false   // 传递支撑：自身有静态支撑，或压在有支撑的刚体上
    public var touchingDynamic = false
    public var peakImpulse: Float = 0
    public var age: Float = 0
    public var invInertiaLocal: Mat3
    public var rot = Mat3.identity
    public var aabbMin = Vec3.zero
    public var aabbMax = Vec3.zero
    public var invMass: Float
    /// 表面体素（局部坐标），创建时算一次，碰撞检测每帧复用。
    public var surfaceVoxels: [(Int, Int, Int)] = []
    /// 撞击分裂冷却，避免同一碎块每帧都碎。
    public var splitCooldown: Float = 0
    /// 悬停代数：反复并回场景又失稳的碎块，代数 ≥ 3 时直接转粒子。
    public var generation = 0
    /// 创建时的位置（数值异常时复位到这里）。
    public var homePosition: Vec3
    public private(set) var nanResets = 0

    public init(id: Int, fragment: Fragment, position: Vec3? = nil, orientation: Quat = Quat()) {
        self.id = id
        self.fragment = fragment
        self.position = position ?? fragment.centerOfMass
        self.orientation = orientation
        self.homePosition = position ?? fragment.centerOfMass
        self.invMass = 1.0 / max(fragment.mass, 1e-6)
        self.invInertiaLocal = fragment.inertiaLocal.inverted
        self.surfaceVoxels = RigidBody.computeSurface(fragment)
        updateDerived()
    }

    private static func computeSurface(_ f: Fragment) -> [(Int, Int, Int)] {
        var out: [(Int, Int, Int)] = []
        for z in 0..<f.lz { for y in 0..<f.ly { for x in 0..<f.lx {
            guard f.isSolidLocal(x, y, z) else { continue }
            if f.isSolidLocal(x - 1, y, z) && f.isSolidLocal(x + 1, y, z) &&
               f.isSolidLocal(x, y - 1, z) && f.isSolidLocal(x, y + 1, z) &&
               f.isSolidLocal(x, y, z - 1) && f.isSolidLocal(x, y, z + 1) { continue }
            out.append((x, y, z))
        }}}
        return out
    }

    public func updateDerived() {
        if !position.x.isFinite || !position.y.isFinite || !position.z.isFinite {
            position = homePosition
            nanResets += 1
            linearVelocity = Vec3.zero
            angularVelocity = Vec3.zero
            orientation = Quat()
        }
        if !orientation.w.isFinite { orientation = Quat() }
        orientation = orientation.normalized
        if !linearVelocity.x.isFinite || !linearVelocity.y.isFinite || !linearVelocity.z.isFinite {
            linearVelocity = Vec3.zero
        }
        if !angularVelocity.x.isFinite || !angularVelocity.y.isFinite || !angularVelocity.z.isFinite {
            angularVelocity = Vec3.zero
        }
        rot = Mat3.fromQuat(orientation)
        var mn = Vec3(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
        var mx = Vec3(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
        for b in fragment.boxes {
            for cx in [b.x0, b.x1] { for cy in [b.y0, b.y1] { for cz in [b.z0, b.z1] {
                let local = (Vec3(Float(cx), Float(cy), Float(cz)) - fragment.localCOM) * voxelSize
                let w = position + rot.mul(local)
                mn = Vec3(min(mn.x, w.x), min(mn.y, w.y), min(mn.z, w.z))
                mx = Vec3(max(mx.x, w.x), max(mx.y, w.y), max(mx.z, w.z))
            }}}
        }
        aabbMin = mn
        aabbMax = mx
    }

    public var invInertiaWorld: Mat3 {
        rot * invInertiaLocal * rot.transposed
    }

    /// 局部体素坐标（体素单位）→ 世界坐标。
    @inline(__always) public func worldPoint(localVoxelX x: Int, _ y: Int, _ z: Int) -> Vec3 {
        position + rot.mul(fragment.offsetFromCOM(x, y, z))
    }

    /// 世界坐标 → 局部体素坐标（浮点，体素单位）。
    @inline(__always) public func toLocalVoxel(_ p: Vec3) -> Vec3 {
        rot.transposed.mul(p - position) / voxelSize + fragment.localCOM
    }

    public func applyImpulse(_ impulse: Vec3, at point: Vec3) {
        linearVelocity = linearVelocity + impulse * invMass
        let r = point - position
        angularVelocity = angularVelocity + invInertiaWorld.mul(r.cross(impulse))
    }

    public var speed: Float { linearVelocity.length }
    public var angularSpeed: Float { angularVelocity.length }
}

public struct Contact {
    public var a: Int          // 刚体索引（-1 = 静态场景）
    public var b: Int          // 刚体索引（-1 = 静态场景）
    public var point: Vec3
    public var normal: Vec3    // 由 B 指向 A
    public var penetration: Float
    public var normalImpulse: Float = 0
    public var tangentImpulse1: Float = 0
    public var tangentImpulse2: Float = 0
}

/// 刚体世界：碰撞生成 + 顺序冲量求解 + 积分。
public final class BodyWorld {
    public let grid: VoxelGrid
    public var bodies: [RigidBody] = []
    public var contacts: [Contact] = []
    public var groundTop: Float { voxelSize }      // 地基层顶面高度
    public var maxContactsPerBody = 24
    public var maxStaticCellsScanned = 8000
    public var iterations = 6
    public var friction: Float = 0.7
    public var restitution: Float = 0.0
    public var linearDamping: Float = 0.04
    public var angularDamping: Float = 0.25
    public var maxSpeed: Float = 60.0

    public init(grid: VoxelGrid) { self.grid = grid }

    // MARK: - 碰撞生成

    /// 生成所有接触。staticSupport[i] 表示刚体 i 是否有静态/地面支撑。
    public func generateContacts() {
        contacts.removeAll(keepingCapacity: true)
        for b in bodies {
            // 休眠刚体的支撑标记保持不变（支撑被移除时由 wakeBodiesNear 唤醒）
            if !b.isSleeping {
                b.supportedByStatic = false
                b.touchingDynamic = false
            }
            b.peakImpulse = 0
        }
        for i in bodies.indices where !bodies[i].isSleeping {
            generateStaticContacts(bodyIndex: i)
        }
        for i in bodies.indices where !bodies[i].isSleeping {
            for j in (i + 1)..<bodies.count {
                if bodies[i].isSleeping && bodies[j].isSleeping { continue }
                if !aabbOverlap(bodies[i], bodies[j]) { continue }
                generatePairContacts(i, j)
            }
        }
    }

    private func aabbOverlap(_ a: RigidBody, _ b: RigidBody) -> Bool {
        a.aabbMin.x <= b.aabbMax.x && a.aabbMax.x >= b.aabbMin.x &&
        a.aabbMin.y <= b.aabbMax.y && a.aabbMax.y >= b.aabbMin.y &&
        a.aabbMin.z <= b.aabbMax.z && a.aabbMax.z >= b.aabbMin.z
    }

    /// 刚体 vs 地面 / 静态体素。
    private func generateStaticContacts(bodyIndex i: Int) {
        let body = bodies[i]
        var found: [Contact] = []

        // 1) 盒体角点 vs 地面半空间与地面层体素（盒体是凸的，角点给出最深穿透）
        for b in body.fragment.boxes {
            for cx in [b.x0, b.x1] { for cy in [b.y0, b.y1] { for cz in [b.z0, b.z1] {
                let local = (Vec3(Float(cx), Float(cy), Float(cz)) - body.fragment.localCOM) * voxelSize
                let w = body.position + body.rot.mul(local)
                if w.z < groundTop {
                    let gx = Int32(floor(w.x / voxelSize))
                    let gy = Int32(floor(w.y / voxelSize))
                    let gz = Int32(floor(w.z / voxelSize))
                    let solid: Bool
                    if gz < 0 { solid = true }
                    else if grid.inBounds(gx, gy, gz) { solid = grid.material(gx, gy, gz) != .air }
                    else { solid = gz < 0 }
                    if solid {
                        let pen = groundTop - w.z
                        found.append(Contact(a: i, b: -1, point: w, normal: Vec3(0, 0, 1), penetration: pen))
                    }
                }
            }}}
        }

        // 1b) 刚体表面体素正向检测：体素中心落在静态实体体素内 → 压在静态结构上（承重接触）
        let surface = body.surfaceVoxels
        if !surface.isEmpty {
            let limit = min(2000, max(64, body.fragment.voxelCount / 16))
            let step = max(1, surface.count / limit)
            for k in stride(from: 0, to: surface.count, by: step) {
                let sv = surface[k]
                let w = body.worldPoint(localVoxelX: sv.0, sv.1, sv.2)
                let gx = Int32(floor(w.x / voxelSize)), gy = Int32(floor(w.y / voxelSize)), gz = Int32(floor(w.z / voxelSize))
                guard grid.inBounds(gx, gy, gz) else { continue }
                if grid.material(gx, gy, gz) == .air { continue }
                // 出口面：只考虑邻居为空的那些方向
                let fx = w.x / voxelSize - Float(gx), fy = w.y / voxelSize - Float(gy), fz = w.z / voxelSize - Float(gz)
                var best = Float.greatestFiniteMagnitude
                var n = Vec3(0, 0, 1)
                if gx > 0 && grid.material(gx - 1, gy, gz) == .air && fx < best { best = fx; n = Vec3(-1, 0, 0) }
                if gx < grid.sx - 1 && grid.material(gx + 1, gy, gz) == .air && 1 - fx < best { best = 1 - fx; n = Vec3(1, 0, 0) }
                if gy > 0 && grid.material(gx, gy - 1, gz) == .air && fy < best { best = fy; n = Vec3(0, -1, 0) }
                if gy < grid.sy - 1 && grid.material(gx, gy + 1, gz) == .air && 1 - fy < best { best = 1 - fy; n = Vec3(0, 1, 0) }
                if gz > 0 && grid.material(gx, gy, gz - 1) == .air && fz < best { best = fz; n = Vec3(0, 0, -1) }
                if gz < grid.sz - 1 && grid.material(gx, gy, gz + 1) == .air && 1 - fz < best { best = 1 - fz; n = Vec3(0, 0, 1) }
                if best == Float.greatestFiniteMagnitude {
                    // 六面都被堵死：优先向上推出
                    best = 1 - fz
                    n = Vec3(0, 0, 1)
                }
                found.append(Contact(a: i, b: -1, point: w, normal: n, penetration: min(best * voxelSize, voxelSize)))
            }
        }

        // 2) 静态体素反向检测：扫描 AABB 内的静态实体体素，变换到刚体局部体素空间
        let mn = body.aabbMin, mx = body.aabbMax
        let x0 = max(Int32(floor(mn.x / voxelSize)), 0), x1 = min(Int32(ceil(mx.x / voxelSize)), grid.sx - 1)
        let y0 = max(Int32(floor(mn.y / voxelSize)), 0), y1 = min(Int32(ceil(mx.y / voxelSize)), grid.sy - 1)
        let z0 = max(Int32(floor(mn.z / voxelSize)), 0), z1 = min(Int32(ceil(mx.z / voxelSize)), grid.sz - 1)
        if x0 <= x1 && y0 <= y1 && z0 <= z1 {
            let cells = Int(x1 - x0 + 1) * Int(y1 - y0 + 1) * Int(z1 - z0 + 1)
            let stride = max(1, cells / maxStaticCellsScanned)
            var counter = 0
            var z = z0
            while z <= z1 {
                var y = y0
                while y <= y1 {
                    var x = x0
                    while x <= x1 {
                        counter += 1
                        if counter % stride == 0 || stride == 1 {
                            if grid.material(x, y, z) != .air {
                                let world = Vec3(Float(x) + 0.5, Float(y) + 0.5, Float(z) + 0.5) * voxelSize
                                if let c = contactAgainstBody(body, index: i, worldPoint: world, otherIsStatic: true, otherIndex: -1) {
                                    found.append(c)
                                }
                            }
                        }
                        x += 1
                    }
                    y += 1
                }
                z += 1
            }
        }

        // 取穿透最深的若干个
        if found.count > maxContactsPerBody {
            found.sort { $0.penetration > $1.penetration }
            found = Array(found.prefix(maxContactsPerBody))
        }
        for c in found {
            if c.normal.z > 0.5 { body.supportedByStatic = true }
            contacts.append(c)
        }
    }

    /// 判断世界点是否落在刚体的实体体素内；若是，返回接触（法线取最近出口面）。
    private func contactAgainstBody(_ body: RigidBody, index: Int, worldPoint: Vec3,
                                    otherIsStatic: Bool, otherIndex: Int) -> Contact? {
        let lv = body.toLocalVoxel(worldPoint)
        let ix = Int(floor(lv.x)), iy = Int(floor(lv.y)), iz = Int(floor(lv.z))
        guard body.fragment.isSolidLocal(ix, iy, iz) else { return nil }
        let fx = lv.x - Float(ix), fy = lv.y - Float(iy), fz = lv.z - Float(iz)
        var best = Float.greatestFiniteMagnitude
        var n = Vec3(0, 0, 1)
        if fx < best { best = fx; n = Vec3(-1, 0, 0) }
        if 1 - fx < best { best = 1 - fx; n = Vec3(1, 0, 0) }
        if fy < best { best = fy; n = Vec3(0, -1, 0) }
        if 1 - fy < best { best = 1 - fy; n = Vec3(0, 1, 0) }
        if fz < best { best = fz; n = Vec3(0, 0, -1) }
        if 1 - fz < best { best = 1 - fz; n = Vec3(0, 0, 1) }
        // 出口面法线（局部）→ 世界
        let worldNormal = body.rot.mul(n)
        // 穿透深度 = 采样点到最近出口面的距离（不再额外加半个体素，否则会持续把刚体往外推）
        let pen = min(best * voxelSize, voxelSize)
        if otherIsStatic {
            // 静态体素在刚体内部 → 推刚体沿 worldNormal 出去
            return Contact(a: index, b: -1, point: worldPoint, normal: worldNormal, penetration: pen)
        } else {
            // 对方刚体（otherIndex）的体素落在本刚体内部 → 把本刚体沿 worldNormal 推出去
            return Contact(a: index, b: otherIndex, point: worldPoint, normal: worldNormal, penetration: pen)
        }
    }

    /// 刚体 i 与刚体 j：把 i 的表面体素采样点投到 j 的局部体素空间（反向同理）。
    private func generatePairContacts(_ i: Int, _ j: Int) {
        let bi = bodies[i], bj = bodies[j]
        let samplesI = surfaceSamples(bi)
        let samplesJ = surfaceSamples(bj)
        var count = 0
        var pairCount = 0
        for s in samplesI {
            if let c = contactAgainstBody(bj, index: j, worldPoint: s, otherIsStatic: false, otherIndex: i) {
                // c 中 a = j（被侵入方），b = i；法线把 j 推出去
                contacts.append(Contact(a: j, b: i, point: c.point, normal: c.normal, penetration: c.penetration))
                count += 1
                pairCount += 1
                if count >= 16 { break }
            }
        }
        count = 0
        for s in samplesJ {
            if let c = contactAgainstBody(bi, index: i, worldPoint: s, otherIsStatic: false, otherIndex: j) {
                contacts.append(Contact(a: i, b: j, point: c.point, normal: c.normal, penetration: c.penetration))
                count += 1
                pairCount += 1
                if count >= 16 { break }
            }
        }
        if pairCount > 0 {
            bi.touchingDynamic = true
            bj.touchingDynamic = true
        }
    }

    /// 表面体素采样（带上限，使用创建时缓存的表面列表）。
    private func surfaceSamples(_ body: RigidBody) -> [Vec3] {
        let surface = body.surfaceVoxels
        guard !surface.isEmpty else { return [] }
        // 大碎块采样更多点，避免接触过稀导致悬空
        let limit = min(400, max(48, body.fragment.voxelCount / 64))
        let step = max(1, surface.count / limit)
        var out: [Vec3] = []
        for k in stride(from: 0, to: surface.count, by: step) {
            let s = surface[k]
            out.append(body.worldPoint(localVoxelX: s.0, s.1, s.2))
        }
        return out
    }

    /// 传递支撑：压在有支撑的刚体上算有支撑；只压着同样无支撑的刚体（搭拱架桥）不算。
    public func propagateSupport() {
        let n = bodies.count
        var supported = [Bool](repeating: false, count: n)
        for i in 0..<n { supported[i] = bodies[i].supportedByStatic }
        for _ in 0..<4 {
            var changed = false
            for i in 0..<n where !supported[i] && bodies[i].touchingDynamic {
                for j in 0..<n where supported[j] && j != i {
                    if aabbOverlap(bodies[i], bodies[j]) { supported[i] = true; changed = true; break }
                }
            }
            if !changed { break }
        }
        for i in 0..<n { bodies[i].supportedTransitively = supported[i] }
    }

    // MARK: - 求解

    public func solve(dt: Float) {
        guard dt > 0 else { return }
        let inv = 1.0 / dt
        for c in contacts.indices {
            contacts[c].normalImpulse = 0
            contacts[c].tangentImpulse1 = 0
            contacts[c].tangentImpulse2 = 0
        }
        for _ in 0..<iterations {
            for ci in contacts.indices {
                var c = contacts[ci]
                let a = c.a >= 0 ? bodies[c.a] : nil
                let b = c.b >= 0 ? bodies[c.b] : nil
                let n = c.normal
                let ra = a != nil ? c.point - a!.position : Vec3.zero
                let rb = b != nil ? c.point - b!.position : Vec3.zero
                let va = a != nil ? a!.linearVelocity + a!.angularVelocity.cross(ra) : Vec3.zero
                let vb = b != nil ? b!.linearVelocity + b!.angularVelocity.cross(rb) : Vec3.zero
                let vrel = va - vb
                let vn = vrel.dot(n)
                var effMass: Float = 0
                if let a = a, !a.isSleeping {
                    effMass += a.invMass
                    effMass += n.dot(a.invInertiaWorld.mul(ra.cross(n)).cross(ra))
                }
                if let b = b, !b.isSleeping {
                    effMass += b.invMass
                    effMass += n.dot(b.invInertiaWorld.mul(rb.cross(n)).cross(rb))
                }
                guard effMass > 1e-9 else { continue }
                let slop: Float = 0.005
                // 位置修正速度上限 0.3 m/s，避免深度穿透时修正速度抵消重力造成“悬停”
                let bias = min(0.08 * max(0, c.penetration - slop) * inv, 0.3)
                // vn < 0 表示 A 朝 B 靠近；法线由 B 指向 A，所以 A 获得 +λn，B 获得 -λn
                var lambda = (-vn + bias) / effMass
                lambda = min(max(lambda, -1.0e5), 1.0e5)
                let old = c.normalImpulse
                c.normalImpulse = max(old + lambda, 0)
                lambda = c.normalImpulse - old
                let impulse = n * lambda
                if let a = a, !a.isSleeping { a.applyImpulse(impulse, at: c.point) }
                if let b = b, !b.isSleeping { b.applyImpulse(-impulse, at: c.point) }
                if let a = a, !a.isSleeping { a.peakImpulse = max(a.peakImpulse, lambda) }
                if let b = b, !b.isSleeping { b.peakImpulse = max(b.peakImpulse, lambda) }

                // 摩擦
                let t1 = tangent(n)
                let t2 = n.cross(t1)
                for (t, keyPath) in [(t1, 0), (t2, 1)] {
                    let va2 = a != nil ? a!.linearVelocity + a!.angularVelocity.cross(ra) : Vec3.zero
                    let vb2 = b != nil ? b!.linearVelocity + b!.angularVelocity.cross(rb) : Vec3.zero
                    let vt = (va2 - vb2).dot(t)
                    var em: Float = 0
                    if let a = a, !a.isSleeping { em += a.invMass + t.dot(a.invInertiaWorld.mul(ra.cross(t)).cross(ra)) }
                    if let b = b, !b.isSleeping { em += b.invMass + t.dot(b.invInertiaWorld.mul(rb.cross(t)).cross(rb)) }
                    guard em > 1e-9 else { continue }
                    var jt = -vt / em
                    jt = min(max(jt, -1.0e5), 1.0e5)
                    let maxF = friction * c.normalImpulse
                    let prev = keyPath == 0 ? c.tangentImpulse1 : c.tangentImpulse2
                    let new = max(-maxF, min(maxF, prev + jt))
                    jt = new - prev
                    if keyPath == 0 { c.tangentImpulse1 = new } else { c.tangentImpulse2 = new }
                    let fi = t * jt
                    if let a = a, !a.isSleeping { a.applyImpulse(fi, at: c.point) }
                    if let b = b, !b.isSleeping { b.applyImpulse(-fi, at: c.point) }
                }
                contacts[ci] = c
            }
        }
    }

    private func tangent(_ n: Vec3) -> Vec3 {
        let a = abs(n.x) < 0.9 ? Vec3(1, 0, 0) : Vec3(0, 1, 0)
        return n.cross(a).normalized
    }

    // MARK: - 积分

    public func integrate(dt: Float) {
        for b in bodies where !b.isSleeping {
            b.age += dt
            b.linearVelocity = b.linearVelocity + Vec3(0, 0, -gravity) * dt
            // 有接触时加强阻尼，帮助堆叠收敛
            let inContact = b.supportedByStatic || b.touchingDynamic
            let ld = inContact ? linearDamping * 4 : linearDamping
            let ad = inContact ? angularDamping * 2 : angularDamping
            b.linearVelocity = b.linearVelocity * (1 - ld)
            b.angularVelocity = b.angularVelocity * (1 - ad)
            let sp = b.linearVelocity.length
            if sp > maxSpeed { b.linearVelocity = b.linearVelocity * (maxSpeed / sp) }
            let asp = b.angularVelocity.length
            if asp > 6 { b.angularVelocity = b.angularVelocity * (6 / asp) }
            b.position = b.position + b.linearVelocity * dt
            b.orientation = Quat.integrate(b.orientation, omega: b.angularVelocity, dt: dt)
            b.updateDerived()
        }
    }
}
