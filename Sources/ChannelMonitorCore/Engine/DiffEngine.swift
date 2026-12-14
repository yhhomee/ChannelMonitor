import Foundation

// 实施规格书 §6.4：快照差异。纯函数，不产生告警。
// 首次采集（previous == nil）返回空 diff——对象事件由 EventEngine 单独建立，
// 不生成“变化”类告警，避免启动即刷屏（规格书 §6.4）。

public enum ContentKind: String, Codable, Sendable, CaseIterable {
    case proxy, interface, route, dns, listener

    var source: CollectorSource {
        switch self {
        case .proxy: return .proxy
        case .interface: return .interfaces
        case .route: return .routes
        case .dns: return .dns
        case .listener: return .processes
        }
    }
}

public enum ChangeKind: String, Codable, Sendable {
    case appeared, changed, disappeared
}

public struct NetworkChange: Sendable, Equatable {
    public let contentKind: ContentKind
    public let kind: ChangeKind
    public let subjectKey: String
    public let subjectLabel: String
    /// 当前客观事实（label -> value），必须可追溯到快照
    public let facts: [String: String]
    /// 变化前值（仅 changed 时非空）
    public let previousFacts: [String: String]

    public init(
        contentKind: ContentKind,
        kind: ChangeKind,
        subjectKey: String,
        subjectLabel: String,
        facts: [String: String],
        previousFacts: [String: String] = [:]
    ) {
        self.contentKind = contentKind
        self.kind = kind
        self.subjectKey = subjectKey
        self.subjectLabel = subjectLabel
        self.facts = facts
        self.previousFacts = previousFacts
    }
}

public enum DiffEngine {

    public static func diff(previous: NetworkSnapshot?, current: NetworkSnapshot) -> [NetworkChange] {
        guard let previous else { return [] }

        var changes: [NetworkChange] = []
        diffProxy(previous: previous.proxy, current: current.proxy, into: &changes)
        diffInterfaces(previous: previous.interfaces, current: current.interfaces, into: &changes)
        diffRoutes(previous: previous, current: current, into: &changes)
        diffDNS(previous: previous.dns, current: current.dns, into: &changes)
        diffListeners(previous: previous.listeners, current: current.listeners, into: &changes)
        return changes
    }

    /// 纯 diff 首轮仍为空。时间线另补当前已存在的告警对象，起点只取首次实际观察时间。
    static func eventChanges(previous: NetworkSnapshot?, current: NetworkSnapshot,
                             baseline: Baseline?, open: [EventItem]) -> [NetworkChange] {
        let keys = Set(open.map(\.subjectKey))
        var changes = diff(previous: previous, current: current)
        let changedKeys = Set(changes.map(\.subjectKey))
        var proxies: [NetworkChange] = []
        diffProxy(previous: .none, current: current.proxy, into: &proxies)
        changes += proxies.filter { !keys.contains($0.subjectKey) && !changedKeys.contains($0.subjectKey) }

        // 已有物理默认路由切换到隧道、DNS 列表替换，原始 diff 往往是 changed 而非 appeared。
        // 恢复到基线时关闭原事件，保留最近一次异常值和用户标记。
        func reconcile(_ key: String, kind: ContentKind, title: String,
                       active: Bool, facts: [String: String]) {
            let prior = changes.first { $0.subjectKey == key }?.previousFacts ?? [:]
            changes.removeAll { $0.subjectKey == key }
            guard active || keys.contains(key) else { return }
            guard !active || !keys.contains(key) || changedKeys.contains(key) else { return }
            changes.append(NetworkChange(contentKind: kind,
                kind: !active ? .disappeared : (keys.contains(key) ? .changed : .appeared),
                subjectKey: key, subjectLabel: title, facts: facts, previousFacts: prior))
        }
        if let route = current.defaultRoute {
            let virtual = InterfaceClassifier.isVirtual(route.interface)
            let deviates = baseline.map {
                $0.defaultRouteInterface != route.interface || $0.defaultRouteGateway != route.gateway
            } ?? virtual
            reconcile("route:default", kind: .route, title: "默认路由",
                      active: deviates, facts: routeFacts(route))
        }
        if let baseline {
            let dns = current.dns.globalServers
            reconcile("dns:global", kind: .dns, title: "全局 DNS",
                      active: dns != baseline.dnsServers,
                      facts: ["DNS": dns.isEmpty ? "（空）" : dns.joined(separator: ", ")])
            for iface in current.interfaces where iface.isVirtual && !baseline.virtualInterfaceNames.contains(iface.name) {
                let key = "if:\(iface.name)"
                if !keys.contains(key) && !changedKeys.contains(key) {
                    changes.append(NetworkChange(contentKind: .interface, kind: .appeared, subjectKey: key,
                                                 subjectLabel: iface.kind.displayName, facts: interfaceFacts(iface)))
                }
            }
        }
        // 历史期限可能先于持续事件到期。没有有效前次快照时，直接核对仍开放的对象；
        // 不能把采集失败时的空值当成“已恢复”。
        changes.removeAll { current.errors[$0.contentKind.source.rawValue] != nil }
        let changed = Set(changes.map(\.subjectKey))
        let unchecked = open.filter {
            let source = $0.kind.source.rawValue
            return !changed.contains($0.subjectKey) && current.errors[source] == nil
                && (previous == nil || previous?.errors[source] != nil)
        }
        if !unchecked.isEmpty {
            let empty = NetworkSnapshot(capturedAt: current.capturedAt, interfaces: [], defaultRoute: nil, proxy: .none)
            let observed = diff(previous: empty, current: current)
            for event in unchecked {
                let key = event.subjectKey
                if key == "dns:global", let baseline, current.dns.globalServers != baseline.dnsServers,
                   current.dns.globalServers.isEmpty { continue }
                let match = observed.first { $0.subjectKey == key }
                let prior = event.facts.filter { $0.key != "观察窗口" }
                guard match?.facts != prior else { continue }
                changes.append(NetworkChange(contentKind: event.kind,
                    kind: match == nil ? .disappeared : .changed,
                    subjectKey: key, subjectLabel: event.subjectLabel,
                    facts: match?.facts ?? prior, previousFacts: prior))
            }
        }
        return changes
    }

