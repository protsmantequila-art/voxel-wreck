import SwiftUI
import MetalKit
import UIKit
import VoxelCore

/// 让 MTKView 成为第一响应者，用 presses 事件接键盘（WASD / 空格 / Q / Shift）。
private final class InputMTKView: MTKView {
    var inputState: InputState?
    private var keys: Set<String> = []

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        handle(presses, event: event, down: true, superBegan: true)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        handle(presses, event: event, down: false, superBegan: false)
    }

    private func handle(_ presses: Set<UIPress>, event: UIPressesEvent?,
                        down: Bool, superBegan: Bool) {
        var handled = false
        let allowed: Set<String> = ["w", "a", "s", "d", "q", " "]
        for p in presses {
            guard let key = p.key else { continue }
            let c = key.charactersIgnoringModifiers.lowercased()
            if allowed.contains(c) {
                if down { keys.insert(c) } else { keys.remove(c) }
                handled = true
            }
        }
        if let flags = event?.modifierFlags {
            if flags.contains(.shift) { keys.insert("shift") } else { keys.remove("shift") }
        }
        inputState?.setKeyboard(keys)
        if !handled {
            if superBegan { super.pressesBegan(presses, with: event) }
            else { super.pressesEnded(presses, with: event) }
        }
    }
}

/// 用 UIViewRepresentable 包一层 MTKView
private struct MetalCanvas: UIViewRepresentable {
    @ObservedObject var stats: FrameStats
    let input: InputState
    let actions: GameActions

    func makeCoordinator() -> Coordinator { Coordinator(stats: stats, input: input, actions: actions) }

    func makeUIView(context: Context) -> MTKView {
        let view = InputMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.clearColor = MTLClearColor(red: 0.11, green: 0.15, blue: 0.20, alpha: 1.0)
        view.inputState = input
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Coordinator {
        private let stats: FrameStats
        private let input: InputState
        private let actions: GameActions
        private var renderer: VoxelRenderer?

        init(stats: FrameStats, input: InputState, actions: GameActions) {
            self.stats = stats
            self.input = input
            self.actions = actions
        }

        func attach(_ view: MTKView) {
            guard let device = view.device else { return }
            let r = VoxelRenderer(device: device, stats: stats, input: input)
            renderer = r
            actions.renderer = r
            view.delegate = r
        }
    }
}

/// 左下虚拟摇杆
private struct Joystick: View {
    let input: InputState
    private let radius: CGFloat = 62
    @State private var offset: CGSize = .zero

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.35), lineWidth: 2)
                .background(Circle().fill(.black.opacity(0.28)))
            Circle().fill(.orange.opacity(0.85))
                .frame(width: 44, height: 44)
                .offset(offset)
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = max(min(value.translation.width, radius), -radius)
                    let dy = max(min(value.translation.height, radius), -radius)
                    offset = CGSize(width: dx, height: dy)
                    input.setMove(Float(dx / radius), Float(-dy / radius))
                }
                .onEnded { _ in
                    offset = .zero
                    input.setMove(0, 0)
                }
        )
    }
}

/// 按住持续生效的按钮（上升 / 下降 / 加速）
private struct HoldButton: View {
    let label: String
    let color: Color
    let down: () -> Void
    let up: () -> Void

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.75))
            Text(label)
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
        }
        .frame(width: 62, height: 62)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in down() }
                .onEnded { _ in up() }
        )
    }
}

/// 右半屏滑动转视角
private struct LookArea: View {
    let input: InputState
    @State private var last: CGSize = .zero

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dx = value.translation.width - last.width
                        let dy = value.translation.height - last.height
                        last = value.translation
                        input.addLook(Float(dx), Float(dy))
                    }
                    .onEnded { _ in last = .zero }
            )
    }
}

