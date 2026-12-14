import ChannelMonitorCore
import Foundation

// M2-2 Task 4：网络配置页的展示模型（纯函数；规格 §8.2，设计 §5.5）。
// 与 main.swift 的 check/checkEquals 共享；由 main.swift 在 runStatusPresentationTests() 之后调用。

func testGroupsOrderAndEmpty() {
    checkEquals(NetworkConfigPresentation.groups(snapshot: nil, baseline: nil).map(\.id),
                ["interfaces", "routes", "proxy", "pac", "dns", "listeners"], "六组固定顺序（规格 §8.2）")
    for group in NetworkConfigPresentation.groups(snapshot: nil, baseline: nil) {
        checkEquals(group.rows.count, 0, "空快照（nil）的 \(group.id) 组无行")
        check(group.note == nil, "空快照的 \(group.id) 组无说明")
    }
    let empty = NetworkConfigPresentation.groups(snapshot: makeSnapshot(), baseline: nil)
    check(empty.allSatisfy { $0.note == nil }, "无采集错误时 note 为 nil")
    checkEquals(empty[0].rows.count, 0, "空快照的接口组无行")
    checkEquals(empty[5].rows.count, 1, "监听端口组恒有代理端口监听行")
}

func testInterfaceRowsAgainstBaseline() {
    let en0 = NetworkInterface(name: "en0", kind: .wifi, isUp: true, isRunning: true, isPointToPoint: false,
                               ipv4: [IPv4AddressInfo(address: "192.168.1.5", netmask: "255.255.255.0", peer: nil)],
                               ipv6: [], mtu: 1500, vpnServiceName: nil)
    let utun4 = NetworkInterface(name: "utun4", kind: .utun, isUp: true, isRunning: true, isPointToPoint: true,
                                 ipv4: [IPv4AddressInfo(address: "10.8.0.2", netmask: "255.255.255.255", peer: "10.8.0.1")],
                                 ipv6: ["fe80::1"], mtu: 1400, vpnServiceName: nil)
    let snap = makeSnapshot(interfaces: [en0, utun4])
    let nilBaseline = NetworkConfigPresentation.groups(snapshot: snap, baseline: nil)[0].rows
    checkEquals(nilBaseline[0].title, "en0（无线）", "接口行标题")
    checkEquals(nilBaseline[0].value, "已启用 · 192.168.1.5/255.255.255.0", "接口行当前值与快照一致")
    check(nilBaseline[0].baselineComparison == nil, "物理接口不与基线比较")
    checkEquals(nilBaseline[1].baselineComparison, BaselineText.none, "无基线时不显示与基线一致")
    let base = BaselineEngine.build(from: snap)
    let known = NetworkConfigPresentation.groups(snapshot: snap, baseline: base)[0].rows
    checkEquals(known[1].baselineComparison, BaselineText.same, "基线内的虚拟接口")
    let fresh = NetworkConfigPresentation.groups(
        snapshot: makeSnapshot(interfaces: [en0, utun4, NetworkInterface(name: "utun9", kind: .utun, isUp: true, isRunning: true,
                                                                         isPointToPoint: true, ipv4: [], ipv6: [], mtu: nil, vpnServiceName: nil)]),
        baseline: base
    )[0].rows
    checkEquals(fresh[2].baselineComparison, BaselineText.changed("不在基线的虚拟接口中"), "基线外的虚拟接口")
    checkEquals(fresh[2].details.map(\.label), ["MTU", "状态"], "详细字段：无地址/IPv6/MTU 时省略对应项")
}