    // MARK: - 代理 / PAC

    /// 生成各 scope+proto 的 enabled 条目事实。关闭的条目不进入 map。
    private static func proxyEntries(_ snapshot: ProxySnapshot) -> [String: [String: String]] {
        var entries: [String: [String: String]] = [:]

        func add(_ scope: String, _ proto: String, _ facts: [String: String]) {
            entries["proxy:\(scope):\(proto)"] = facts
        }

        let global = snapshot.global
        if let e = global.http { add("global", "http", ["类型": "HTTP 代理", "host": e.host, "port": "\(e.port)"]) }
        if let e = global.https { add("global", "https", ["类型": "HTTPS 代理", "host": e.host, "port": "\(e.port)"]) }
        if let e = global.socks { add("global", "socks", ["类型": "SOCKS 代理", "host": e.host, "port": "\(e.port)"]) }
        if let pac = global.pacURL { add("global", "pac", ["类型": "PAC", "url": pac]) }
        if global.autoDiscoveryEnabled { add("global", "wpad", ["类型": "WPAD 自动发现"]) }

        for service in snapshot.services where !service.inheritsGlobal {
            let s = service.settings
            let scope = "service:\(service.serviceName)"
            if let e = s.http { add(scope, "http", ["类型": "HTTP 代理", "host": e.host, "port": "\(e.port)", "服务": service.serviceName]) }
            if let e = s.https { add(scope, "https", ["类型": "HTTPS 代理", "host": e.host, "port": "\(e.port)", "服务": service.serviceName]) }
            if let e = s.socks { add(scope, "socks", ["类型": "SOCKS 代理", "host": e.host, "port": "\(e.port)", "服务": service.serviceName]) }
            if s.autoDiscoveryEnabled { add(scope, "wpad", ["类型": "WPAD 自动发现", "服务": service.serviceName]) }
            if let pac = s.pacURL { add(scope, "pac", ["类型": "PAC", "url": pac, "服务": service.serviceName]) }
        }
        return entries
    }

    private static func diffProxy(previous: ProxySnapshot, current: ProxySnapshot, into changes: inout [NetworkChange]) {
        let prev = proxyEntries(previous)
        let cur = proxyEntries(current)
        for key in Set(prev.keys).union(cur.keys) {
            switch (prev[key], cur[key]) {
            case (nil, let current?):
                changes.append(NetworkChange(contentKind: .proxy, kind: .appeared, subjectKey: key, subjectLabel: labelFor(key), facts: current))
            case (let previous?, nil):
                changes.append(NetworkChange(contentKind: .proxy, kind: .disappeared, subjectKey: key, subjectLabel: labelFor(key), facts: previous))
            case (let previous?, let current?) where previous != current:
                changes.append(NetworkChange(contentKind: .proxy, kind: .changed, subjectKey: key, subjectLabel: labelFor(key), facts: current, previousFacts: previous))
            default:
                break
            }
        }
    }

    // MARK: - 接口

