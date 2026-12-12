import SwiftUI
import MetalKit
import VoxelCore

@main
struct VoxelWreckApp: App {
    @StateObject private var controller = GameController()

    var body: some Scene {
        WindowGroup {
            GameView(controller: controller)
                .ignoresSafeArea()
        }
    }
}

struct GameView: View {
    @ObservedObject var controller: GameController
    @State private var leftDrag: CGSize = .zero
    @State private var rightDrag: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            MetalScene(controller: controller)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            // 左半屏 = 移动，右半屏 = 转视角
                            if value.startLocation.x < UIScreen.main.bounds.width * 0.5 {
                                let dx = Float(value.translation.width) * 0.02
                                let dy = Float(value.translation.height) * 0.02
                                let yaw = controller.camera.yaw
                                controller.camera.target.x -= cos(yaw) * dx - sin(yaw) * dy
                                controller.camera.target.y -= sin(yaw) * dx + cos(yaw) * dy
                            } else {
                                controller.camera.yaw += Float(value.translation.width - rightDrag.width) * 0.006
                                controller.camera.pitch = max(-0.2, min(1.4, controller.camera.pitch + Float(value.translation.height - rightDrag.height) * 0.004))
                                rightDrag = value.translation
                            }
                        }
                        .onEnded { _ in rightDrag = .zero }
                )
                .onTapGesture(count: 1, coordinateSpace: .local) { location in
                    controller.renderer?.applyTool(at: controller.camera.target)
                }

            VStack(alignment: .leading, spacing: 8) {
                Text("体素爆破 · 阶段 0").font(.headline)
                Text(String(format: "%.0f FPS", controller.fps)).font(.system(.body, design: .monospaced))
                HStack(spacing: 12) {
                    Button(controller.paused ? "继续" : "暂停") { controller.paused.toggle() }
                    Button(controller.slowMotion ? "慢动作 开" : "慢动作") { controller.slowMotion.toggle() }
                    Button("重置") { controller.reset() }
                }
                Picker("工具", selection: $controller.toolIndex) {
                    ForEach(controller.tools.indices, id: \.self) { Text(controller.tools[$0]).tag($0) }
                }.pickerStyle(.segmented)
                Toggle("调试视图（已支撑/待坍塌/悬空/休眠）", isOn: $controller.debugView)
                Button("导出场景状态与日志") { controller.exportState() }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding()

            VStack(alignment: .leading, spacing: 6) {
                Text("结构状态").font(.headline)
                Text("悬空体素：\(controller.floatingVoxels)")
                    .foregroundStyle(controller.floatingVoxels > 0 ? .red : .green)
                Text("悬空刚体：\(controller.floatingBodies)")
                    .foregroundStyle(controller.floatingBodies > 0 ? .red : .green)
                Text("待坍塌区域：\(controller.pendingRegions)")
                Text("活动刚体：\(controller.bodyCount)")
                Text("场景体素：\(controller.solidVoxels)")
                Divider()
                Text("调试参数").font(.headline)
                HStack {
                    Text("坍塌延迟 \(String(format: "%.1f", controller.collapseDelay))s")
                    Slider(value: $controller.collapseDelay, in: 0.2...6.0, step: 0.1)
                        .onChange(of: controller.collapseDelay) { _ in controller.applyTuning() }
                }
                HStack {
                    Text("碎块上限 \(Int(controller.maxBodies))")
                    Slider(value: $controller.maxBodies, in: 16...256, step: 8)
                        .onChange(of: controller.maxBodies) { _ in controller.applyTuning() }
                }
                if controller.debugView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("图例").font(.subheadline)
                        Label("已支撑", systemImage: "square.fill").foregroundStyle(.green)
                        Label("待坍塌", systemImage: "square.fill").foregroundStyle(.orange)
                        Label("悬空", systemImage: "square.fill").foregroundStyle(.red)
                        Label("休眠", systemImage: "square.fill").foregroundStyle(.blue)
                        Label("运动", systemImage: "square.fill").foregroundStyle(.cyan)
                    }.font(.caption)
                }
            }
            .font(.system(.caption, design: .monospaced))
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .sheet(isPresented: Binding(get: { controller.exportText != nil },
                                    set: { if !$0 { controller.exportText = nil } })) {
            ScrollView {
                Text(controller.exportText ?? "")
                    .font(.system(.caption, design: .monospaced))
                    .padding()
            }
        }
    }
}

struct MetalScene: UIViewRepresentable {
    @ObservedObject var controller: GameController

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        guard let device = MTLCreateSystemDefaultDevice() else { return view }
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        let renderer = Renderer(device: device, controller: controller)
        controller.renderer = renderer
        view.delegate = renderer
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