func testRouteRowsAgainstBaseline() {
    // routes 段 makeSnapshot 不透传，直接构造快照
    // 注：计划稿里局部常量 snap 与嵌套函数 snap 同名、直接构造缺必填 proxy 参数，均无法编译；此处改名并补齐。
    func routeSnapshot(route: RouteEntry?, notable: [RouteEntry]) -> NetworkSnapshot {
        NetworkSnapshot(capturedAt: Date(), interfaces: [], defaultRoute: route,
                        virtualInterfaceRoutes: [RouteEntry(destination: "172.16/22", gateway: "172.16.1.93", flags: "UGSc", interface: "utun4")],
                        otherNotableRoutes: notable,
                        ipv6Routes: [RouteEntry(destination: "fe80::/64", gateway: "link#11", flags: "UC", interface: "en0")],
                        proxy: .none)
    }
    let snap = routeSnapshot(route: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGSc", interface: "en0"),
                             notable: [RouteEntry(destination: "10.0/8", gateway: "192.168.1.1", flags: "UGSc", interface: "en0")])
    let rows = NetworkConfigPresentation.groups(snapshot: snap, baseline: nil)[1].rows
    checkEquals(rows.map(\.title), ["默认路由", "虚拟接口路由", "其他值得关注的路由", "IPv6 路由"], "路由组四行")
    checkEquals(rows[0].value, "default 经 en0 → 192.168.1.1", "默认路由当前值与快照一致")
    checkEquals(rows[0].baselineComparison, BaselineText.none, "无基线")
    checkEquals(rows[1].details.map(\.value), ["172.16/22 经 utun4 → 172.16.1.93"], "虚拟接口路由逐条列出")
    checkEquals(rows[3].value, "1 条（仅展示，不参与判断）", "IPv6 路由仅展示")
    let base = BaselineEngine.build(from: snap)
    let same = NetworkConfigPresentation.groups(snapshot: snap, baseline: base)[1].rows
    checkEquals(same[0].baselineComparison, BaselineText.same, "默认路由与基线一致")
    checkEquals(same[2].baselineComparison, BaselineText.same, "值得关注路由与基线一致")
    let moved = NetworkConfigPresentation.groups(
        snapshot: routeSnapshot(route: RouteEntry(destination: "default", gateway: "10.8.0.1", flags: "UGSc", interface: "utun4"),
                      notable: [RouteEntry(destination: "172.16/22", gateway: "x", flags: "", interface: "utun4")]),
        baseline: base
    )[1].rows
    checkEquals(moved[0].baselineComparison, BaselineText.changed("基线为 en0"), "默认路由相对基线变化")
    checkEquals(moved[2].baselineComparison, BaselineText.changed("新增 172.16/22；不再出现 10.0/8"), "值得关注路由的新增与消失")
    checkEquals(NetworkConfigPresentation.groups(snapshot: routeSnapshot(route: nil, notable: []), baseline: base)[1].rows[0].uncertainty,
                "未采集到默认路由", "无默认路由标记不确定")
}

func testProxyPacDnsRows() {
    let settings = ProxySettings(http: ProxyEndpoint(host: "127.0.0.1", port: 7892), https: nil, socks: nil,
                                 pacURL: "http://pac.example/proxy.pac", autoDiscoveryEnabled: true,
                                 exceptions: ["*.local"])
    let service = ProxyServiceConfig(serviceID: "s1", serviceName: "Wi-Fi", settings: .none, inheritsGlobal: false)
    let snap = makeSnapshot(proxy: ProxySnapshot(global: settings, services: [service]),
                            dns: DNSSnapshot(globalServers: ["1.1.1.1", "8.8.8.8"], perServiceServers: ["Wi-Fi": ["192.168.1.1"]]))
    let groups = NetworkConfigPresentation.groups(snapshot: snap, baseline: nil)
    let second = ProxyServiceConfig(serviceID: "s2", serviceName: "Wi-Fi", settings: settings, inheritsGlobal: false)
    let twin = makeSnapshot(proxy: ProxySnapshot(global: .none, services: [service, second]))
    let ids = NetworkConfigPresentation.groups(snapshot: twin, baseline: nil)[2].rows.map(\.id)
    checkEquals(Set(ids).count, ids.count, "同名服务配置行的标识必须唯一")
    checkEquals(groups[2].rows.map(\.value), ["127.0.0.1:7892", "未启用", "未启用", "*.local", "未启用"], "代理组当前值与快照一致")
    checkEquals(groups[2].rows[0].baselineComparison, BaselineText.none, "无基线的代理行")
    checkEquals(groups[2].rows[4].title, "服务 Wi-Fi 的代理", "独立配置的服务单独成行")
    checkEquals(groups[3].rows.map(\.value), ["http://pac.example/proxy.pac", "已启用"], "PAC 组当前值")
    checkEquals(groups[4].rows.map(\.value), ["1.1.1.1, 8.8.8.8", "192.168.1.1"], "DNS 组当前值与快照一致")
    let base = BaselineEngine.build(from: makeSnapshot(defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGSc", interface: "en0"), dns: DNSSnapshot(globalServers: ["192.168.1.1"], perServiceServers: [:])))
    let compared = NetworkConfigPresentation.groups(snapshot: snap, baseline: base)
    checkEquals(compared[2].rows[0].baselineComparison, BaselineText.changed("基线为未启用"), "启用代理相对基线是变化")
    checkEquals(compared[2].rows[1].baselineComparison, BaselineText.same, "未启用的代理与基线一致")
    checkEquals(compared[3].rows[0].baselineComparison, BaselineText.changed("基线为未配置"), "配置 PAC 相对基线是变化")
    checkEquals(compared[4].rows[0].baselineComparison, BaselineText.changed("基线为 192.168.1.1"), "DNS 相对基线变化")
    checkEquals(compared[4].rows[1].baselineComparison, nil, "逐服务 DNS 不与基线比较")
}

func testListenerRows() {
    let named = ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7892, pid: 4200, processName: "example-proxy",
                              executablePath: "/Applications/ExampleProxy.app/Contents/MacOS/example-proxy", attributionQuality: .confirmed)
    let unnamed = ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 631, pid: nil, processName: nil,
                                executablePath: nil, attributionQuality: .unavailable)
    let partial = ProxyAttribution(configuredProxyPorts: [7892],
                                   matches: [ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7892, pid: 1, processName: nil,
                                                            executablePath: nil, attributionQuality: .partial)],
                                   state: .partiallyVisible)
    let groups = NetworkConfigPresentation.groups(snapshot: makeSnapshot(attribution: partial, listeners: [named, unnamed]), baseline: nil)
    let rows = groups[5].rows
    checkEquals(rows.map(\.title), ["代理端口监听", "tcp4 127.0.0.1:631", "tcp4 127.0.0.1:7892"], "监听端口组：归因行在前，监听行按端口排序")
    checkEquals(rows[0].value, "端口 7892 在监听", "归属部分可见时的归因值")
    checkEquals(rows[0].uncertainty, "端口在监听但归属无法确认", "归属部分可见标记不确定")
    checkEquals(rows[1].value, "归属进程未知", "无进程名的监听行")
    checkEquals(rows[1].uncertainty, "进程归属不可见（可能属于其他用户或系统进程）", "无进程名标记不确定")
    checkEquals(rows[2].value, "example-proxy", "有进程名的监听行")
    check(rows[2].uncertainty == nil, "有进程名时无不确定项")
    checkEquals(rows[2].details.map(\.label), ["PID", "可执行路径", "归因质量"], "监听行详细字段")
    checkEquals(rows[2].details.map(\.value), ["4200", "/Applications/ExampleProxy.app/Contents/MacOS/example-proxy", "已确认"], "监听行详细字段与快照一致")
    let noProxy = NetworkConfigPresentation.groups(snapshot: makeSnapshot(), baseline: nil)[5].rows
    checkEquals(noProxy[0].value, "未配置代理，无需归因", "未配置代理时的归因行")
}

