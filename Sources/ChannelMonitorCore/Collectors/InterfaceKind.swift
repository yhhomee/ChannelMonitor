import Foundation

// 实施规格书 §2.2：接口分类表。
// 分类器是硬编码的事实分类，不是风险规则；"未知" 记录但不参与任何风险判断。

public enum InterfaceKind: Codable, Hashable, Sendable {
    case utun           // 虚拟-隧道
    case ipsec          // 虚拟-VPN
    case ppp            // 虚拟-拨号/VPN
    case gif, stf       // 虚拟-转换（基本不承载用户流量，仅记录）
    case bridge         // 虚拟-桥接
    case loopback
    case ethernet       // 物理
    case wifi           // 无线
    case awdl           // Apple Wireless Direct Link，非用户虚拟接口
    case unknown(String)

    public var isVirtual: Bool {
        switch self {
        case .utun, .ipsec, .ppp, .gif, .stf, .bridge: return true
        default: return false
        }
    }

    public var displayName: String {
        switch self {
        case .utun: return "隧道接口 (utun)"
        case .ipsec: return "IPSec VPN"
        case .ppp: return "PPP/VPN"
        case .gif, .stf: return "转换接口 (gif/stf)"
        case .bridge: return "桥接接口"
        case .loopback: return "回环接口"
        case .ethernet: return "以太网"
        case .wifi: return "无线"
        case .awdl: return "AWDL"
        case .unknown(let name): return "未知接口(\(name))"
        }
    }
}

public enum InterfaceClassifier {
    /// 前缀分类表。其余前缀 → .unknown。
    public static func classify(name: String) -> InterfaceKind {
        if name.hasPrefix("utun") { return .utun }
        if name.hasPrefix("ipsec") { return .ipsec }
        if name.hasPrefix("ppp") { return .ppp }
        if name.hasPrefix("gif") { return .gif }
        if name.hasPrefix("stf") { return .stf }
        if name.hasPrefix("bridge") { return .bridge }
        if name.hasPrefix("lo") { return .loopback }
        if name.hasPrefix("en") { return .ethernet }
        if name.hasPrefix("ap") { return .wifi }
        if name.hasPrefix("awdl") { return .awdl }
        if name.hasPrefix("llw") { return .awdl }
        if name.hasPrefix("anpi") { return .ethernet }
        return .unknown(name)
    }

    /// 路由分类复用：是否为“虚拟接口”前缀（用于默认路由/特定路由判断）。
    public static func isVirtual(_ name: String) -> Bool {
        classify(name: name).isVirtual
    }
}