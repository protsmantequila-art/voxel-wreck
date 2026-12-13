import Foundation
import Combine
import Metal
import MetalKit
import simd
import VoxelCore

/// 帧率与模拟状态，供 SwiftUI HUD 显示
final class FrameStats: ObservableObject {
    @Published var fps: Double = 0
    @Published var averageFrameMs: Double = 0
    @Published var vertexCount: Int = 0
    @Published var resolution: String = ""
    @Published var drawCalls: Int = 0
    @Published var chunkCount: Int = 0
    @Published var voxelCount: Int = 0
    @Published var position: String = ""
    @Published var floatingVoxels: Int = 0
    @Published var debrisCount: Int = 0
    @Published var logCount: Int = 0
    @Published var tool: String = "大锤"
    @Published var debugMode: Bool = false
    @Published var notice: String = ""
}

/// 四种原创拆除工具，作用于准星前方
enum GameTool: String, CaseIterable, Identifiable {
    case hammer = "大锤"
    case charge = "遥控炸药"
    case rocket = "火箭筒"
    case ball = "拆楼铁球"

    var id: String { rawValue }
    var radius: Int {
        switch self {
        case .hammer: return 2
        case .charge: return 4
        case .rocket: return 6
        case .ball: return 9
        }
    }
    var power: Int {
        switch self {
        case .hammer: return 3000
        case .charge: return 9000
        case .rocket: return 16000
        case .ball: return 26000
        }
    }
}

/// SwiftUI 按钮 → 渲染循环的桥
final class GameActions {
    weak var renderer: VoxelRenderer?

    func select(_ tool: GameTool) {
        renderer?.selectedTool = tool
        renderer?.notice(tool.rawValue + " 已就绪")
    }
    func fire() { renderer?.fire() }
    func disaster(_ kind: DisasterKind) { renderer?.applyDisaster(kind) }
    func reset() { renderer?.reset() }
    func toggleDebug() { renderer?.toggleDebug() }
}

/// 与 Shaders.metal 中 Uniforms 完全一致的布局（112 字节）
private struct Uniforms {
    var viewProj: simd_float4x4
    var lightDir: SIMD4<Float>
    var cameraPos: SIMD4<Float>
    var fog: SIMD4<Float>
}

private struct MeshEntry {
    let vertices: [Float]
    var count: Int { vertices.count / GreedyMesh.floatsPerVertex }
}

