import Foundation

// 实施规格书 §6.3：干净基线与“残留”判断参照物。
// 基线只反映“干净状态”，不用于风险评级（ADR-8）；无基线时差异客观记录但不产生对比类告警。

public struct Baseline: Codable, Sendable, Equatable {
    public var updatedAt: Date
    public var virtualInterfaceNames: Set<String>
    public var defaultRouteInterface: String?
    public var defaultRouteGateway: String?
    public var notableRouteDestinations: Set<String>
    public var dnsServers: [String]

    public init(
        updatedAt: Date,
        virtualInterfaceNames: Set<String>,
        defaultRouteInterface: String?,
        defaultRouteGateway: String?,
        notableRouteDestinations: Set<String>,
        dnsServers: [String]
    ) {
        self.updatedAt = updatedAt
        self.virtualInterfaceNames = virtualInterfaceNames
        self.defaultRouteInterface = defaultRouteInterface
        self.defaultRouteGateway = defaultRouteGateway
        self.notableRouteDestinations = notableRouteDestinations
        self.dnsServers = dnsServers
    }
}

public enum BaselineEngine {

    /// 干净状态判定（规格书 §6.3.1）：
    /// 核心采集完整、无任何代理/PAC 启用、默认路由出接口为物理接口、
    /// 无“相对当前基线的新增虚拟接口”。首建时当前虚拟接口集合整体纳入，视为已知。
    public static func isClean(_ snapshot: NetworkSnapshot, against baseline: Baseline?) -> Bool {
        guard !snapshot.hasCoreErrors else { return false }
        guard snapshot.defaultRoute != nil else { return false }
        guard let route = snapshot.defaultRoute, !InterfaceClassifier.isVirtual(route.interface) else { return false }
        guard !snapshot.proxy.global.isAnyEnabled else { return false }
        guard snapshot.proxy.services.allSatisfy({ !$0.settings.isAnyEnabled || $0.inheritsGlobal }) else { return false }
        // FAILSAFE: 代理归因端口全部无进程监听，避免把“配置残留”当作干净状态
        guard snapshot.attribution.configuredProxyPorts.isEmpty else { return false }

        if let baseline {
            let currentVirtual = Set(snapshot.interfaces.filter(\.isVirtual).map(\.name))
            guard currentVirtual.isSubset(of: baseline.virtualInterfaceNames) else { return false }
        }
        return true
    }

    /// 从一次采样生成基线。改由上层在连续 2 次干净采样后调用。
    public static func build(from snapshot: NetworkSnapshot) -> Baseline {
        Baseline(
            updatedAt: snapshot.capturedAt,
            virtualInterfaceNames: Set(snapshot.interfaces.filter(\.isVirtual).map(\.name)),
            defaultRouteInterface: snapshot.defaultRoute?.interface,
            defaultRouteGateway: snapshot.defaultRoute?.gateway,
            notableRouteDestinations: Set(snapshot.otherNotableRoutes.map(\.destination)),
            dnsServers: snapshot.dns.globalServers
        )
    }
}