import Foundation
import GameController

/// 手柄与鼠标 / 触控板支持（键盘由 InputMTKView 的 presses 事件处理）。
///
/// 只在真实 iOS 设备上编译；Linux 无头测试不依赖本文件。
final class ExternalInput {
    private let state: InputState
    private var pad: GCController?
    private var mouse: GCMouse?
    private var observers: [NSObjectProtocol] = []
    private var lastTick = CFAbsoluteTimeGetCurrent()

    init(state: InputState) {
        self.state = state
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(forName: .GCControllerDidConnect,
                                        object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.attach(c) }
        })
        observers.append(nc.addObserver(forName: .GCControllerDidDisconnect,
                                        object: nil, queue: .main) { [weak self] n in
            guard let c = n.object as? GCController, self?.pad === c else { return }
            self?.pad = nil
            self?.state.setGamepadMove(0, 0)
            self?.state.setGamepadVertical(0)
        })
        observers.append(nc.addObserver(forName: .GCMouseDidConnect,
                                        object: nil, queue: .main) { [weak self] n in
            if let m = n.object as? GCMouse { self?.attachMouse(m) }
        })

        // App 启动时已经配对好的设备
        for c in GCController.controllers() { attach(c) }
        for m in GCMouse.mice() { attachMouse(m) }
    }

    private func attach(_ c: GCController) {
        pad = c
    }

    private func attachMouse(_ m: GCMouse) {
        mouse = m
        m.mouseInput?.mouseMovedHandler = { [weak self] _, dx, dy in
            self?.state.addLook(dx * 1.6, dy * 1.6)
        }
    }

    /// 每帧调用：把右摇杆的持续值换算成视角增量
    func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = min(max(now - lastTick, 0), 0.05)
        lastTick = now
        guard let gp = pad?.extendedGamepad else { return }
        state.setGamepadMove(gp.leftThumbstick.xAxis.value,
                             gp.leftThumbstick.yAxis.value)
        state.addLook(gp.rightThumbstick.xAxis.value * Float(dt) * 700,
                      -gp.rightThumbstick.yAxis.value * Float(dt) * 700)
        state.setGamepadVertical(gp.buttonA.value - gp.buttonB.value)
    }
}
