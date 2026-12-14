import Foundation

// 实施规格书 §2.3：路由采集。
// fork /usr/sbin/netstat（IPv4 + IPv6），route -n get default 交叉校验。

public struct RouteEntry: Codable, Hashable, Sendable {
    public let destination: String   // "default" | "172.16/22"
    public let gateway: String       // IP 或 "link#11"
    public let flags: String
    public let interface: String     // "en0" / "utun4"

    public init(destination: String, gateway: String, flags: String, interface: String) {
        self.destination = destination
        self.gateway = gateway
        self.flags = flags
        self.interface = interface
    }
}

public struct DefaultRouteCheck: Codable, Hashable, Sendable {
    public let gateway: String
    public let interface: String
    public let flags: String?
    public let mtu: Int?
}

public struct RouteSnapshot: Codable, Sendable, Equatable {
    public let defaultRoute: RouteEntry?
    public let virtualInterfaceRoutes: [RouteEntry]   // 出接口为虚拟接口
    public let otherNotableRoutes: [RouteEntry]       // 见 §2.3 过滤规则
    public let ipv6Routes: [RouteEntry]               // P0 不告警，仅入快照与时间线
    public let defaultRouteCheck: DefaultRouteCheck?

    public static let none = RouteSnapshot(
        defaultRoute: nil, virtualInterfaceRoutes: [], otherNotableRoutes: [],
        ipv6Routes: [], defaultRouteCheck: nil
    )
}

public final class RouteCollector: Collector {
    public let source: CollectorSource = .routes

    public init() {}

    public func collect() -> CollectorResult {
        let capturedAt = Date()
        var errors: [CollectionError] = []
        var defaultRoute: RouteEntry?
        var virtualRoutes: [RouteEntry] = []
        var notableRoutes: [RouteEntry] = []
        var ipv6Routes: [RouteEntry] = []
        var defaultRouteCheck: DefaultRouteCheck?

        // —— IPv4 ——
        if let v4 = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet"]) {
            let rawEntries = RouteParser.parseIPv4Table(v4.stdout.components(separatedBy: "\n"))
            if rawEntries.isEmpty {
                // 解析行数 < 1 视为失败，不得输出“无路由”（§2.3 边界）
                errors.append(.parseFailed(reason: "netstat -rn -f inet 未能解析出任何路由行"))
            }
            let classified = Self.classify(entries: rawEntries)
            defaultRoute = classified.0
            virtualRoutes = classified.1
            notableRoutes = classified.2
        } else {
            errors.append(.unavailable(reason: "netstat 不可用或被替换，无法读取路由表"))
        }

        // —— 交叉校验 ——
        if let check = Shell.run("/sbin/route", ["-n", "get", "default"]) {
            defaultRouteCheck = RouteParser.parseRouteGetDefault(check.stdout.components(separatedBy: "\n"))
            // 不一致时两者都记录，UI 标注"来源不一致"，不猜测哪个对（§2.3）
        }
        // route 命令缺失仅降级交叉校验，不记核心错误

        // —— IPv6（仅快照）——
        if let v6 = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet6"]) {
            ipv6Routes = RouteParser.parseIPv6Table(v6.stdout.components(separatedBy: "\n"))
        }

        let snapshot = RouteSnapshot(
            defaultRoute: defaultRoute,
            virtualInterfaceRoutes: virtualRoutes,
            otherNotableRoutes: notableRoutes,
            ipv6Routes: ipv6Routes,
            defaultRouteCheck: defaultRouteCheck
        )
        return CollectorResult(source: .routes, capturedAt: capturedAt, value: .routes(snapshot), errors: errors)
    }

    /// 路由分类（纯函数，可单测）：
    /// - default → defaultRoute；
    /// - 出接口为虚拟接口 → virtualInterfaceRoutes；
    /// - 其余非直连（网关不是 link#/MAC）、非 lo0 → otherNotableRoutes。
    public static func classify(entries: [RouteEntry]) -> (RouteEntry?, [RouteEntry], [RouteEntry]) {
        var defaultRoute: RouteEntry?
        var virtual: [RouteEntry] = []
        var notable: [RouteEntry] = []

        for entry in entries {
            if entry.destination == "default" {
                if defaultRoute == nil { defaultRoute = entry }
                continue
            }
            let iface = entry.interface
            if InterfaceClassifier.isVirtual(iface) {
                virtual.append(entry)
                continue
            }
            // 网关为 link#N 或 MAC（含冒号）的路由属于本机直连解析，不判为 notable
            guard !entry.gateway.hasPrefix("link#"),
                  !entry.gateway.contains(":"),
                  !iface.hasPrefix("lo")
            else { continue }
            notable.append(entry)
        }

        return (defaultRoute, virtual, notable)
    }
}