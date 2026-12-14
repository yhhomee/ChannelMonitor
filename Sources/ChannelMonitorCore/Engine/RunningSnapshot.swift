import Foundation

// 会话内“运行中快照”：各源 section 的累积器（设计文档 §5.1(2)）。
// 失败源保留上次成功数据（§10），merged 产出参与 diff/落库的 NetworkSnapshot；
// 因为失败的源 section 与上一轮一致，diff 天然不会产生假“消失/恢复”事件（§6.2）。

public struct RunningSnapshot {
    private var sections: [CollectorSource: SnapshotSection] = [:]
    private var lastSuccessfulAttribution: ProxyAttribution?
    private var errors: [String: CollectionError] = [:]   // source rawValue → 错误，键与 NetworkSnapshot.errors 一致

    public init() {}

    /// 成功 → 覆盖 section、清错误、计入 knownSources；
    /// 失败 → 只记错误、保留旧 section（无旧 section 则该源仍无数据）。
    public mutating func apply(_ result: CollectorResult) {
        if result.errors.isEmpty {
            sections[result.source] = result.value
            errors[result.source.rawValue] = nil
            switch result.source {
            case .processes, .proxy, .interfaces:
                updateAttribution()
            case .routes, .dns: break
            }
        } else {
            errors[result.source.rawValue] = result.errors.first
        }
    }

    private mutating func updateAttribution() {
        guard case .processes(let processes) = sections[.processes] else { return }
        // 原始进程采集没有本机网卡地址。仅在监听表有效时计算新归因。
        if errors[CollectorSource.processes.rawValue] == nil {
            lastSuccessfulAttribution = ProcessPortCollector.computeAttribution(
                proxy: currentProxy, listeners: processes.listeners, interfaces: currentInterfaces.interfaces)
        } else if let cached = lastSuccessfulAttribution {
            // 失败期间仅淘汰移除或已非本机的端点。切回旧地址也要等下一轮成功采集。
            let valid = ProcessPortCollector.computeAttribution(
                proxy: currentProxy, listeners: processes.listeners, interfaces: currentInterfaces.interfaces,
                fallback: cached.endpoints ?? []).endpoints?.filter {
                    $0.state != .unavailable && $0.state != .notLocal
                } ?? []
            lastSuccessfulAttribution = ProxyAttribution(observations: valid, listeners: processes.listeners)
        }
    }

    /// 有成功数据（可作为失败兜底）的源。
    public var knownSources: Set<CollectorSource> { Set(sections.keys) }

    /// 当前代理 section（processes 归因输入；无数据时 .none）。
    public var currentProxy: ProxySnapshot {
        if let section = sections[.proxy], case .proxy(let value) = section { return value }
        return .none
    }

    private var currentInterfaces: InterfaceSnapshot {
        if case .interfaces(let value) = sections[.interfaces] { return value }
        return InterfaceSnapshot(interfaces: [], vpnServices: [])
    }

    /// 当前路由 section（路由退避计时用；无数据时 nil）。
    public var currentRoutes: RouteSnapshot? {
        if let section = sections[.routes], case .routes(let value) = section { return value }
        return nil
    }

    /// 组装聚合快照；缺失 section 用与 SnapshotAssembler extract 兜底一致的空值。
    public func merged(capturedAt: Date) -> NetworkSnapshot {
        let interfaces = currentInterfaces
        var routes = RouteSnapshot.none
        var dns = DNSSnapshot.none
        var processes = ProcessPortSnapshot(listeners: [], attribution: .none)

        if let section = sections[.routes], case .routes(let value) = section { routes = value }
        if let section = sections[.dns], case .dns(let value) = section { dns = value }
        if let section = sections[.processes], case .processes(let value) = section { processes = value }

        return NetworkSnapshot(
            capturedAt: capturedAt,
            interfaces: interfaces.interfaces,
            vpnServices: interfaces.vpnServices,
            defaultRoute: routes.defaultRoute,
            virtualInterfaceRoutes: routes.virtualInterfaceRoutes,
            otherNotableRoutes: routes.otherNotableRoutes,
            ipv6Routes: routes.ipv6Routes,
            defaultRouteCheck: routes.defaultRouteCheck,
            proxy: currentProxy,
            dns: dns,
            listeners: processes.listeners,
            attribution: processes.attribution,
            errors: errors,
            previousAttribution: lastSuccessfulAttribution
        )
    }
}