    private static func interfaceFacts(_ i: NetworkInterface) -> [String: String] {
        var facts: [String: String] = [
            "名称": i.name,
            "类型": i.kind.displayName,
            "状态": i.isUp ? "已启用" : "未启用",
            "运行中": i.isRunning ? "是" : "否",
        ]
        if !i.ipv4.isEmpty {
            facts["IPv4"] = i.ipv4.map(\.address).joined(separator: ", ")
        }
        if !i.ipv6.isEmpty {
            facts["IPv6"] = i.ipv6.joined(separator: ", ")
        }
        if let mtu = i.mtu { facts["MTU"] = "\(mtu)" }
        if let vpn = i.vpnServiceName { facts["VPN"] = vpn }
        return facts
    }

    private static func diffInterfaces(previous: [NetworkInterface], current: [NetworkInterface], into changes: inout [NetworkChange]) {
        let prev = Dictionary(uniqueKeysWithValues: previous.map { ($0.name, $0) })
        let cur = Dictionary(uniqueKeysWithValues: current.map { ($0.name, $0) })

        for name in Set(prev.keys).union(cur.keys) {
            let key = "if:\(name)"
            switch (prev[name], cur[name]) {
            case (nil, let current?):
                changes.append(NetworkChange(contentKind: .interface, kind: .appeared, subjectKey: key, subjectLabel: current.kind.displayName, facts: interfaceFacts(current)))
            case (let previous?, nil):
                changes.append(NetworkChange(contentKind: .interface, kind: .disappeared, subjectKey: key, subjectLabel: previous.kind.displayName, facts: interfaceFacts(previous)))
            case (let previous?, let current?) where interfaceFacts(previous) != interfaceFacts(current):
                changes.append(NetworkChange(contentKind: .interface, kind: .changed, subjectKey: key, subjectLabel: current.kind.displayName, facts: interfaceFacts(current), previousFacts: interfaceFacts(previous)))
            default:
                break
            }
        }

        // VPN 服务变化的差异（事实层，不参与基线判定）
        let prevServices = Set(prev.filter { InterfaceClassifier.isVirtual($0.key) }.map(\.key))
        let curServices = Set(cur.filter { InterfaceClassifier.isVirtual($0.key) }.map(\.key))
        _ = (prevServices, curServices)
    }

    // MARK: - 路由

    private static func routeFacts(_ r: RouteEntry) -> [String: String] {
        ["目的地": r.destination, "网关": r.gateway, "接口": r.interface, "Flags": r.flags]
    }

    private static func diffRoutes(previous: NetworkSnapshot, current: NetworkSnapshot, into changes: inout [NetworkChange]) {
        // 默认路由
        let prevDefault = previous.defaultRoute
        let curDefault = current.defaultRoute
        switch (prevDefault, curDefault) {
        case (nil, let current?):
            changes.append(NetworkChange(contentKind: .route, kind: .appeared, subjectKey: "route:default", subjectLabel: "默认路由", facts: routeFacts(current)))
        case (let previous?, nil):
            changes.append(NetworkChange(contentKind: .route, kind: .disappeared, subjectKey: "route:default", subjectLabel: "默认路由", facts: routeFacts(previous)))
        case (let previous?, let current?) where routeFacts(previous) != routeFacts(current):
            changes.append(NetworkChange(contentKind: .route, kind: .changed, subjectKey: "route:default", subjectLabel: "默认路由", facts: routeFacts(current), previousFacts: routeFacts(previous)))
        default:
            break
        }

        // 特定路由（虚拟 + 值得注意）
        func routeMap(_ snapshot: NetworkSnapshot) -> [String: RouteEntry] {
            var map: [String: RouteEntry] = [:]
            for r in snapshot.virtualInterfaceRoutes { map[r.destination] = r }
            for r in snapshot.otherNotableRoutes { map[r.destination] = r }
            return map
        }

        let prevRoutes = routeMap(previous)
        let curRoutes = routeMap(current)
        for dest in Set(prevRoutes.keys).union(curRoutes.keys) {
            let key = "route:\(dest)"
            switch (prevRoutes[dest], curRoutes[dest]) {
            case (nil, let current?):
                changes.append(NetworkChange(contentKind: .route, kind: .appeared, subjectKey: key, subjectLabel: "特定路由 \(dest)", facts: routeFacts(current)))
            case (let previous?, nil):
                changes.append(NetworkChange(contentKind: .route, kind: .disappeared, subjectKey: key, subjectLabel: "特定路由 \(dest)", facts: routeFacts(previous)))
            case (let previous?, let current?) where routeFacts(previous) != routeFacts(current):
                changes.append(NetworkChange(contentKind: .route, kind: .changed, subjectKey: key, subjectLabel: "特定路由 \(dest)", facts: routeFacts(current), previousFacts: routeFacts(previous)))
            default:
                break
            }
        }
    }

    // MARK: - DNS（仅辅助）

