import Foundation

/// 平台无关的最小向量/四元数/矩阵实现（Linux CI 与 iOS 共用同一份代码）。
public struct Vec3: Equatable, Codable {
    public var x: Float, y: Float, z: Float
    public init(_ x: Float = 0, _ y: Float = 0, _ z: Float = 0) { self.x = x; self.y = y; self.z = z }
    public static let zero = Vec3(0, 0, 0)
    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Float) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Float, a: Vec3) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x * b.x, a.y * b.y, a.z * b.z) }
    public static func / (a: Vec3, s: Float) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }
    public var lengthSquared: Float { x * x + y * y + z * z }
    public var length: Float { lengthSquared.squareRoot() }
    public var normalized: Vec3 { let l = length; return l > 1e-9 ? self / l : Vec3(0, 0, 0) }
    public func dot(_ o: Vec3) -> Float { x * o.x + y * o.y + z * o.z }
    public func cross(_ o: Vec3) -> Vec3 {
        Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    }
}

public struct Quat: Equatable, Codable {
    public var x: Float, y: Float, z: Float, w: Float
    public init(_ x: Float = 0, _ y: Float = 0, _ z: Float = 0, _ w: Float = 1) {
        self.x = x; self.y = y; self.z = z; self.w = w
    }
    public static let identity = Quat()
    public var normalized: Quat {
        let l = (x * x + y * y + z * z + w * w).squareRoot()
        guard l > 1e-9 else { return Quat() }
        return Quat(x / l, y / l, z / l, w / l)
    }
    public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
        )
    }
    public func rotate(_ v: Vec3) -> Vec3 {
        let q = Vec3(x, y, z)
        let t = q.cross(v) * 2
        return v + t * w + q.cross(t)
    }
    public func inverse() -> Quat { Quat(-x, -y, -z, w) }
    /// 由角速度积分。
    public static func integrate(_ q: Quat, omega: Vec3, dt: Float) -> Quat {
        let half = dt * 0.5
        let dq = Quat(omega.x * half, omega.y * half, omega.z * half, 0)
        return (dq * q).normalized
    }
}

public struct Mat3 {
    public var m: [Float]   // 行主序 3x3
    public init(_ v: [Float]) { m = v }
    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])
    public static let zero = Mat3([0, 0, 0, 0, 0, 0, 0, 0, 0])
    public subscript(r: Int, c: Int) -> Float {
        get { m[r * 3 + c] }
        set { m[r * 3 + c] = newValue }
    }
    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        var r = Mat3.zero
        for i in 0..<3 { for j in 0..<3 {
            var s: Float = 0
            for k in 0..<3 { s += a[i, k] * b[k, j] }
            r[i, j] = s
        }}
        return r
    }
    public func mul(_ v: Vec3) -> Vec3 {
        Vec3(m[0] * v.x + m[1] * v.y + m[2] * v.z,
             m[3] * v.x + m[4] * v.y + m[5] * v.z,
             m[6] * v.x + m[7] * v.y + m[8] * v.z)
    }
    public var transposed: Mat3 {
        Mat3([m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]])
    }
    public var determinant: Float {
        m[0] * (m[4] * m[8] - m[5] * m[7])
        - m[1] * (m[3] * m[8] - m[5] * m[6])
        + m[2] * (m[3] * m[7] - m[4] * m[6])
    }
    public var inverted: Mat3 {
        let d = determinant
        guard abs(d) > 1e-12 else { return Mat3.identity }
        let id = 1.0 / d
        return Mat3([
            (m[4] * m[8] - m[5] * m[7]) * id, (m[2] * m[7] - m[1] * m[8]) * id, (m[1] * m[5] - m[2] * m[4]) * id,
            (m[5] * m[6] - m[3] * m[8]) * id, (m[0] * m[8] - m[2] * m[6]) * id, (m[2] * m[3] - m[0] * m[5]) * id,
            (m[3] * m[7] - m[4] * m[6]) * id, (m[1] * m[6] - m[0] * m[7]) * id, (m[0] * m[4] - m[1] * m[3]) * id
        ])
    }
    public static func fromQuat(_ q: Quat) -> Mat3 {
        let (x, y, z, w) = (q.x, q.y, q.z, q.w)
        return Mat3([
            1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w),
            2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w),
            2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)
        ])
    }
}
