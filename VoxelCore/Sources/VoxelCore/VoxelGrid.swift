import Foundation

/// 稠密体素网格。x/y 为水平方向，z 为高度。
/// 只有 z == 0 且材质为 .ground 的体素提供锚定；世界边界（侧面、顶面、底面之外）一律不提供支撑。
public final class VoxelGrid {
    public let sx: Int32
    public let sy: Int32
    public let sz: Int32
    public private(set) var count: Int

    private var mat: [UInt8]
    private var solidCount: Int

    public init(sx: Int32, sy: Int32, sz: Int32) {
        self.sx = sx; self.sy = sy; self.sz = sz
        self.count = Int(sx) * Int(sy) * Int(sz)
        self.mat = [UInt8](repeating: 0, count: self.count)
        self.solidCount = 0
    }

    @inline(__always) public func index(_ x: Int32, _ y: Int32, _ z: Int32) -> Int {
        Int(x) + Int(sx) * (Int(y) + Int(sy) * Int(z))
    }
    @inline(__always) public func inBounds(_ x: Int32, _ y: Int32, _ z: Int32) -> Bool {
        x >= 0 && y >= 0 && z >= 0 && x < sx && y < sy && z < sz
    }
    @inline(__always) public func materialAt(_ i: Int) -> Material {
        Material(rawValue: mat[i]) ?? .air
    }
    @inline(__always) public func material(_ x: Int32, _ y: Int32, _ z: Int32) -> Material {
        guard inBounds(x, y, z) else { return .air }
        return materialAt(index(x, y, z))
    }
    @inline(__always) public func isSolid(_ i: Int) -> Bool { mat[i] != 0 }

    @discardableResult
    public func set(_ x: Int32, _ y: Int32, _ z: Int32, _ m: Material) -> Bool {
        guard inBounds(x, y, z) else { return false }
        let i = index(x, y, z)
        let old = mat[i]
        guard old != m.rawValue else { return false }
        if old == 0 && m != .air { solidCount += 1 }
        if old != 0 && m == .air { solidCount -= 1 }
        mat[i] = m.rawValue
        return true
    }

    public var solidVoxels: Int { solidCount }

    @inline(__always) public func x(_ i: Int) -> Int32 { Int32(i % Int(sx)) }
    @inline(__always) public func y(_ i: Int) -> Int32 { Int32((i / Int(sx)) % Int(sy)) }
    @inline(__always) public func z(_ i: Int) -> Int32 { Int32(i / (Int(sx) * Int(sy))) }

    /// 该体素是否为锚定点（地基）。
    @inline(__always) public func isAnchor(_ i: Int) -> Bool {
        z(i) == 0 && mat[i] == Material.ground.rawValue
    }

    /// 6 邻接（仅面相邻，不含斜角）遍历。
    @inline(__always)
    public func forEachNeighbor(_ i: Int, _ body: (Int, Int32) -> Void) {
        let zz = z(i)
        let sxs = Int(sx), sys = Int(sy)
        if i % sxs > 0 { body(i - 1, 1) }                       // -x
        if i % sxs < sxs - 1 { body(i + 1, 1) }                 // +x
        let row = (i / sxs) % sys
        if row > 0 { body(i - sxs, 1) }                          // -y
        if row < sys - 1 { body(i + sxs, 1) }                    // +y
        if zz > 0 { body(i - sxs * sys, 2) }                     // -z（下方）
        if zz < sz - 1 { body(i + sxs * sys, 0) }                // +z（上方）
    }
}
