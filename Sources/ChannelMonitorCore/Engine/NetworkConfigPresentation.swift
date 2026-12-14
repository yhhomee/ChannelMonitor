import Foundation

// M2-2 Task 4：主窗口“网络配置”页的展示模型（规格 §8.2，设计 §5.5）。
// 纯函数：只做分组、排序与文案装配，不含 UI；页面文案全部在本文件产出（可被禁词扫描），App 层不另写。
// 事实（当前值）、基线对比与不确定项分字段输出，由视图分层着色。

/// 配置页上的一行：当前值 + 与基线的对比 + 不确定项原因 + 可展开的详细字段。
public struct ConfigRow: Equatable, Sendable, Identifiable {
    public let id: String                    // "<groupID>:<title>"
    public let title: String
    public let value: String
    public let baselineComparison: String?   // nil = 基线没有可比项
    public let uncertainty: String?          // 非 nil = 不确定项的原因（不含"无法确认："前缀）
    public let details: [Evidence]

    public init(id: String, title: String, value: String, baselineComparison: String?,
                uncertainty: String? = nil, details: [Evidence] = []) {
        self.id = id
        self.title = title
        self.value = value
        self.baselineComparison = baselineComparison
        self.uncertainty = uncertainty
        self.details = details
    }
}

/// 配置页上的一个分组（接口 / 路由 / 代理 / PAC / DNS / 监听端口）。
public struct ConfigGroup: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// 采集失败说明（以 `Copy.cannotConfirmPrefix` 开头）；nil = 正常
    public let note: String?
    public let rows: [ConfigRow]

    public init(id: String, title: String, note: String?, rows: [ConfigRow]) {
        self.id = id
        self.title = title
        self.note = note
        self.rows = rows
    }
}

/// 与基线对比的文案。基线只反映“干净状态”，不用于风险评级（规格 §6.3）。
public enum BaselineText {
    public static let none = "尚未建立基线"
    public static let same = "与基线一致"
    public static func changed(_ detail: String) -> String { "相对基线有变化：\(detail)" }
}

public enum NetworkConfigPresentation {
    /// 规格 §8.2 的六组，固定顺序；snapshot 为 nil 时六组都无行且 note == nil。
    public static func groups(
        snapshot: NetworkSnapshot?,
        baseline: Baseline?,
        diagnostics: [CollectorDiagnostic] = []
    ) -> [ConfigGroup] {
        guard let snapshot else {
            return Self.groupSpecs.map { ConfigGroup(id: $0.id, title: $0.title, note: nil, rows: []) }
        }
        func note(for source: CollectorSource) -> String? {
            guard let error = snapshot.errors[source.rawValue] else { return nil }
            var line = Copy.collectionErrorLine(source: source, error: error)
            if let lastSuccess = diagnostics.first(where: { $0.source == source })?.lastSuccessAt {
                line += "，以下为上次成功采集（" + Self.timeFormatter.string(from: lastSuccess) + "）的配置"
            }
            return line
        }
        let proxyNote = note(for: .proxy)
        return [
            ConfigGroup(id: "interfaces", title: "接口", note: note(for: .interfaces),
                        rows: interfaceRows(snapshot.interfaces, baseline: baseline)),
            ConfigGroup(id: "routes", title: "路由", note: note(for: .routes),
                        rows: routeRows(snapshot, baseline: baseline)),
            ConfigGroup(id: "proxy", title: "代理", note: proxyNote,
                        rows: proxyRows(snapshot.proxy, baseline: baseline)),
            ConfigGroup(id: "pac", title: "PAC", note: proxyNote,
                        rows: pacRows(snapshot.proxy.global, baseline: baseline)),
            ConfigGroup(id: "dns", title: "DNS", note: note(for: .dns),
                        rows: dnsRows(snapshot.dns, baseline: baseline)),
            ConfigGroup(id: "listeners", title: "监听端口", note: note(for: .processes),
                        rows: listenerRows(snapshot.attribution, listeners: snapshot.listeners)),
        ]
    }

    // MARK: - 接口

