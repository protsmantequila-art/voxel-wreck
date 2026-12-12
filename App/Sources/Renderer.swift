import Foundation
import Combine
import QuartzCore
import Metal
import MetalKit
import simd
import VoxelCore

struct Uniforms {
    var invViewProj: simd_float4x4 = matrix_identity_float4x4
    var cameraPos: SIMD3<Float> = .zero
    var lightDir: SIMD3<Float> = SIMD3(0.45, 0.35, 0.82)
    var gridSize: SIMD3<Float> = .zero
    var voxelSize: Float = 0.1
    var debugMode: Float = 0
    var time: Float = 0
}

/// 轨道相机：左摇杆平移目标点，右侧滑动旋转。
struct OrbitCamera {
    var target = SIMD3<Float>(6.4, 6.4, 4.0)
    var yaw: Float = 0.9
    var pitch: Float = 0.42
    var distance: Float = 26.0

    var position: SIMD3<Float> {
        let cp = cos(pitch), sp = sin(pitch)
        return target + SIMD3<Float>(cos(yaw) * cp, sin(yaw) * cp, sp) * distance
    }

    func viewProj(aspect: Float) -> simd_float4x4 {
        let eye = position
        let f = simd_normalize(target - eye)
        let up0 = SIMD3<Float>(0, 0, 1)
        let s = simd_normalize(simd_cross(f, up0))
        let u = simd_cross(s, f)
        let view = simd_float4x4(
            SIMD4(s.x, u.x, -f.x, 0),
            SIMD4(s.y, u.y, -f.y, 0),
            SIMD4(s.z, u.z, -f.z, 0),
            SIMD4(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)
        )
        let near: Float = 0.1, far: Float = 400.0
        let ys = 1.0 / tan(Float.pi / 3.0 / 2.0)
        let xs = ys / max(aspect, 0.01)
        let zs = far / (near - far)
        let proj = simd_float4x4(
            SIMD4(xs, 0, 0, 0),
            SIMD4(0, ys, 0, 0),
            SIMD4(0, 0, zs, -1),
            SIMD4(0, 0, near * zs, 0)
        )
        return proj * view
    }
}

/// 场景控制：持有模拟、相机与调试参数。视图层只读写这里的 @Published。
final class GameController: ObservableObject {
    @Published var fps: Double = 0
    @Published var floatingVoxels = 0
    @Published var floatingBodies = 0
    @Published var pendingRegions = 0
    @Published var bodyCount = 0
    @Published var solidVoxels = 0
    @Published var debugView = false
    @Published var paused = false
    @Published var slowMotion = false
    @Published var collapseDelay: Double = 2.0   // 预兆时长（秒）
    @Published var maxBodies: Double = 96
    @Published var toolIndex = 0
    @Published var exportText: String?

    let tools = ["炸药", "拆除锤"]
    var camera = OrbitCamera()
    var renderer: Renderer?

    func reset() {
        renderer?.resetScene()
    }

    func exportState() {
        exportText = renderer?.exportSnapshot()
    }

    func applyTuning() {
        guard let r = renderer else { return }
        // SolverConfig 的 omenMin / omenMax 是 Double（由字面量 1.0 / 3.0 推断）
        r.sim.config.omenMin = collapseDelay * 0.5
        r.sim.config.omenMax = collapseDelay
        r.sim.config.maxActiveBodies = Int(maxBodies)
    }
}

