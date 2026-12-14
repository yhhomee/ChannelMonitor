import Foundation

// 实施规格书 §5.1：运行时聚合快照。
// 采集使用顺序：proxy/dns → interfaces → routes → processes（依赖代理端口归因）。

public struct NetworkSnapshot: Codable, Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let interfaces: [NetworkInterface]
    public let vpnServices: [VPNService]
    public let defaultRoute: RouteEntry?
    public let virtualInterfaceRoutes: [RouteEntry]
    public let otherNotableRoutes: [RouteEntry]
    public let ipv6Routes: [RouteEntry]
    public let defaultRouteCheck: DefaultRouteCheck?
    public let proxy: ProxySnapshot
    public let dns: DNSSnapshot
    public let listeners: [ListeningPort]
    public let attribution: ProxyAttribution
    /// source 名 → 错误（proxy/interfaces/routes 任一失败可驱动“数据不足”）
    public let errors: [String: CollectionError]

    public init(
        id: UUID = UUID(),
        capturedAt: Date,
        interfaces: [NetworkInterface],
        vpnServices: [VPNService] = [],
        defaultRoute: RouteEntry?,
        virtualInterfaceRoutes: [RouteEntry] = [],
        otherNotableRoutes: [RouteEntry] = [],
        ipv6Routes: [RouteEntry] = [],
        defaultRouteCheck: DefaultRouteCheck? = nil,
        proxy: ProxySnapshot,
        dns: DNSSnapshot = .none,
        listeners: [ListeningPort] = [],
        attribution: ProxyAttribution = .none,
        errors: [String: CollectionError] = [:],
        previousAttribution: ProxyAttribution? = nil
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.interfaces = interfaces
        self.vpnServices = vpnServices
        self.defaultRoute = defaultRoute
        self.virtualInterfaceRoutes = virtualInterfaceRoutes
        self.otherNotableRoutes = otherNotableRoutes
        self.ipv6Routes = ipv6Routes
        self.defaultRouteCheck = defaultRouteCheck
        self.proxy = proxy
        self.dns = dns
        self.listeners = listeners
        // CLI、分时采集和失败回填在这里汇合，使用同一快照的地址与监听表，
        // 避免沿用旧代理端口的归因。保留 .none 表示尚无进程采样。
        let legacy = attribution.endpoints == nil && !attribution.configuredProxyPorts.isEmpty
        let failed = errors[CollectorSource.processes.rawValue] != nil
        if failed || attribution.endpoints != nil || (legacy && (proxy.global.isAnyEnabled || !proxy.services.isEmpty)) {
            self.attribution = ProcessPortCollector.computeAttribution(
                proxy: proxy, listeners: listeners.isEmpty ? attribution.matches : listeners,
                interfaces: interfaces, fallback: failed ? (previousAttribution?.endpoints ?? []) : nil)
        } else {
            self.attribution = attribution
        }
        self.errors = errors
    }

    /// proxy / interfaces / routes 任一采集失败（规格书 §2.6）。
    public var hasCoreErrors: Bool {
        [CollectorSource.proxy, .interfaces, .routes].contains { errors[$0.rawValue] != nil }
    }
}

public enum SnapshotAssembler {