    private static func interfaceRows(_ interfaces: [NetworkInterface], baseline: Baseline?) -> [ConfigRow] {
        interfaces.map { iface in
            var value = iface.isUp ? "已启用" : "未启用"
            if iface.isUp && !iface.ipv4.isEmpty {
                let addresses = iface.ipv4.map { addr in addr.netmask.map { "\(addr.address)/\($0)" } ?? addr.address }
                value += " · " + addresses.joined(separator: ", ")
            }
            var comparison: String?
            if iface.isVirtual {
                if let baseline {
                    comparison = baseline.virtualInterfaceNames.contains(iface.name)
                        ? BaselineText.same
                        : BaselineText.changed("不在基线的虚拟接口中")
                } else {
                    comparison = BaselineText.none
                }
            }
            return ConfigRow(
                id: "interfaces:\(iface.name)",
                title: "\(iface.name)（\(iface.kind.displayName)）",
                value: value,
                baselineComparison: comparison,
                details: interfaceDetails(iface)
            )
        }
    }

    private static func interfaceDetails(_ iface: NetworkInterface) -> [Evidence] {
        var details = [
            Evidence(label: "MTU", value: iface.mtu.map(String.init) ?? Self.unknownValue)
        ]
        if !iface.ipv6.isEmpty {
            details.append(Evidence(label: "IPv6", value: iface.ipv6.joined(separator: ", ")))
        }
        var states: [String] = []
        if iface.isUp { states.append("up") }
        if iface.isRunning { states.append("running") }
        if iface.isPointToPoint { states.append("点对点") }
        if !states.isEmpty {
            details.append(Evidence(label: "状态", value: states.joined(separator: ", ")))
        }
        let peers = iface.ipv4.compactMap(\.peer)
        if !peers.isEmpty {
            details.append(Evidence(label: "对端", value: peers.joined(separator: ", ")))
        }
        return details
    }

    // MARK: - 路由

    private static func routeLine(_ route: RouteEntry) -> String {
        "\(route.destination) 经 \(route.interface) → \(route.gateway)"
    }

    /// 逐条列出路由；label 为“路由 1”…。
    private static func routeDetails(_ routes: [RouteEntry]) -> [Evidence] {
        routes.enumerated().map { Evidence(label: "路由 \($0.offset + 1)", value: routeLine($0.element)) }
    }

    private static func routeRows(_ snapshot: NetworkSnapshot, baseline: Baseline?) -> [ConfigRow] {
        var rows: [ConfigRow] = []

        // ① 默认路由
        var defaultDetails: [Evidence] = []
        if let route = snapshot.defaultRoute {
            defaultDetails.append(Evidence(label: "flags", value: route.flags))
        }
        defaultDetails.append(Evidence(label: "MTU", value: snapshot.defaultRouteCheck?.mtu.map(String.init) ?? unknownValue))
        let defaultComparison: String
        if let baseline {
            let baseInterface = baseline.defaultRouteInterface ?? "无"
            defaultComparison = baseInterface == snapshot.defaultRoute?.interface
                ? BaselineText.same
                : BaselineText.changed("基线为 \(baseInterface)")
        } else {
            defaultComparison = BaselineText.none
        }
        rows.append(ConfigRow(
            id: "routes:默认路由",
            title: "默认路由",
            value: snapshot.defaultRoute.map(routeLine) ?? "未发现默认路由",
            baselineComparison: defaultComparison,
            uncertainty: snapshot.defaultRoute == nil ? "未采集到默认路由" : nil,
            details: defaultDetails
        ))

        // ② 虚拟接口路由
        rows.append(ConfigRow(
            id: "routes:虚拟接口路由",
            title: "虚拟接口路由",
            value: "\(snapshot.virtualInterfaceRoutes.count) 条",
            baselineComparison: nil,
            details: routeDetails(snapshot.virtualInterfaceRoutes)
        ))

        // ③ 其他值得关注的路由
        let current = Set(snapshot.otherNotableRoutes.map(\.destination))
        var notableComparison: String?
        if let baseline {
            let added = current.subtracting(baseline.notableRouteDestinations).sorted()
            let removed = baseline.notableRouteDestinations.subtracting(current).sorted()
            if added.isEmpty && removed.isEmpty {
                notableComparison = BaselineText.same
            } else {
                var parts: [String] = []
                if !added.isEmpty { parts.append("新增 " + added.joined(separator: ", ")) }
                if !removed.isEmpty { parts.append("不再出现 " + removed.joined(separator: ", ")) }
                notableComparison = BaselineText.changed(parts.joined(separator: "；"))
            }
        } else {
            notableComparison = BaselineText.none
        }
        rows.append(ConfigRow(
            id: "routes:其他值得关注的路由",
            title: "其他值得关注的路由",
            value: "\(snapshot.otherNotableRoutes.count) 条",
            baselineComparison: notableComparison,
            details: routeDetails(snapshot.otherNotableRoutes)
        ))

        // ④ IPv6 路由（仅展示）
        rows.append(ConfigRow(
            id: "routes:IPv6 路由",
            title: "IPv6 路由",
            value: "\(snapshot.ipv6Routes.count) 条（仅展示，不参与判断）",
            baselineComparison: nil,
            details: routeDetails(snapshot.ipv6Routes)
        ))

        return rows
    }

