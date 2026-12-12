import Foundation

/// 体素边长：10 cm。所有物理量都按这个尺寸换算。
public let voxelSize: Float = 0.1
public let gravity: Float = 9.81

/// 材质。全部为本项目原创的数值设定。
public enum Material: UInt8, CaseIterable, Codable {
    case air = 0
    case ground = 1      // 地基 / 地面层（只有 z == 0 的这一层提供锚定）
    case concrete = 2
    case steel = 3
    case brick = 4
    case wood = 5
    case glass = 6
    case rebar = 7       // 混凝土开裂后露出的弯曲钢筋
}

public struct MaterialProps {
    public let density: Float        // kg/m^3
    public let compressive: Float    // 单体素截面(0.01 m^2)抗压上限, N
    public let bendFactor: Float     // 水平/悬挂连接的有效承载 = compressive * bendFactor
    public let cantileverLimit: Int32// 悬挑上限（体素数），超过即断
    public let impactToughness: Float// 撞击分裂阈值（速度改变量 m/s，越小越脆）
    public let flammable: Bool
    public let name: String

    public var massPerVoxel: Float { density * voxelSize * voxelSize * voxelSize }

    public static let table: [Material: MaterialProps] = [
        .ground:   MaterialProps(density: 2400, compressive: 1.0e9,  bendFactor: 1.0,  cantileverLimit: 1_000_000, impactToughness: 1.0e6, flammable: false, name: "地基"),
        .concrete: MaterialProps(density: 2400, compressive: 6.0e4,  bendFactor: 0.25, cantileverLimit: 12,        impactToughness: 5.0,  flammable: false, name: "混凝土"),
        .steel:    MaterialProps(density: 7850, compressive: 6.0e5,  bendFactor: 0.60, cantileverLimit: 30,        impactToughness: 12.0, flammable: false, name: "钢"),
        .brick:    MaterialProps(density: 1800, compressive: 2.4e4,  bendFactor: 0.15, cantileverLimit: 8,         impactToughness: 3.0,  flammable: false, name: "砖"),
        .wood:     MaterialProps(density: 600,  compressive: 4.0e4,  bendFactor: 0.40, cantileverLimit: 20,        impactToughness: 6.0,  flammable: true,  name: "木"),
        .glass:    MaterialProps(density: 2500, compressive: 8.0e4,  bendFactor: 0.10, cantileverLimit: 3,         impactToughness: 1.0,  flammable: false, name: "玻璃"),
        .rebar:    MaterialProps(density: 7850, compressive: 5.0e5,  bendFactor: 0.80, cantileverLimit: 24,        impactToughness: 15.0, flammable: false, name: "钢筋")
    ]

    public static func of(_ m: Material) -> MaterialProps {
        table[m] ?? table[.concrete]!
    }
}

/// 调试视图分类：已支撑 / 待坍塌 / 悬空 / 休眠 / 运动中
public enum SupportClass: UInt8, Codable {
    case unsupported = 0   // 悬空（无支撑路径）
    case supported = 1     // 已支撑
    case pending = 2       // 待坍塌（预兆期）
    case asleep = 3        // 休眠刚体
    case dynamic = 4       // 运动刚体

    public var label: String {
        switch self {
        case .supported: return "已支撑"
        case .pending: return "待坍塌"
        case .unsupported: return "悬空"
        case .asleep: return "休眠"
        case .dynamic: return "运动"
        }
    }
}
