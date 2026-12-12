import Foundation
import Combine
import Metal
import MetalKit
import simd
import VoxelCore

/// 帧率等实时统计，供 SwiftUI HUD 显示
final class FrameStats: ObservableObject {
    @Published var fps: Double = 0
    @Published var averageFrameMs: Double = 0
    @Published var vertexCount: Int = 0
    @Published var resolution: String = ""
    @Published var drawCalls: Int = 0
    @Published var chunkCount: Int = 0
    @Published var voxelCount: Int = 0
    @Published var position: String = ""
}

/// 与 Shaders.metal 中 Uniforms 完全一致的布局（112 字节）
private struct Uniforms {
    var viewProj: simd_float4x4
    var lightDir: SIMD4<Float>
    var cameraPos: SIMD4<Float>
    var fog: SIMD4<Float>
}

/// 阶段 1 渲染器：逐分块绘制贪心合并网格。
final class VoxelRenderer: NSObject, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let meshes: [(buffer: MTLBuffer, count: Int)]
    private let stats: FrameStats
    private let input: InputState
    private let external: ExternalInput

    private var camera = FirstPersonCamera.spawn
    private var lastFrame = CFAbsoluteTimeGetCurrent()
    private var lastSample = CFAbsoluteTimeGetCurrent()
    private var sampledFrames = 0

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
        self.depthState = depth
        self.commandQueue = queue
        self.stats = stats
        self.input = input

        // 场景与网格都在 VoxelCore 里生成（Linux / CI 可无头验证）
        let world = StageScene.makeStage1()
        let built = GreedyMesh.buildAll(world: world)
        var meshes: [(buffer: MTLBuffer, count: Int)] = []
        var vertices = 0
        for item in built {
            let count = item.vertices.count / GreedyMesh.floatsPerVertex
            guard let buffer = device.makeBuffer(bytes: item.vertices,
                                                 length: item.vertices.count * MemoryLayout<Float>.size,
                                                 options: .storageModeShared) else { return nil }
            meshes.append((buffer, count))
            vertices += count
        }
        self.meshes = meshes
        self.external = ExternalInput(state: input)
        super.init()

        DispatchQueue.main.async {
            stats.vertexCount = vertices
            stats.drawCalls = meshes.count
            stats.chunkCount = world.chunkCount
            stats.voxelCount = world.solidCount
        }
    }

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
        for mesh in meshes {
            encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.count)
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
            DispatchQueue.main.async {
                self.stats.fps = fps
                self.stats.averageFrameMs = ms
                self.stats.position = String(format: "%.1f, %.1f, %.1f", p.x, p.y, p.z)
            }
            sampledFrames = 0
            lastSample = now
        }
    }
}