func testGroupNotesOnCollectionErrors() {
    let at = Date(timeIntervalSince1970: 1_700_000_000)
    let errors: [String: CollectionError] = [
        "routes": .unavailable(reason: "netstat 超时"), "dns": .permissionDenied(reason: "scutil --dns 被拒绝"),
    ]
    let diagnostics = [
        CollectorDiagnostic(source: .routes, lastSuccessAt: at, lastError: errors["routes"], consecutiveFailures: 1),
        CollectorDiagnostic(source: .dns, lastSuccessAt: nil, lastError: errors["dns"], consecutiveFailures: 1),
    ]
    let groups = NetworkConfigPresentation.groups(snapshot: makeSnapshot(errors: errors), baseline: nil, diagnostics: diagnostics)
    checkEquals(groups[1].note,
                "无法确认：路由表采集失败（netstat 超时），以下为上次成功采集（\(timeOfDay(at))）的配置",
                "路由采集失败的说明含原因与上次成功时间")
    checkEquals(groups[4].note, "无法确认：DNS 设置采集失败（scutil --dns 被拒绝）", "从未成功过的源不提上次成功")
    check(groups[0].note == nil && groups[2].note == nil && groups[5].note == nil, "其他组不受影响")
}

func testConfigPresentationBannedWords() {
    let snap = makeSnapshot(
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGSc", interface: "en0"),
        proxy: enabledSocks, dns: DNSSnapshot(globalServers: ["1.1.1.1"], perServiceServers: [:])
    )
    // 页面上每个可见字符串都进扫描：分组标题/说明，行标题/当前值/基线对比/不确定项，以及详细字段的 label 与 value。
    func scan(_ groups: [ConfigGroup]) {
        for group in groups {
            for word in RuleTable.bannedWords {
                check(!(group.title.contains(word) || (group.note ?? "").contains(word)), "分组文案不含禁词：\(group.id)")
                for row in group.rows {
                    let texts = [row.title, row.value, row.baselineComparison ?? "", row.uncertainty ?? ""]
                        + row.details.flatMap { [$0.label, $0.value] }
                    check(!texts.contains { $0.contains(word) }, "行文案（含详细字段）不含禁词：\(row.id)")
                }
            }
        }
    }
    for baseline in [nil, BaselineEngine.build(from: makeSnapshot(defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGSc", interface: "en0"), dns: DNSSnapshot(globalServers: ["1.1.1.1"], perServiceServers: [:])))] as [Baseline?] {
        scan(NetworkConfigPresentation.groups(snapshot: snap, baseline: baseline))
    }

    // 带采集错误与诊断的快照：说明带“，以下为上次成功采集（…）的配置”后缀；
    // 详细字段覆盖“路由 N”“PID”“可执行路径”“归因质量”（已确认/部分信息/无法确认）与“未知”。
    let at = Date(timeIntervalSince1970: 1_700_000_000)
    let errors: [String: CollectionError] = [
        "routes": .unavailable(reason: "netstat 超时"), "dns": .permissionDenied(reason: "scutil --dns 被拒绝"),
        "processes": .permissionDenied(reason: "lsof 被拒绝"),
    ]
    let diagnostics = [
        CollectorDiagnostic(source: .routes, lastSuccessAt: at, lastError: errors["routes"], consecutiveFailures: 1),
        CollectorDiagnostic(source: .dns, lastSuccessAt: nil, lastError: errors["dns"], consecutiveFailures: 1),
        CollectorDiagnostic(source: .processes, lastSuccessAt: at, lastError: errors["processes"], consecutiveFailures: 2),
    ]
    let withErrors = NetworkConfigPresentation.groups(
        snapshot: makeSnapshot(
            interfaces: [NetworkInterface(name: "utun9", kind: .utun, isUp: true, isRunning: true, isPointToPoint: true,
                                          ipv4: [], ipv6: ["fe80::1"], mtu: nil, vpnServiceName: nil)],
            defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGSc", interface: "en0"),
            virtualInterfaceRoutes: [RouteEntry(destination: "172.16/22", gateway: "172.16.1.93", flags: "UGSc", interface: "utun4")],
            proxy: enabledSocks,
            dns: DNSSnapshot(globalServers: ["1.1.1.1"], perServiceServers: [:]),
            attribution: ProxyAttribution(configuredProxyPorts: [7892], matches: [], state: .partiallyVisible),
            listeners: [
                ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7892, pid: 4200, processName: "example-proxy",
                              executablePath: "/Applications/ExampleProxy.app/Contents/MacOS/example-proxy", attributionQuality: .confirmed),
                ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7893, pid: 1, processName: nil,
                              executablePath: nil, attributionQuality: .partial),
                ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 631, pid: nil, processName: nil,
                              executablePath: nil, attributionQuality: .unavailable),
            ],
            errors: errors
        ),
        baseline: nil,
        diagnostics: diagnostics
    )
    check(withErrors.contains { ($0.note ?? "").hasSuffix("）的配置") }, "带诊断的快照产出带后缀的说明（第二遍扫描非空转）")
    scan(withErrors)
}

