/// 分块体素存储的最小骨架。
///
/// 阶段 0 只用它在 Linux / CI 上验证「无头测试门禁」能跑通；
/// 连通性、承重、结构分块等游戏逻辑按流程留到阶段 2。
public struct Chunk: Sendable {
    /// 每个分块的边长（体素数）
    public static let size = 16
    public static let volume = size * size * size

    public let cx: Int
    public let cy: Int
    public let cz: Int

    /// 稠密存储；0 = 空气，非 0 = 材质编号
    private var cells: [UInt8]

    /// 实时维护的实体素计数（避免每次 set 都扫描整个分块）
    public private(set) var solidCount: Int

    public init(cx: Int, cy: Int, cz: Int) {
        self.cx = cx
        self.cy = cy
        self.cz = cz
        self.cells = [UInt8](repeating: 0, count: Chunk.volume)
        self.solidCount = 0
    }

    @inline(__always)
    public static func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
        x + Chunk.size * (y + Chunk.size * z)
    }

    @inline(__always)
    public static func inBounds(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        x >= 0 && x < Chunk.size && y >= 0 && y < Chunk.size && z >= 0 && z < Chunk.size
    }

    public func get(_ x: Int, _ y: Int, _ z: Int) -> UInt8 {
        guard Chunk.inBounds(x, y, z) else { return 0 }
        return cells[Chunk.index(x, y, z)]
    }

    /// 供渲染层做分块差异检测（避免每帧重建全部网格）
    public func contentEquals(_ other: Chunk) -> Bool { cells == other.cells }

    public mutating func set(_ x: Int, _ y: Int, _ z: Int, _ value: UInt8) {
        guard Chunk.inBounds(x, y, z) else { return }
        let i = Chunk.index(x, y, z)
        let wasSolid = cells[i] != 0
        let isSolid = value != 0
        cells[i] = value
        if wasSolid && !isSolid { solidCount -= 1 }
        if !wasSolid && isSolid { solidCount += 1 }
    }
}