    public static func capture() -> NetworkSnapshot {
        // 采集顺序 §2：proxy/dns → interfaces → routes → processes（进程归因依赖代理端口）。
        // 经 SourceCapture 分发，与 MonitorSession 分节奏调度共用采集语义（M2-0）。
        let proxyResult = SourceCapture.capture(.proxy, proxy: .none)
        let dnsResult = SourceCapture.capture(.dns, proxy: .none)
        let interfaceResult = SourceCapture.capture(.interfaces, proxy: .none)
        let routeResult = SourceCapture.capture(.routes, proxy: .none)

        let proxySnapshot = extractProxy(proxyResult)
        let dnsSnapshot = extractDNS(dnsResult)
        let interfaceSnapshot = extractInterfaces(interfaceResult)
        let routeSnapshot = extractRoutes(routeResult)

        let processResult = SourceCapture.capture(.processes, proxy: proxySnapshot)
        let processSnapshot = extractProcesses(processResult)

        var errors: [String: CollectionError] = [:]
        for (source, result) in [
            (CollectorSource.proxy, proxyResult),
            (.interfaces, interfaceResult),
            (.routes, routeResult),
            (.dns, dnsResult),
            (.processes, processResult),
        ] {
            if let error = result.errors.first {
                errors[source.rawValue] = error
            }
        }

        return NetworkSnapshot(
            id: UUID(),
            capturedAt: proxyResult.capturedAt,
            interfaces: interfaceSnapshot.interfaces,
            vpnServices: interfaceSnapshot.vpnServices,
            defaultRoute: routeSnapshot.defaultRoute,
            virtualInterfaceRoutes: routeSnapshot.virtualInterfaceRoutes,
            otherNotableRoutes: routeSnapshot.otherNotableRoutes,
            ipv6Routes: routeSnapshot.ipv6Routes,
            defaultRouteCheck: routeSnapshot.defaultRouteCheck,
            proxy: proxySnapshot,
            dns: dnsSnapshot,
            listeners: processSnapshot.listeners,
            attribution: processSnapshot.attribution,
            errors: errors
        )
    }

    private static func extractProxy(_ result: CollectorResult) -> ProxySnapshot {
        guard case .proxy(let value) = result.value else { return .none }
        return value
    }

    private static func extractDNS(_ result: CollectorResult) -> DNSSnapshot {
        guard case .dns(let value) = result.value else { return .none }
        return value
    }

    private static func extractInterfaces(_ result: CollectorResult) -> InterfaceSnapshot {
        guard case .interfaces(let value) = result.value else { return InterfaceSnapshot(interfaces: [], vpnServices: []) }
        return value
    }

    private static func extractRoutes(_ result: CollectorResult) -> RouteSnapshot {
        guard case .routes(let value) = result.value else { return .none }
        return value
    }

    private static func extractProcesses(_ result: CollectorResult) -> ProcessPortSnapshot {
        guard case .processes(let value) = result.value else { return ProcessPortSnapshot(listeners: [], attribution: .none) }
        return value
    }
}
extension NetworkSnapshot {
    /// 跨启动时 RunningSnapshot 还没有缓存。用上次落库值延续失败源，避免把空值当成恢复。
    func keepingFailedSections(from prior: NetworkSnapshot?) -> NetworkSnapshot {
        guard let prior, !errors.isEmpty else { return self }
        func source(_ key: CollectorSource) -> NetworkSnapshot {
            errors[key.rawValue] == nil ? self : prior
        }
        let routes = source(.routes)
        // 会话可能已观测到比库中更新的监听状态（例如上次写入失败）。
        // 有可信的会话结果时，监听表与归因必须一起采用，避免旧库覆盖新值。
        let hasCachedEndpoint = attribution.endpoints?.contains {
            $0.state == .listening || $0.state == .partiallyVisible || $0.state == .notListening
        } == true
        let processes = hasCachedEndpoint ? self : source(.processes)
        return NetworkSnapshot(id: id, capturedAt: capturedAt,
            interfaces: source(.interfaces).interfaces, vpnServices: source(.interfaces).vpnServices,
            defaultRoute: routes.defaultRoute, virtualInterfaceRoutes: routes.virtualInterfaceRoutes,
            otherNotableRoutes: routes.otherNotableRoutes, ipv6Routes: routes.ipv6Routes,
            defaultRouteCheck: routes.defaultRouteCheck, proxy: source(.proxy).proxy,
            dns: source(.dns).dns, listeners: processes.listeners,
            attribution: errors[CollectorSource.proxy.rawValue] == nil ? processes.attribution : prior.attribution,
            errors: errors, previousAttribution: processes.attribution)
    }
}