/// Metal 渲染器：把体素网格上传到 3D 纹理，片元着色器里做射线步进。
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState?
    private var texture: MTLTexture?
    private var texData: [UInt16] = []
    private var uniforms = Uniforms()

    private(set) var sim: Simulation
    private let spec = BuildingSpec()
    var controller: GameController?

    private var lastTime: CFTimeInterval = 0
    private var fpsAccum: Double = 0
    private var fpsFrames = 0
    private var statTimer: Float = 0
    private var simTimeScale: Float = 1.0

    init?(device: MTLDevice, controller: GameController) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.controller = controller
        // 注意：super.init() 之前不能读取实例属性（self.spec），这里直接用一个新的 spec。
        self.sim = Renderer.makeSimulation(spec: BuildingSpec())
        super.init()
        buildPipeline()
        buildTexture()
    }

    private static func makeSimulation(spec: BuildingSpec) -> Simulation {
        let size = Scenario.worldSize(for: spec)
        let grid = VoxelGrid(sx: size.sx, sy: size.sy, sz: size.sz)
        _ = BuildingBuilder.build(grid: grid, spec: spec)
        return Simulation(grid: grid)
    }

    func resetScene() {
        sim = Renderer.makeSimulation(spec: spec)
        buildTexture()
    }

    func exportSnapshot() -> String { sim.exportSnapshot() }

    private func buildPipeline() {
        guard let lib = device.makeDefaultLibrary(),
              let vs = lib.makeFunction(name: "vertexMain"),
              let fs = lib.makeFunction(name: "fragmentMain") else { return }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try? device.makeRenderPipelineState(descriptor: desc)
    }

    private func buildTexture() {
        let g = sim.grid
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .r16Uint
        desc.width = Int(g.sx)
        desc.height = Int(g.sy)
        desc.depth = Int(g.sz)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        texture = device.makeTexture(descriptor: desc)
        texData = [UInt16](repeating: 0, count: g.count)
    }

    /// 每帧把网格 + 预兆区域 + 刚体写进纹理（低 8 位材质，高 8 位支撑分类）。
    private func uploadVoxels(debug: Bool) {
        guard let tex = texture else { return }
        let g = sim.grid
        let solver = sim.solver
        texData.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            if debug {
                for i in 0..<g.count {
                    if g.isSolid(i) {
                        base[i] = UInt16(g.materialAt(i).rawValue) | (UInt16(solver.dist[i] == StructureSolver.inf ? 0 : 1) << 8)
                    } else {
                        base[i] = 0
                    }
                }
            } else {
                for i in 0..<g.count {
                    let m = g.materialAt(i).rawValue
                    base[i] = m == 0 ? 0 : (UInt16(m) | (1 << 8))
                }
            }
            // 预兆区域（待坍塌）
            for r in sim.regions where r.state == .omen {
                for v in r.voxels {
                    let i = g.index(v.x, v.y, v.z)
                    if i >= 0 && i < buf.count { base[i] = UInt16(v.m.rawValue) | (2 << 8) }
                }
            }
            // 刚体（按当前姿态把体素投到世界网格）
            for b in sim.bodies {
                let cls: UInt16 = b.isSleeping ? 3 : 4
                b.fragment.forEachSolidVoxel { x, y, z, m in
                    let w = b.worldPoint(localVoxelX: x, y, z)
                    let gx = Int32(floor(w.x / voxelSize)), gy = Int32(floor(w.y / voxelSize)), gz = Int32(floor(w.z / voxelSize))
                    guard g.inBounds(gx, gy, gz) else { return }
                    let i = g.index(gx, gy, gz)
                    if i >= 0 && i < buf.count { base[i] = UInt16(m.rawValue) | (cls << 8) }
                }
            }
        }
        let region = MTLRegionMake3D(0, 0, 0, Int(g.sx), Int(g.sy), Int(g.sz))
        tex.replace(region: region, mipmapLevel: 0, slice: 0, withBytes: texData,
                    bytesPerRow: Int(g.sx) * 2, bytesPerImage: Int(g.sx) * Int(g.sy) * 2)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline = pipeline, let tex = texture,
              let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor else { return }

        let now = CACurrentMediaTime()
        var dt = Float(now - lastTime)
        lastTime = now
        if dt <= 0 || dt > 0.1 { dt = 1.0 / 60.0 }

        // 统计帧率
        fpsAccum += Double(dt); fpsFrames += 1
        if fpsAccum >= 0.5 {
            let fps = Double(fpsFrames) / fpsAccum
            fpsAccum = 0; fpsFrames = 0
            DispatchQueue.main.async { self.controller?.fps = fps }
        }

        // 推进模拟
        if controller?.paused == false {
            simTimeScale = (controller?.slowMotion == true) ? 0.25 : 1.0
            sim.step(dt: dt * simTimeScale)
        }

        // 统计（每 0.25 秒）
        statTimer += dt
        if statTimer >= 0.25 {
            statTimer = 0
            let r = sim.floatingReport()
            DispatchQueue.main.async {
                self.controller?.floatingVoxels = r.floatingStaticVoxels
                self.controller?.floatingBodies = r.floatingBodies
                self.controller?.pendingRegions = r.regionsPending
                self.controller?.bodyCount = r.bodies
                self.controller?.solidVoxels = r.solidVoxels
            }
        }

        let debug = controller?.debugView ?? false
        uploadVoxels(debug: debug)

        let aspect = Float(view.drawableSize.width / max(view.drawableSize.height, 1))
        let vp = controller?.camera.viewProj(aspect: aspect) ?? matrix_identity_float4x4
        uniforms.invViewProj = vp.inverse
        uniforms.cameraPos = controller?.camera.position ?? SIMD3(0, 0, 10)
        uniforms.gridSize = SIMD3(Float(sim.grid.sx), Float(sim.grid.sy), Float(sim.grid.sz))
        uniforms.debugMode = debug ? 1 : 0
        uniforms.time = sim.time

        let cmd = queue.makeCommandBuffer()
        let enc = cmd?.makeRenderCommandEncoder(descriptor: pass)
        enc?.setRenderPipelineState(pipeline)
        enc?.setFragmentTexture(tex, index: 0)
        enc?.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
        enc?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc?.endEncoding()
        if let cmd = cmd {
            cmd.present(drawable)
            cmd.commit()
        }
    }

    /// 在屏幕点触发当前工具。
    func applyTool(at world: SIMD3<Float>) {
        switch controller?.toolIndex ?? 0 {
        case 0: sim.explode(center: Vec3(world.x, world.y, world.z), radius: 1.6, power: 5)
        default: sim.explode(center: Vec3(world.x, world.y, world.z), radius: 0.6, power: 1)
        }
    }
}