struct ContentView: View {
    @StateObject private var stats = FrameStats()
    @State private var input = InputState()
    @State private var actions = GameActions()

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .bold, design: .monospaced))
            .foregroundColor(.white)
            .padding(9)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                MetalCanvas(stats: stats, input: input, actions: actions)
                    .ignoresSafeArea()

                // 右侧滑动转视角（不遮挡左半屏摇杆）
                HStack(spacing: 0) {
                    Spacer()
                    LookArea(input: input)
                        .frame(width: geo.size.width * 0.58, height: geo.size.height)
                }
                .allowsHitTesting(true)

                // 准星
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        ZStack {
                            Circle().stroke(.white.opacity(0.75), lineWidth: 1.5)
                                .frame(width: 16, height: 16)
                            Rectangle().fill(.white.opacity(0.75)).frame(width: 2, height: 2)
                        }
                        Spacer()
                    }
                    Spacer()
                }
                .allowsHitTesting(false)

                // 左上统计面板
                VStack(alignment: .leading, spacing: 6) {
                    Text("VOXELWRECK")
                        .font(.system(size: 20, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white)
                    Text("格栅湾 GRIDHAVEN · 原创网格大都会")
                        .font(.footnote)
                        .foregroundColor(.orange)
                    Divider().background(.white.opacity(0.3))
                    HStack(alignment: .bottom, spacing: 6) {
                        Text(String(format: "%.0f", stats.fps))
                            .font(.system(size: 38, weight: .bold, design: .monospaced))
                            .foregroundColor(stats.fps >= 55 ? .green : (stats.fps >= 30 ? .yellow : .red))
                        Text("FPS").font(.caption).foregroundColor(.white.opacity(0.8))
                    }
                    Text(String(format: "帧耗时 %.2f ms", stats.averageFrameMs))
                        .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                    Text("绘制分辨率 \(stats.resolution)")
                        .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                    Text("顶点 \(stats.vertexCount) · 绘制 \(stats.drawCalls)")
                        .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                    Text("体素 \(stats.voxelCount) · 分块 \(stats.chunkCount)")
                        .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                    Text("位置 \(stats.position)")
                        .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                    Text("悬空 \(stats.floatingVoxels) · 碎块 \(stats.debrisCount) · 日志 \(stats.logCount)")
                        .font(.caption.monospaced())
                        .foregroundColor(stats.floatingVoxels == 0 ? .green : .red)
                    Text("工具 \(stats.tool) · 调试 \(stats.debugMode ? "开" : "关")")
                        .font(.caption.monospaced()).foregroundColor(.white.opacity(0.85))
                    if !stats.notice.isEmpty {
                        Text(stats.notice)
                            .font(.caption2)
                            .foregroundColor(.orange)
                            .lineLimit(2)
                    }
                    Text("贪心合并 · 合批绘制 · 半球光 · 距离雾 · ACES")
                        .font(.caption2).foregroundColor(.white.opacity(0.6))
                }
                .padding(12)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .padding(14)
                .allowsHitTesting(false)

                // 左下摇杆
                VStack {
                    Spacer()
                    HStack {
                        Joystick(input: input)
                            .padding(.leading, 34)
                        Spacer()
                    }
                    .padding(.bottom, 30)
                }

                // 右下：工具 / 灾难 / 调试 / 重置，以及发射与升降加速
                VStack {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 10) {
                        HStack(spacing: 10) {
                            Menu {
                                ForEach(GameTool.allCases) { tool in
                                    Button(tool.rawValue) { actions.select(tool) }
                                }
                            } label: { chip("工具") }
                            Menu {
                                ForEach(DisasterKind.allCases, id: \.rawValue) { kind in
                                    Button(kind.rawValue) { actions.disaster(kind) }
                                }
                            } label: { chip("灾难") }
                            Button { actions.toggleDebug() } label: { chip("调试") }
                            Button { actions.reset(); input.requestReset() } label: { chip("重置") }
                        }
                        HStack(spacing: 12) {
                            Button { actions.fire() } label: {
                                Text("发射")
                                    .font(.system(size: 15, weight: .heavy, design: .monospaced))
                                    .foregroundColor(.white)
                                    .frame(width: 78, height: 62)
                                    .background(.orange.opacity(0.85),
                                                in: RoundedRectangle(cornerRadius: 12))
                            }
                            HoldButton(label: "↓", color: .blue) {
                                input.setVertical(-1)
                            } up: { input.setVertical(0) }
                            HoldButton(label: "↑", color: .blue) {
                                input.setVertical(1)
                            } up: { input.setVertical(0) }
                            HoldButton(label: "⇧", color: .orange) {
                                input.setBoost(true)
                            } up: { input.setBoost(false) }
                        }
                    }
                    .padding(.trailing, 26)
                    .padding(.bottom, 28)
                }

                // 底部操作提示
                VStack {
                    Spacer()
                    Text("左摇杆移动 · 右侧滑动转视角 · 「发射」沿准星射线炸中最近体素 · 灾难菜单触发连锁坍塌 · 手柄/键鼠：WASD、Q/空格、Shift")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.65))
                        .padding(.bottom, 6)
                }
                .allowsHitTesting(false)
            }
        }
        .statusBar(hidden: true)
        .persistentSystemOverlays(.hidden)
    }
}