/// 控制器在 Task 3 复审后追加的两条 `Copy`：App 层不得再自拼这两段文案。
func testCollectionErrorLineAndLastEventPrefix() {
    checkEquals(
        Copy.collectionErrorLine(source: .routes, error: .unavailable(reason: "netstat 超时")),
        "无法确认：路由表采集失败（netstat 超时）",
        "collectionErrorLine 逐字拼接"
    )
    checkEquals(
        Copy.collectionErrorLine(source: .processes, error: .permissionDenied(reason: "lsof 被拒绝")),
        "无法确认：进程与监听端口采集失败（lsof 被拒绝）",
        "collectionErrorLine 另一采集源与错误类型"
    )
    checkEquals(
        Copy.collectionErrorLine(source: .dns, error: .unavailable(reason: "scutil --dns 被拒绝")),
        "无法确认：DNS 设置采集失败（scutil --dns 被拒绝）",
        "collectionErrorLine：DNS 源（标题以拉丁字母结尾，纯相加不留空格）"
    )
    checkEquals(Copy.lastEventPrefix, "最近事件", "lastEventPrefix 逐字（不含冒号）")
    for text in [
        Copy.collectionErrorLine(source: .routes, error: .unavailable(reason: "netstat 超时")),
        Copy.collectionErrorLine(source: .dns, error: .parseFailed(reason: "格式未知")),
        Copy.lastEventPrefix,
    ] {
        for word in RuleTable.bannedWords {
            check(!text.contains(word), "文案不含禁词「\(word)」：\(text)")
        }
    }
}

private func timeOfDay(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter.string(from: date)
}

func runNetworkConfigTests() {
    testGroupsOrderAndEmpty()
    testInterfaceRowsAgainstBaseline()
    testRouteRowsAgainstBaseline()
    testProxyPacDnsRows()
    testListenerRows()
    testGroupNotesOnCollectionErrors()
    testConfigPresentationBannedWords()
    testCollectionErrorLineAndLastEventPrefix()
}