    // MARK: - 代理 / PAC

    private static let proxyKinds: [(title: String, prefix: String, endpoint: KeyPath<ProxySettings, ProxyEndpoint?>)] = [
        (title: "HTTP 代理", prefix: "HTTP", endpoint: \.http),
        (title: "HTTPS 代理", prefix: "HTTPS", endpoint: \.https),
        (title: "SOCKS 代理", prefix: "SOCKS", endpoint: \.socks),
    ]

    /// 代理项相对基线：基线只在无代理时建立（规格 §6.3），启用即为变化。
    private static func proxyComparison(enabled: Bool, baseline: Baseline?) -> String {
        guard baseline != nil else { return BaselineText.none }
        return enabled ? BaselineText.changed("基线为未启用") : BaselineText.same
    }

    private static func proxyRows(_ proxy: ProxySnapshot, baseline: Baseline?) -> [ConfigRow] {
        var rows: [ConfigRow] = proxyKinds.map { kind in
            let endpoint = proxy.global[keyPath: kind.endpoint]
            return ConfigRow(
                id: "proxy:\(kind.title)",
                title: kind.title,
                value: endpoint.map { "\($0.host):\($0.port)" } ?? "未启用",
                baselineComparison: proxyComparison(enabled: endpoint != nil, baseline: baseline)
            )
        }
        rows.append(ConfigRow(
            id: "proxy:代理例外",
            title: "代理例外",
            value: proxy.global.exceptions.isEmpty ? "无" : proxy.global.exceptions.joined(separator: ", "),
            baselineComparison: nil
        ))
        for service in proxy.services where !service.inheritsGlobal {
            let enabled = proxyKinds.compactMap { kind in
                service.settings[keyPath: kind.endpoint].map { "\(kind.prefix) \($0.host):\($0.port)" }
            }
            rows.append(ConfigRow(
                id: "proxy:service:\(service.serviceID)",
                title: "服务 \(service.serviceName) 的代理",
                value: enabled.isEmpty ? "未启用" : enabled.joined(separator: ", "),
                baselineComparison: proxyComparison(enabled: !enabled.isEmpty, baseline: baseline)
            ))
        }
        return rows
    }

    private static func pacRows(_ settings: ProxySettings, baseline: Baseline?) -> [ConfigRow] {
        func comparison(configured: Bool) -> String {
            guard baseline != nil else { return BaselineText.none }
            return configured ? BaselineText.changed("基线为未配置") : BaselineText.same
        }
        let hasPAC = settings.pacURL != nil
        return [
            ConfigRow(
                id: "pac:PAC URL",
                title: "PAC URL",
                value: settings.pacURL ?? "未配置",
                baselineComparison: comparison(configured: hasPAC)
            ),
            ConfigRow(
                id: "pac:自动发现（WPAD）",
                title: "自动发现（WPAD）",
                value: settings.autoDiscoveryEnabled ? "已启用" : "未启用",
                baselineComparison: comparison(configured: settings.autoDiscoveryEnabled)
            ),
        ]
    }

    // MARK: - DNS

