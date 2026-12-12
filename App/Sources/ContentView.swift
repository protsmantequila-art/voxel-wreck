import SwiftUI
import MetalKit

/// 用 UIViewRepresentable 包一层 MTKView
private struct MetalCanvas: UIViewRepresentable {
    @ObservedObject var stats: FrameStats

    func makeCoordinator() -> Coordinator {
        Coordinator(stats: stats)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.clearColor = MTLClearColor(red: 0.05, green: 0.08, blue: 0.12, alpha: 1.0)
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Coordinator {
        private let stats: FrameStats
        private var renderer: Stage0Renderer?

        init(stats: FrameStats) { self.stats = stats }

        func attach(_ view: MTKView) {
            guard let device = view.device else { return }
            renderer = Stage0Renderer(device: device, stats: stats)
            view.delegate = renderer
        }
    }
}

struct ContentView: View {
    @StateObject private var stats = FrameStats()

    var body: some View {
        ZStack(alignment: .topLeading) {
            MetalCanvas(stats: stats)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 8) {
                Text("VOXELWRECK")
                    .font(.system(size: 22, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white)
                Text("阶段 0 · 流水线验证")
                    .font(.footnote)
                    .foregroundColor(.orange)

                Divider().background(.white.opacity(0.3))

                HStack(alignment: .firstBaseline, spacing: 6) {
                    Text(String(format: "%.0f", stats.fps))
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .foregroundColor(stats.fps >= 55 ? .green : (stats.fps >= 30 ? .yellow : .red))
                    Text("FPS").font(.caption).foregroundColor(.white.opacity(0.8))
                }
                Text(String(format: "帧耗时 %.2f ms", stats.averageFrameMs))
                    .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                Text("绘制分辨率 \(stats.resolution)")
                    .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                Text("顶点 \(stats.vertexCount) · 6³ 体素方块")
                    .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                Text("Metal 光栅化 · ACES 色调映射")
                    .font(.caption2).foregroundColor(.white.opacity(0.6))
            }
            .padding(14)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            .padding(16)
        }
        .statusBar(hidden: true)
        .persistentSystemOverlays(.hidden)
    }
}
