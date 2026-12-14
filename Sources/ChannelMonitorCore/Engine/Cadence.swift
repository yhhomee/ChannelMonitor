import Foundation

// 实施规格书 §3：各采集器的触发节奏（纯函数）。
// 返回未缩放值；MonitorSession 统一乘 cadenceScale（含 0.1s 下限 clamp）。

public enum Cadence {

    // MARK: - 规格数值（verbatim，§3）

    public static let proxyFallback: TimeInterval = 30     // 推送为主，兜底 30s
    public static let dnsFallback: TimeInterval = 30       // 与 Proxy 共用 store
    public static let interfacesFallback: TimeInterval = 10
    public static let routesBase: TimeInterval = 5         // 静默 2 分钟后退避
    public static let routesBackoff: TimeInterval = 15
    public static let routesQuietThreshold: TimeInterval = 120
    public static let processesBase: TimeInterval = 10
    public static let processesAttention: TimeInterval = 5 // 存在活跃“注意”时加频

    /// 单源未缩放间隔。
    /// - routesQuietFor：该源已静默的时长（秒）；≥120 退避至 15s。
    /// - hasAttention：是否存在活跃“注意”事件（仅影响 processes）。
    public static func interval(
        for source: CollectorSource,
        routesQuietFor: TimeInterval,
        hasAttention: Bool
    ) -> TimeInterval {
        switch source {
        case .proxy: return proxyFallback
        case .dns: return dnsFallback
        case .interfaces: return interfacesFallback
        case .routes:
            return routesQuietFor >= routesQuietThreshold ? routesBackoff : routesBase
        case .processes:
            return hasAttention ? processesAttention : processesBase
        }
    }

    /// 统一缩放（测试用）并 clamp 下限，避免 0/负间隔导致 timer 立即疯转。
    public static func scaled(_ interval: TimeInterval, scale: Double) -> TimeInterval {
        max(0.1, interval * scale)
    }
}

/// 路由静默计时的纯函数追踪：routes section 变化时 recordChange，据此输出 5s/15s。
public struct RouteBackoffTracker {
    public private(set) var lastChangeAt: Date?

    public init(lastChangeAt: Date? = nil) {
        self.lastChangeAt = lastChangeAt
    }

    public mutating func recordChange(at date: Date) {
        lastChangeAt = date
    }

    public func interval(at now: Date) -> TimeInterval {
        guard let lastChangeAt else { return Cadence.routesBackoff }  // 未知则按已静默退避
        let quiet = now.timeIntervalSince(lastChangeAt)
        return quiet >= Cadence.routesQuietThreshold ? Cadence.routesBackoff : Cadence.routesBase
    }
}