    private static func dnsRows(_ dns: DNSSnapshot, baseline: Baseline?) -> [ConfigRow] {
        func value(_ servers: [String]) -> String {
            servers.isEmpty ? "未获取到" : servers.joined(separator: ", ")
        }
        let globalComparison: String
        if let baseline {
            globalComparison = dns.globalServers == baseline.dnsServers
                ? BaselineText.same
                : BaselineText.changed("基线为 " + (baseline.dnsServers.isEmpty ? "无" : baseline.dnsServers.joined(separator: ", ")))
        } else {
            globalComparison = BaselineText.none
        }
        var rows = [ConfigRow(id: "dns:全局 DNS 服务器", title: "全局 DNS 服务器", value: value(dns.globalServers),
                              baselineComparison: globalComparison)]
        for (name, servers) in dns.perServiceServers.sorted(by: { $0.key < $1.key }) {
            rows.append(ConfigRow(id: "dns:服务 \(name) 的 DNS", title: "服务 \(name) 的 DNS", value: value(servers),
                                  baselineComparison: nil))
        }
        return rows
    }

    // MARK: - 监听端口

    private static func listenerRows(_ attribution: ProxyAttribution, listeners: [ListeningPort]) -> [ConfigRow] {
        let ports = attribution.configuredProxyPorts.map(String.init).joined(separator: ", ")
        let attributionValue: String
        if let endpoints = attribution.endpoints, !endpoints.isEmpty {
            attributionValue = endpoints.map { item in
                let status: String
                switch item.state {
                case .unavailable: status = "缺少监听数据"
                case .notLocal: status = "非本机或地址未知，不判断监听"
                case .notListening: status = "无进程监听"
                case .listening: status = "有进程监听"
                case .partiallyVisible: status = "在监听，归属无法确认"
                case .mixed: status = "监听状态不一"
                }
                return item.endpoint.displayAddress + " " + status
            }.joined(separator: "\n")
        } else {
            // 历史快照只记录端口汇总。
            switch attribution.state {
            case .notLocal, .unavailable, .mixed: attributionValue = "无法确认监听状态"
            case .notListening where attribution.configuredProxyPorts.isEmpty: attributionValue = "未配置代理，无需归因"
            case .notListening: attributionValue = "端口 \(ports) 无进程监听"
            case .listening: attributionValue = "端口 \(ports) 有进程监听"
            case .partiallyVisible: attributionValue = "端口 \(ports) 在监听"
            }
        }
        var rows = [ConfigRow(
            id: "listeners:代理端口监听",
            title: "代理端口监听",
            value: attributionValue,
            baselineComparison: nil,
            uncertainty: attribution.state == .partiallyVisible ? "端口在监听但归属无法确认" : nil
        )]
        let ordered = listeners.sorted { lhs, rhs in
            (lhs.port, lhs.address, lhs.proto) < (rhs.port, rhs.address, rhs.proto)
        }
        rows += ordered.map { listener in
            var details: [Evidence] = []
            if let pid = listener.pid {
                details.append(Evidence(label: "PID", value: String(pid)))
            }
            if let path = listener.executablePath {
                details.append(Evidence(label: "可执行路径", value: path))
            }
            details.append(Evidence(label: "归因质量", value: qualityText(listener.attributionQuality)))
            return ConfigRow(
                id: "listeners:\(listener.proto) \(listener.address):\(listener.port)",
                title: "\(listener.proto) \(listener.address):\(listener.port)",
                value: listener.processName ?? "归属进程未知",
                baselineComparison: nil,
                uncertainty: listener.processName == nil ? "进程归属不可见（可能属于其他用户或系统进程）" : nil,
                details: details
            )
        }
        return rows
    }

    private static func qualityText(_ quality: AttributionQuality) -> String {
        switch quality {
        case .confirmed: return "已确认"
        case .partial: return "部分信息"
        case .unavailable: return "无法确认"
        }
    }

    // MARK: - 固定项

    private static let unknownValue = "未知"

    /// 六组的 id 与标题（规格 §8.2 的固定顺序）。
    private static let groupSpecs: [(id: String, title: String)] = [
        ("interfaces", "接口"), ("routes", "路由"), ("proxy", "代理"),
        ("pac", "PAC"), ("dns", "DNS"), ("listeners", "监听端口"),
    ]

    /// 上次成功采集的本地时刻（HH:mm:ss）。
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
