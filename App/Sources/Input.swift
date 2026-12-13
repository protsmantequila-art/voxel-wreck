import Foundation
import simd
import VoxelCore

/// 每帧从输入层取一次的快照。look 是「累计增量」，取走后清零。
struct InputSnapshot {
    var move: SIMD2<Float> = .zero      // x = 左右，y = 前后
    var look: SIMD2<Float> = .zero      // 屏幕 / 指针 / 右摇杆增量
    var vertical: Float = 0            // 上升 / 下降
    var boost: Bool = false
    var reset: Bool = false
}

/// 线程安全的输入状态：SwiftUI 手势、键盘、手柄写，渲染循环读。
/// 触控摇杆 / 键盘 / 手柄三路输入相加后统一限幅，互不覆盖。
final class InputState {
    private let lock = NSLock()
    private var move: SIMD2<Float> = .zero
    private var gamepadMove: SIMD2<Float> = .zero
    private var keys: Set<String> = []
    private var look: SIMD2<Float> = .zero
    private var vertical: Float = 0
    private var gamepadVertical: Float = 0
    private var boost = false
    private var reset = false

    func setMove(_ x: Float, _ y: Float) {
        lock.lock(); move = SIMD2<Float>(x, y); lock.unlock()
    }

    func setGamepadMove(_ x: Float, _ y: Float) {
        lock.lock(); gamepadMove = SIMD2<Float>(x, y); lock.unlock()
    }

    func setGamepadVertical(_ v: Float) {
        lock.lock(); gamepadVertical = v; lock.unlock()
    }

    func setKeyboard(_ k: Set<String>) {
        lock.lock(); keys = k; lock.unlock()
    }

    func addLook(_ dx: Float, _ dy: Float) {
        lock.lock(); look += SIMD2<Float>(dx, dy); lock.unlock()
    }

    func setVertical(_ v: Float) {
        lock.lock(); vertical = v; lock.unlock()
    }

    func setBoost(_ v: Bool) {
        lock.lock(); boost = v; lock.unlock()
    }

    func requestReset() {
        lock.lock(); reset = true; lock.unlock()
    }

    func snapshot() -> InputSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let has = { (k: String) -> Float in self.keys.contains(k) ? 1 : 0 }
        let keyForward = has("w") - has("s")
        let keyStrafe = has("d") - has("a")
        let keyVertical = has(" ") - has("q")

        var m = move + gamepadMove + SIMD2<Float>(keyStrafe, keyForward)
        m.x = min(max(m.x, -1), 1)
        m.y = min(max(m.y, -1), 1)
        let v = min(max(vertical + gamepadVertical + keyVertical, -1), 1)

        var s = InputSnapshot()
        s.move = m
        s.look = look
        s.vertical = v
        s.boost = boost || keys.contains("shift")
        s.reset = reset
        look = .zero
        reset = false
        return s
    }
}

/// 第一人称相机。yaw = 0 时朝 +z，y 为竖直方向，单位米。
struct FirstPersonCamera {
    var position: SIMD3<Float>
    var yaw: Float
    var pitch: Float

    /// 出生点放在「格栅湾」中央长绿廊南缘的街道上，朝北正对一排错落高楼。
    /// 阶段 1 的 (0, 1.9, -22) 在城区（±7.2 m）之外 13 米，一进去看到的是空地。
    static let spawn = FirstPersonCamera(position: SIMD3<Float>(0, 2.0, -2.8),
                                        yaw: 0, pitch: 0.10)

    // 方向约定统一来自 VoxelCore，避免 Metal 侧与输入侧各写一套导致左右反转
    var forward: SIMD3<Float> { FirstPersonCore.forward(yaw: yaw, pitch: pitch) }
    var horizontalForward: SIMD3<Float> { FirstPersonCore.horizontalForward(yaw: yaw) }
    var right: SIMD3<Float> { FirstPersonCore.right(yaw: yaw) }

    mutating func update(dt: Float, input: InputSnapshot) {
        if input.reset {
            self = .spawn
            return
        }
        let look = FirstPersonCore.applyLook(yaw: yaw, pitch: pitch,
                                             dx: input.look.x, dy: input.look.y)
        yaw = look.yaw
        pitch = look.pitch

        let d = FirstPersonCore.moveDirection(yaw: yaw, strafe: input.move.x,
                                             forwardAmount: input.move.y)
        let speed: Float = input.boost ? 12 : 5
        position += d * (speed * dt)
        position.y += input.vertical * speed * dt
        position.y = min(max(position.y, 0.4), 80)
    }

    func viewMatrix() -> simd_float4x4 {
        CameraMath.lookAt(eye: position, center: position + forward,
                          up: SIMD3<Float>(0, 1, 0))
    }
}

/// 列主序矩阵，与 Metal float4x4 一致
enum CameraMath {
    static func perspective(fovy: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let f = 1.0 / tan(fovy * 0.5)
        return simd_float4x4(columns: (
            SIMD4<Float>(f / aspect, 0, 0, 0),
            SIMD4<Float>(0, f, 0, 0),
            SIMD4<Float>(0, 0, far / (near - far), -1),
            SIMD4<Float>(0, 0, (far * near) / (near - far), 0)
        ))
    }

    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>,
                       up: SIMD3<Float>) -> simd_float4x4 {
        let z = normalize(eye - center)
        let x = normalize(cross(up, z))
        let y = cross(z, x)
        return simd_float4x4(columns: (
            SIMD4<Float>(x.x, y.x, z.x, 0),
            SIMD4<Float>(x.y, y.y, z.y, 0),
            SIMD4<Float>(x.z, y.z, z.z, 0),
            SIMD4<Float>(-dot(x, eye), -dot(y, eye), -dot(z, eye), 1)
        ))
    }
}
