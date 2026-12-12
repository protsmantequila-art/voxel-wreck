import Foundation
import Combine
import Metal
import MetalKit
import simd

/// 帧率等实时统计，供 SwiftUI HUD 显示
final class FrameStats: ObservableObject {
    @Published var fps: Double = 0
    @Published var averageFrameMs: Double = 0
    @Published var vertexCount: Int = 0
    @Published var resolution: String = ""
}

/// 与 Shaders.metal 中 Uniforms 完全一致的布局（144 字节）
private struct Uniforms {
    var mvp: simd_float4x4
    var model: simd_float4x4
    var lightDir: SIMD4<Float>
}

final class Stage0Renderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let vertexBuffer: MTLBuffer
    private let vertexCount: Int
    private let stats: FrameStats

    private var startTime = CFAbsoluteTimeGetCurrent()
    private var lastSample = CFAbsoluteTimeGetCurrent()
    private var sampledFrames = 0

    init?(device: MTLDevice, stats: FrameStats) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.commandQueue = queue
        self.stats = stats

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
        descriptor.layouts[0].stride = VoxelMesh.stride

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = library.makeFunction(name: "vertexMain")
        pipelineDescriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
        pipelineDescriptor.vertexDescriptor = descriptor
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        do {
            self.pipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
        } catch {
            return nil
        }

        let vertices = VoxelMesh.buildCube()
        self.vertexCount = vertices.count / VoxelMesh.floatsPerVertex
        guard let buffer = device.makeBuffer(bytes: vertices,
                                             length: vertices.count * MemoryLayout<Float>.size,
                                             options: .storageModeShared) else { return nil }
        self.vertexBuffer = buffer
        super.init()

        DispatchQueue.main.async {
            stats.vertexCount = self.vertexCount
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
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let model = VoxelMesh.rotationY(Float(elapsed) * 0.55) * VoxelMesh.rotationX(0.32)
        let aspect = Float(view.drawableSize.width / max(view.drawableSize.height, 1))
        let proj = VoxelMesh.perspective(fovy: .pi / 3.2, aspect: aspect, near: 0.1, far: 100)
        let viewM = VoxelMesh.lookAt(eye: SIMD3<Float>(1.6, 1.3, 2.3),
                                    center: SIMD3<Float>(0, 0, 0),
                                    up: SIMD3<Float>(0, 1, 0))
        var u = Uniforms(mvp: proj * viewM * model,
                         model: model,
                         lightDir: SIMD4<Float>(0.5, 0.85, 0.4, 0))

        renderEncoder.setRenderPipelineState(pipeline)
        renderEncoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        renderEncoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.size, index: 1)
        renderEncoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.size, index: 1)
        renderEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()

        sampledFrames += 1
        let now = CFAbsoluteTimeGetCurrent()
        let dt = now - lastSample
        if dt >= 0.5 {
            let fps = Double(sampledFrames) / dt
            let ms = dt * 1000.0 / Double(sampledFrames)
            DispatchQueue.main.async {
                self.stats.fps = fps
                self.stats.averageFrameMs = ms
            }
            sampledFrames = 0
            lastSample = now
        }
    }
}
