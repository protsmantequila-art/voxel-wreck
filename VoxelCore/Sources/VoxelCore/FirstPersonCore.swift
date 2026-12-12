import Foundation

/// 第一人称视角与移动的方向约定（纯 Swift，Linux / CI 无头可测）。
///
/// 约定来源：Metal 透视矩阵配 lookAt 时，视图 x 轴 = cross(up, eye - center)
/// = cross(forward, up)。yaw = 0 朝世界 +z，此时**屏幕右为世界 -x**。
/// 因此 forward.x = sin(yaw) 增大对应「向屏幕左转」，向右看必须减小 yaw。
/// 之前把 right 写成 +cos(yaw) 且右滑增大 yaw，导致所有输入左右反了。
public enum FirstPersonCore {
    @inline(__always)
    public static func horizontalForward(yaw: Float) -> SIMD3<Float> {
        SIMD3<Float>(sin(yaw), 0, cos(yaw))
    }

    @inline(__always)
    public static func forward(yaw: Float, pitch: Float) -> SIMD3<Float> {
        SIMD3<Float>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
    }

    /// 屏幕右方向，与 lookAt 生成的视图 x 轴完全一致
    @inline(__always)
    public static func right(yaw: Float) -> SIMD3<Float> {
        SIMD3<Float>(-cos(yaw), 0, sin(yaw))
    }

    /// 视角增量：dx > 0（右滑 / 右摇杆 / 鼠标右移）→ 视角向右转。
    /// dy > 0（下滑）→ 视角向下，pitch 限幅避免翻转。
    public static func applyLook(yaw: Float, pitch: Float, dx: Float, dy: Float,
                                 sensitivity: Float = 0.0032) -> (yaw: Float, pitch: Float) {
        (yaw - dx * sensitivity,
         min(max(pitch - dy * sensitivity, -1.45), 1.45))
    }

    /// 移动方向（已按长度限幅，速度由调用方乘）
    public static func moveDirection(yaw: Float, strafe: Float,
                                     forwardAmount: Float) -> SIMD3<Float> {
        var d = right(yaw: yaw) * strafe + horizontalForward(yaw: yaw) * forwardAmount
        let len = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
        if len > 1 { d = d * (1.0 / len) }
        return d
    }

    public static func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        a.x * b.x + a.y * b.y + a.z * b.z
    }
}
