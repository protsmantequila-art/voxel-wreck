/// 原创材质表。颜色全部为线性空间配色，不使用任何受版权保护的贴图或素材。
///
/// 阶段 1 只用到颜色；强度、碎裂方式、音效参数按流程留到阶段 2 补齐。
public enum Material: UInt8, CaseIterable, Sendable {
    case air = 0
    case ground = 1
    case wood = 2
    case brick = 3
    case concrete = 4
    case steel = 5
    case glass = 6

    /// 线性 RGB。着色器里做光照与 ACES 后输出，所以这里不写 gamma 校正后的值。
    public var color: SIMD3<Float> {
        switch self {
        case .air:      return SIMD3<Float>(0, 0, 0)
        case .ground:   return SIMD3<Float>(0.20, 0.25, 0.23)
        case .wood:     return SIMD3<Float>(0.55, 0.36, 0.20)
        case .brick:    return SIMD3<Float>(0.60, 0.28, 0.20)
        case .concrete: return SIMD3<Float>(0.50, 0.54, 0.57)
        case .steel:    return SIMD3<Float>(0.28, 0.37, 0.44)
        case .glass:    return SIMD3<Float>(0.30, 0.60, 0.66)
        }
    }
}

public enum Materials {
    @inline(__always)
    public static func color(of id: UInt8) -> SIMD3<Float> {
        (Material(rawValue: id) ?? .concrete).color
    }
}