/// 城市地图渲染 + 破坏模拟。
///
/// 阶段 3 性能修复（对应真机「巨卡」）：
///  - 全部分块网格**合批成一个顶点缓冲**，每帧只有 1 次 drawPrimitives
///    （旧版 379 次 draw call + 379 个 MTLBuffer）；
///  - `sim.revision` 门控：静止帧（玩家不破坏、无碎块）完全跳过网格重建、
///    跳过 renderWorld 值拷贝与 379 个分块的 contentEquals；
///  - 模拟层静止时 step 直接返回，看门狗 / HUD 读缓存，不再每 0.5 秒全量扫描。
final class VoxelRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let stats: FrameStats
    private let input: InputState
    private let external: ExternalInput

    private var sim: DestructionSim
    private var camera = FirstPersonCamera.spawn
    private var meshes: [ChunkKey: MeshEntry] = [:]
    private var meshOrder: [ChunkKey] = []
    private var lastRenderWorld = VoxelWorld()
    private var debugEnabled = false
    var selectedTool: GameTool = .hammer

    /// 合批后的单个顶点缓冲；容量复用，避免活动期每帧重新分配显存
    private var combinedBuffer: MTLBuffer?
    private var combinedCapacity = 0            // Float 个数
    private var combinedVertexCount = 0
    private var lastRevision = 0

    private var lastFrame = CFAbsoluteTimeGetCurrent()
    private var lastSample = CFAbsoluteTimeGetCurrent()
    private var sampledFrames = 0

    /// 城市运行时配置：与 Gridhaven 地图配套的悬挑上限，关闭超载连锁
    private static func makeSim() -> DestructionSim {
        DestructionSim(world: StageScene.makeCity(),
                       config: SolverConfig(maxCantilever: Gridhaven.maxCantilever,
                                            loadEnabled: false))
    }

    init?(device: MTLDevice, stats: FrameStats, input: InputState) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertexFunction = library.makeFunction(name: "vertexMain"),
              let fragmentFunction = library.makeFunction(name: "fragmentMain") else { return nil }

        let descriptor = MTLVertexDescriptor()
        descriptor.attributes[0].format = .float3
        descriptor.attributes[0].offset = 0
        descriptor.attributes[0].bufferIndex = 0
        descriptor.attributes[1].format = .float3
        descriptor.attributes[1].offset = 12
        descriptor.attributes[1].bufferIndex = 0
        descriptor.attributes[2].format = .float3
        descriptor.attributes[2].offset = 24
        descriptor.attributes[2].bufferIndex = 0
        descriptor.layouts[0].stride = GreedyMesh.stride

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.vertexDescriptor = descriptor
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipelineDescriptor.depthAttachmentPixelFormat = .depth32Float

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true

        do {
            self.pipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
        } catch {
            return nil
        }
        guard let depth = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }

        self.device = device
        self.depthState = depth
        self.commandQueue = queue
        self.stats = stats
        self.input = input
        self.sim = Self.makeSim()
        self.external = ExternalInput(state: input)
        super.init()

        rebuildMeshes()
        lastRevision = sim.revision
    }

    // MARK: - 分块网格增量更新 + 合批

    private func tint(for mark: SupportMark?) -> SIMD3<Float> {
        switch mark ?? .supported {
        case .supported: return SIMD3<Float>(0.20, 0.85, 0.32)
        case .pending: return SIMD3<Float>(1.00, 0.78, 0.15)
        case .floating: return SIMD3<Float>(1.00, 0.22, 0.22)
        case .sleeping: return SIMD3<Float>(0.28, 0.48, 1.00)
        }
    }

    private func rebuildMeshes() {
        let rw = sim.renderWorld()
        var changed = Set<ChunkKey>()
        let keys = Set(lastRenderWorld.sortedChunkKeys).union(Set(rw.sortedChunkKeys))
        for k in keys {
            let a = lastRenderWorld.chunk(at: k)
            let b = rw.chunk(at: k)
            let equal: Bool
            if let a = a, let b = b { equal = a.contentEquals(b) }
            else { equal = (a == nil && b == nil) }
            if !equal {
                changed.insert(k)
                for (dx, dy, dz) in VoxelCoord.neighbors {
                    changed.insert(ChunkKey(k.x + dx, k.y + dy, k.z + dz))
                }
            }
        }

        if !changed.isEmpty {
            let marks = debugEnabled ? sim.chunkMarks() : [:]
            for k in changed {
                guard rw.chunk(at: k) != nil else {
                    meshes.removeValue(forKey: k)
                    continue
                }
                var v = GreedyMesh.build(world: rw, key: k)
                if debugEnabled {
                    let t = tint(for: marks[k])
                    var i = 6
                    while i < v.count {
                        v[i] = t.x; v[i + 1] = t.y; v[i + 2] = t.z
                        i += GreedyMesh.floatsPerVertex
                    }
                }
                if v.isEmpty {
                    meshes.removeValue(forKey: k)
                } else {
                    meshes[k] = MeshEntry(vertices: v)
                }
            }
            meshOrder = meshes.keys.sorted()
        }
        lastRenderWorld = rw
        uploadCombined()
    }

    /// 按稳定顺序把所有分块顶点拼成一个缓冲，一次绘制
    private func uploadCombined() {
        let totalFloats = meshes.values.reduce(0) { $0 + $1.vertices.count }
        var all: [Float] = []
        all.reserveCapacity(totalFloats)
        for key in meshOrder {
            guard let m = meshes[key] else { continue }
            all.append(contentsOf: m.vertices)
        }
        if all.isEmpty {
            combinedBuffer = nil
            combinedVertexCount = 0
            return
        }
        let need = all.count * MemoryLayout<Float>.size
        if combinedBuffer == nil || combinedCapacity < all.count {
            combinedCapacity = max(all.count + all.count / 3, 4096)
            combinedBuffer = device.makeBuffer(length: combinedCapacity * MemoryLayout<Float>.size,
                                               options: .storageModeShared)
        }
        if let b = combinedBuffer {
            all.withUnsafeBytes { src in
                if let base = src.baseAddress {
                    b.contents().copyMemory(from: base, byteCount: need)
                }
            }
        }
        combinedVertexCount = all.count / GreedyMesh.floatsPerVertex
    }

    // MARK: - 玩法动作

    func notice(_ text: String) {
        DispatchQueue.main.async { self.stats.notice = text }
    }

    func fire() {
        // 沿准星射线找第一个实体素，而不是固定 10 米外放炸药
        // （城市尺度只有 14 m，固定距离会经常打空或穿墙）
        let s = VoxelWorld.voxelSize
        let origin = camera.position
        let dir = camera.forward
        let stepLen: Float = s * 0.5
        let maxDist: Float = 30
        var t: Float = 0
        var hit: VoxelCoord?
        while t < maxDist {
            let p = origin + dir * t
            let c = VoxelCoord(Int((p.x / s).rounded()),
                               Int((p.y / s).rounded()),
                               Int((p.z / s).rounded()))
            if sim.world.get(c.x, c.y, c.z) != 0 { hit = c; break }
            t += stepLen
        }
        guard let c = hit else {
            notice("准星前方没有可破坏的体素")
            return
        }
        let tool = selectedTool
        sim.explode(at: c, radius: tool.radius, power: tool.power)
        notice("\(tool.rawValue) → (\(c.x), \(c.y), \(c.z))")
    }

    func applyDisaster(_ kind: DisasterKind) {
        Disaster.apply(kind, to: sim, intensity: 1.0)
        notice("灾难：\(kind.rawValue)")
    }

    func reset() {
        sim = Self.makeSim()
        camera = .spawn
        meshes.removeAll()
        meshOrder = []
        lastRenderWorld = VoxelWorld()
        combinedBuffer = nil
        combinedCapacity = 0
        combinedVertexCount = 0
        rebuildMeshes()
        lastRevision = sim.revision
        notice("格栅湾已重置")
    }

    func toggleDebug() {
        debugEnabled.toggle()
        meshes.removeAll()
        meshOrder = []
        lastRenderWorld = VoxelWorld()
        combinedBuffer = nil
        combinedCapacity = 0
        combinedVertexCount = 0
        rebuildMeshes()
        lastRevision = sim.revision
        DispatchQueue.main.async { self.stats.debugMode = self.debugEnabled }
        notice(debugEnabled ? "调试视图：绿=已支撑 黄=预兆 红=悬空 蓝=休眠" : "调试视图已关闭")
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        DispatchQueue.main.async {
            self.stats.resolution = String(format: "%.0f × %.0f", size.width, size.height)
        }
    }

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let dt = min(max(now - lastFrame, 0), 0.05)
        lastFrame = now

        external.tick()
        camera.update(dt: Float(dt), input: input.snapshot())
        sim.step(dt: Double(dt))
        // 静止帧 revision 不变：跳过 renderWorld 值拷贝、379 块 diff 与网格重建
        if sim.revision != lastRevision {
            rebuildMeshes()
            lastRevision = sim.revision
        }

        let aspect = Float(view.drawableSize.width / max(view.drawableSize.height, 1))
        let proj = CameraMath.perspective(fovy: .pi / 3.0, aspect: aspect,
                                          near: 0.05, far: 200)
        var u = Uniforms(
            viewProj: proj * camera.viewMatrix(),
            lightDir: SIMD4<Float>(0.45, 0.86, 0.28, 0),
            cameraPos: SIMD4<Float>(camera.position.x, camera.position.y, camera.position.z, 1),
            fog: SIMD4<Float>(0.11, 0.15, 0.20, 28)
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.size, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.size, index: 1)
        if let buf = combinedBuffer, combinedVertexCount > 0 {
            encoder.setVertexBuffer(buf, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0,
                                   vertexCount: combinedVertexCount)
        }
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()

        sampledFrames += 1
        let sampleDt = now - lastSample
        if sampleDt >= 0.5 {
            let fps = Double(sampledFrames) / sampleDt
            let ms = sampleDt * 1000.0 / Double(sampledFrames)
            let p = camera.position
            let report = sim.floatingReport()
            let vertices = combinedVertexCount
            let draws = combinedVertexCount > 0 ? 1 : 0
            let chunks = sim.world.chunkCount
            let voxels = sim.world.solidCount
            let debris = sim.debris.count
            let logs = sim.log.count
            DispatchQueue.main.async {
                self.stats.fps = fps
                self.stats.averageFrameMs = ms
                self.stats.position = String(format: "%.1f, %.1f, %.1f", p.x, p.y, p.z)
                self.stats.vertexCount = vertices
                self.stats.drawCalls = draws
                self.stats.chunkCount = chunks
                self.stats.voxelCount = voxels
                self.stats.floatingVoxels = report.unsupportedVoxels
                self.stats.debrisCount = debris
                self.stats.logCount = logs
                self.stats.tool = self.selectedTool.rawValue
            }
            sampledFrames = 0
            lastSample = now
        }
    }
}