    private static func diffDNS(previous: DNSSnapshot, current: DNSSnapshot, into changes: inout [NetworkChange]) {
        let globalKey = "dns:global"
        let prevGlobal = previous.globalServers.joined(separator: ", ")
        let curGlobal = current.globalServers.joined(separator: ", ")
        let globalFacts = ["DNS": curGlobal.isEmpty ? "（空）" : curGlobal]
        switch (previous.globalServers.isEmpty, current.globalServers.isEmpty) {
        case (true, false):
            changes.append(NetworkChange(contentKind: .dns, kind: .appeared, subjectKey: globalKey, subjectLabel: "全局 DNS", facts: globalFacts))
        case (false, true):
            changes.append(NetworkChange(contentKind: .dns, kind: .disappeared, subjectKey: globalKey, subjectLabel: "全局 DNS", facts: ["DNS": prevGlobal]))
        case (false, false) where prevGlobal != curGlobal:
            changes.append(NetworkChange(contentKind: .dns, kind: .changed, subjectKey: globalKey, subjectLabel: "全局 DNS", facts: globalFacts, previousFacts: ["DNS": prevGlobal]))
        default:
            break
        }

        // 逐服务 DNS（服务名可达时）
        let prevServices = Set(previous.perServiceServers.keys)
        let curServices = Set(current.perServiceServers.keys)
        for name in prevServices.union(curServices) {
            let prevList = previous.perServiceServers[name] ?? []
            let curList = current.perServiceServers[name] ?? []
            let prevJoined = prevList.joined(separator: ", ")
            let curJoined = curList.joined(separator: ", ")
            if prevList == curList { continue }
            let key = "dns:service:\(name)"
            let kind: ChangeKind = prevList.isEmpty ? .appeared : (curList.isEmpty ? .disappeared : .changed)
            changes.append(NetworkChange(
                contentKind: .dns, kind: kind, subjectKey: key, subjectLabel: "DNS（\(name)）",
                facts: ["DNS": curJoined], previousFacts: prevList.isEmpty ? [:] : ["DNS": prevJoined]
            ))
        }
    }

    // MARK: - 监听端口

    private static func listenerFacts(_ l: ListeningPort) -> [String: String] {
        var facts: [String: String] = ["端口": "\(l.port)", "地址": l.address, "协议": l.proto]
        if let pid = l.pid { facts["PID"] = "\(pid)" }
        if let name = l.processName { facts["进程"] = name }
        if let path = l.executablePath { facts["路径"] = path }
        switch l.attributionQuality {
        case .confirmed: facts["归属"] = "已确认"
        case .partial: facts["归属"] = "仅 PID"
        case .unavailable: facts["归属"] = "无法确认"
        }
        return facts
    }

    private static func diffListeners(previous: [ListeningPort], current: [ListeningPort], into changes: inout [NetworkChange]) {
        let prev = Dictionary(previous.map { (keyOf($0), $0) }, uniquingKeysWith: { first, _ in first })
        let cur = Dictionary(current.map { (keyOf($0), $0) }, uniquingKeysWith: { first, _ in first })

        for key in Set(prev.keys).union(cur.keys) {
            let listener = cur[key] ?? prev[key]
            let subjectLabel = listener.map { $0.address == "*" ? "监听 \($0.port)" : "监听 \($0.address):\($0.port)" }
                ?? "监听端口 \(key)"
            switch (prev[key], cur[key]) {
            case (nil, let current?):
                changes.append(NetworkChange(contentKind: .listener, kind: .appeared, subjectKey: key, subjectLabel: subjectLabel, facts: listenerFacts(current)))
            case (let previous?, nil):
                changes.append(NetworkChange(contentKind: .listener, kind: .disappeared, subjectKey: key, subjectLabel: subjectLabel, facts: listenerFacts(previous)))
            case (let previous?, let current?) where listenerFacts(previous) != listenerFacts(current):
                changes.append(NetworkChange(contentKind: .listener, kind: .changed, subjectKey: key, subjectLabel: subjectLabel, facts: listenerFacts(current), previousFacts: listenerFacts(previous)))
            default:
                break
            }
        }
    }

    private static func keyOf(_ l: ListeningPort) -> String {
        "listen:\(l.proto):\(l.address):\(l.port)"
    }

    private static func labelFor(_ subjectKey: String) -> String {
        switch subjectKey {
        case let s where s.hasSuffix(":socks"): return "SOCKS 代理"
        case let s where s.hasSuffix(":http"): return "HTTP 代理"
        case let s where s.hasSuffix(":https"): return "HTTPS 代理"
        case let s where s.hasSuffix(":pac"): return "PAC 自动代理"
        case let s where s.hasSuffix(":wpad"): return "WPAD 自动发现"
        default: return subjectKey
        }
    }
}