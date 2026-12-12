/// 分块键。世界坐标以体素为单位，y 为竖直方向，地面在 y = 0。
public struct ChunkKey: Hashable, Comparable, Sendable {
    public let x: Int
    public let y: Int
    public let z: Int

    public init(_ x: Int, _ y: Int, _ z: Int) {
        self.x = x; self.y = y; self.z = z
    }

    public static func < (a: ChunkKey, b: ChunkKey) -> Bool {
        if a.y != b.y { return a.y < b.y }
        if a.z != b.z { return a.z < b.z }
        return a.x < b.x
    }
}

/// 稀疏分块体素世界：只保存含有实体素的分块。
///
/// 纯 Swift、无 Metal 依赖，可以在 Linux / CI 无头构造与测试。
/// 体素边长 10 cm（需求指定），因此世界坐标 × 0.1 即米。
public struct VoxelWorld: Sendable {
    public static let voxelSize: Float = 0.1

    private var chunks: [ChunkKey: Chunk]

    public init() { chunks = [:] }

    @inline(__always)
    public static func chunkCoord(_ world: Int) -> Int {
        let q = world / Chunk.size
        return world % Chunk.size < 0 ? q - 1 : q
    }

    @inline(__always)
    public static func localCoord(_ world: Int) -> Int {
        world - chunkCoord(world) * Chunk.size
    }

    @inline(__always)
    public static func key(_ x: Int, _ y: Int, _ z: Int) -> ChunkKey {
        ChunkKey(chunkCoord(x), chunkCoord(y), chunkCoord(z))
    }

    @inline(__always)
    public func get(_ x: Int, _ y: Int, _ z: Int) -> UInt8 {
        guard let c = chunks[VoxelWorld.key(x, y, z)] else { return 0 }
        return c.get(VoxelWorld.localCoord(x),
                     VoxelWorld.localCoord(y),
                     VoxelWorld.localCoord(z))
    }

    public mutating func set(_ x: Int, _ y: Int, _ z: Int, _ material: UInt8) {
        let k = VoxelWorld.key(x, y, z)
        var c = chunks[k] ?? Chunk(cx: k.x, cy: k.y, cz: k.z)
        c.set(VoxelWorld.localCoord(x),
              VoxelWorld.localCoord(y),
              VoxelWorld.localCoord(z), material)
        if c.solidCount == 0 {
            chunks.removeValue(forKey: k)
        } else {
            chunks[k] = c
        }
    }

    /// 闭区间填充 [x0...x1] × [y0...y1] × [z0...z1]
    public mutating func fill(x0: Int, x1: Int, y0: Int, y1: Int, z0: Int, z1: Int,
                             material: UInt8) {
        guard material != 0 else { return }
        for y in y0...y1 {
            for z in z0...z1 {
                for x in x0...x1 {
                    set(x, y, z, material)
                }
            }
        }
    }

    public var chunkCount: Int { chunks.count }

    public var solidCount: Int {
        chunks.values.reduce(0) { $0 + $1.solidCount }
    }

    /// 稳定顺序，保证网格生成与测试可复现
    public var sortedChunkKeys: [ChunkKey] { chunks.keys.sorted() }

    public func chunk(at key: ChunkKey) -> Chunk? { chunks[key] }
}
