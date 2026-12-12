/// 分块体素存储的最小骨架。
///
/// 阶段 0 只用它在 Linux / CI 上验证「无头测试门禁」能跑通；
/// 连通性、承重、结构分块等游戏逻辑按流程留到阶段 2。
public struct Chunk {
    /// 每个分块的边长（体素数）
    public static let size = 16
    public static let volume = size * size * size

    public let cx: Int
    public let cy: Int
    public let cz: Int

    /// 稠密存储；0 = 空气，非 0 = 材质编号
    private var cells: [UInt8]

    public init(cx: Int, cy: Int, cz: Int) {
        self.cx = cx
        self.cy = cy
        self.cz = cz
        self.cells = [UInt8](repeating: 0, count: Chunk.volume)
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

    public mutating func set(_ x: Int, _ y: Int, _ z: Int, _ value: UInt8) {
        guard Chunk.inBounds(x, y, z) else { return }
        cells[Chunk.index(x, y, z)] = value
    }

    public var solidCount: Int {
        cells.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }
    }
}
