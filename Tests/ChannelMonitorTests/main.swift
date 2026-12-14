import ChannelMonitorCore
import Foundation

// 极简断言测试框架。
// 本机仅装 CommandLineTools（无 Xcode），XCTest / Swift Testing 均不可用；
// 用可执行目标 + 退出码实现同样的 fixture 测试。接入 Xcode 后可直接迁移。

var checkCount = 0
var failureCount = 0

func check(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #filePath,
    line: Int = #line
) {
    checkCount += 1
    if !condition() {
        failureCount += 1
        print("✗ \(file):\(line) — \(message)")
    }
}

func checkEquals<T: Equatable>(
    _ lhs: T, _ rhs: T, _ message: String,
    file: StaticString = #filePath, line: Int = #line
) {
    check(lhs == rhs, message, file: file, line: line)
}

func checkUnwrap<T>(_ value: T?, _ message: String, file: StaticString = #filePath, line: Int = #line) -> T? {
    check(value != nil, message, file: file, line: line)
    return value
}

// MARK: - 路由解析

private let sampleIPv4Table = """
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.0.2.1     UGScg                 en0
192.0.2/24      link#11            UCS                   en0      !
192.0.2.1/32  link#11            UCS                   en0      !
192.0.2.1     02:00:00:00:00:01  UHLWIir               en0   1142
127                127.0.0.1          UCS                   lo0
169.254            link#11            UCS                   en0      !
172.16/22          172.16.1.93        UGSc                utun4
172.16.1.93        172.16.1.93        UH                  utun4
224.0.0/4          link#11            UmCS                  en0      !
255.255.255.255/32 link#11            UCS                   en0      !
"""

func testRouteParse() {
    let entries = RouteParser.parseIPv4Table(sampleIPv4Table.components(separatedBy: "\n"))
    checkEquals(entries.count, 10, "IPv4 表解析行数")
    checkEquals(entries.first?.destination, "default", "default 行解析")
    checkEquals(entries.first?.gateway, "192.0.2.1", "default 网关")
    checkEquals(entries.first?.interface, "en0", "default 出接口")

    let (defaultRoute, virtual, notable) = RouteCollector.classify(entries: entries)
    checkEquals(defaultRoute?.interface, "en0", "分类：默认路由")
    checkEquals(virtual.map(\.interface), ["utun4", "utun4"], "分类：虚拟路由")
    checkEquals(notable.count, 0, "分类：直连/MAC/link# 路由不进入 notable")

    let custom = RouteParser.parseIPv4Table([
        "Destination        Gateway            Flags               Netif Expire",
        "10.0.0.0/8         192.168.1.1        UGSc                 en0",
    ])
    let (_, _, customNotable) = RouteCollector.classify(entries: custom)
    checkEquals(customNotable.count, 1, "非直连网关路由进入 notable")
    checkEquals(customNotable.first?.destination, "10.0.0.0/8", "notable 目的地址")
}

func testRouteGetDefault() {
    let output = """
      route to: default
    destination: default
           mask: default
        gateway: 192.0.2.1
      interface: en0
          flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
     recvpipe  sendpipe  ssthresh  rtt,msec    rttvar  hopcount      mtu     expire
           0         0         0         0         0         0      1500         0
    """
    guard let checkResult = checkUnwrap(
        RouteParser.parseRouteGetDefault(output.components(separatedBy: "\n")),
        "route get default 可解析"
    ) else { return }
    checkEquals(checkResult.gateway, "192.0.2.1", "默认路由网关")
    checkEquals(checkResult.interface, "en0", "默认路由接口")
    checkEquals(checkResult.mtu, 1500, "MTU")
    check(checkResult.flags?.contains("GATEWAY") == true, "flags 内容")
}

func testIPv6Table() {
    let output = """
    Routing tables

    Internet6:
    Destination                             Gateway                         Flags         Netif Expire
    default                                 fe80::1%en0                     UGcg            en0
    fe80::%lo0/64                           link#1                          UcI             lo0
    """
    let entries = RouteParser.parseIPv6Table(output.components(separatedBy: "\n"))
    checkEquals(entries.count, 2, "IPv6 表行数")
    checkEquals(entries[0].interface, "en0", "IPv6 出接口")
}

// MARK: - lsof / netstat

func testLsofParse() {
    let sample = """
    COMMAND     PID    USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
    WeChat      531 example    9u  IPv6 0x0000000000000001      0t0  TCP [::1]:14013 (LISTEN)
    rapportd    451 example    8u  IPv4 0x0000000000000002      0t0  TCP *:49169 (LISTEN)
    ControlCe   547 example   10u  IPv4 0x0000000000000003      0t0  TCP 127.0.0.1:7000 (LISTEN)
    """
    let rows = LsofParser.parse(sample)
    checkEquals(rows.count, 3, "lsof 行数")
    checkEquals(rows[0].processName, "WeChat", "进程名")
    checkEquals(rows[0].proto, "tcp6", "IPv6 proto")
    checkEquals(rows[0].address, "::1", "IPv6 地址")
    checkEquals(rows[0].port, 14013, "端口")
    checkEquals(rows[1].address, "*", "通配地址")
    checkEquals(rows[2].address, "127.0.0.1", "回环地址")
}

func testNetstatParse() {
    let sample = """
    tcp4       0      0  127.0.0.1.7892        *.*                    LISTEN                 0            0  131072  131072    4200      0 00100 00000006 0000000000000001 00000000 00000900      1      0 000000
    tcp4       0      0  127.0.0.1.30026       *.*                    ESTABLISHED            0            0  131072  131072      0      0 00000 00000000 0000000000000000 00000000 00000000      0      0 000000
    tcp6       0      0  ::1.6311             *.*                    LISTEN                 0            0  131072  131072    4201      0 00180 00000006 0000000000000002 00000000 00000900      1      0 000000
    """
    let rows = NetstatParser.parse(sample)
    checkEquals(rows.count, 2, "仅保留 LISTEN")
    checkEquals(rows[0].port, 7892, "端口")
    checkEquals(rows[0].pid, 4200, "PID 定位（第 11 列）")
    checkEquals(rows[0].address, "127.0.0.1", "地址")
    checkEquals(rows[1].proto, "tcp6", "tcp6")
    checkEquals(rows[1].address, "::1", "IPv6 短地址")

    if let (address, port) = NetstatParser.parseLocalAddress("fe80::1%en0.5353") {
        checkEquals(address, "fe80::1%en0", "zone 地址")
        checkEquals(port, 5353, "zone 端口")
    } else {
        check(false, "zone 地址应可解析")
    }
}

// MARK: - 接口分类

func testInterfaceClassification() {
    let cases: [(String, InterfaceKind)] = [
        ("utun4", .utun), ("ipsec0", .ipsec), ("ppp0", .ppp),
        ("gif0", .gif), ("stf0", .stf), ("bridge100", .bridge),
        ("lo0", .loopback), ("en0", .ethernet), ("ap1", .wifi),
        ("anpi0", .ethernet), ("llw0", .awdl), ("weird0", .unknown("weird0")),
    ]
    for (name, kind) in cases {
        checkEquals(InterfaceClassifier.classify(name: name), kind, "分类 \(name)")
    }
    check((InterfaceClassifier.isVirtual("utun4") && InterfaceClassifier.isVirtual("bridge0")
        && !InterfaceClassifier.isVirtual("en0")), "isVirtual 判定")
}

// MARK: - scutil --nc

func testNCList() {
    let text = """
    Available network connection services in the current set (*=enabled):
    *  (Connected)  IPSec    "Corp VPN"  com.apple.IPSec
      (Disconnected)  PPP  "Legacy"  com.apple.PPP
    """
    let (services, errors) = NCListParser.parse(text)
    checkEquals(errors.count, 0, "nc list 无解析错误")
    checkEquals(services.count, 2, "nc list 服务数")
    checkEquals(services[0].name, "Corp VPN", "服务名")
    checkEquals(services[0].status, "Connected", "状态")
    check(services[0].enabled, "启用标记")
    check(!services[1].enabled, "未启用标记")

    let none = NCListParser.parse("Available network connection services in the current set (*=enabled):\n")
    checkEquals(none.0.count, 0, "空服务")
    checkEquals(none.1.count, 0, "空服务无错误")
}

// MARK: - 进程归因纯函数

func testMergeAndAttribution() {
    let lsof = [
        LsofParser.Parsed(processName: "example-proxy", pid: 4200, proto: "tcp4", address: "127.0.0.1", port: 7892),
    ]
    let netstat = [
        NetstatParser.Parsed(proto: "tcp4", address: "127.0.0.1", port: 7892, pid: 4200),
        NetstatParser.Parsed(proto: "tcp4", address: "0.0.0.0", port: 2222, pid: nil),
        // merge 会查询本机进程路径。使用超出 macOS PID 分配范围的值，确保只拿到 PID。
        NetstatParser.Parsed(proto: "tcp4", address: "0.0.0.0", port: 3333, pid: Int(Int32.max)),
    ]
    let merged = ProcessPortCollector.merge(lsof: lsof, netstat: netstat)
    checkEquals(merged.count, 3, "合并数量")
    // lsof 行带名字 → confirmed
    checkEquals(merged.first { $0.port == 7892 }?.attributionQuality, .confirmed, "lsof 行 confirmed")
    // netstat 独有行只有 PID → partial
    checkEquals(merged.first { $0.port == 3333 }?.attributionQuality, .partial, "netstat 独有 partial")
    checkEquals(merged.first { $0.port == 2222 }?.attributionQuality, .unavailable, "netstat 无 PID 时无法归属")

    let proxy = ProxySnapshot(
        global: ProxySettings(http: nil, https: ProxyEndpoint(host: "127.0.0.1", port: 7892), socks: ProxyEndpoint(host: "127.0.0.1", port: 7892), pacURL: nil, autoDiscoveryEnabled: false, exceptions: []),
        services: []
    )
    let attribution = ProcessPortCollector.computeAttribution(proxy: proxy, listeners: merged)
    checkEquals(attribution.configuredProxyPorts, [7892], "配置端口去重")
    checkEquals(attribution.state, .listening, "归因状态 listening")

    let noneMatch = ProcessPortCollector.computeAttribution(
        proxy: ProxySnapshot(global: ProxySettings(http: nil, https: nil, socks: ProxyEndpoint(host: "127.0.0.1", port: 1111), pacURL: nil, autoDiscoveryEnabled: false, exceptions: []), services: []),
        listeners: merged
    )
    checkEquals(noneMatch.state, .notListening, "无匹配端口 → notListening")
}

func testConservativeDualStack() {
    let own = Int(ProcessInfo.processInfo.processIdentifier)
    typealias L = LsofParser.Parsed
    typealias N = NetstatParser.Parsed
    func named(_ pid: Int?, _ proto: String = "tcp6", _ address: String = "*", _ port: Int = 7892) -> L {
        L(processName: "fixture", pid: pid, proto: proto, address: address, port: port)
    }
    func kernel(_ pid: Int?, _ proto: String = "tcp46", _ address: String = "*", _ port: Int = 7892) -> N {
        N(proto: proto, address: address, port: port, pid: pid)
    }
    let l = named(own), n = kernel(own)
    for address in ["*", "::", "[::]"] {
        let pair = ProcessPortCollector.merge(lsof: [named(own, "tcp6", address)], netstat: [n])
        checkEquals(pair.count, 1, "唯一双栈监听合并")
        checkEquals(pair.first?.proto, "tcp46", "保留双栈能力")
        checkEquals(pair.first?.pid, own, "保留当前 PID")
        checkEquals(pair.first?.attributionQuality, .confirmed, "双栈进程已确认")
        check(pair.first?.executablePath?.hasSuffix("/channelmon-tests") == true, "保留测试进程自身的可执行路径")
        let a = ProcessPortCollector.computeAttribution(proxy: enabledSocks, listeners: pair)
        checkEquals(a.matches.first?.processName, "fixture", "IPv4 代理可看到双栈进程名")
    }
    let cases: [([L], [N], String)] = [
        ([l], [kernel(own + 1)], "不同 PID"),
        ([l], [kernel(own, "tcp46", "*", 7893)], "不同端口"),
        ([l], [kernel(nil)], "缺 netstat PID"),
        ([named(nil)], [n], "缺 lsof PID"),
        ([named(nil)], [kernel(nil)], "双方无 PID"),
        ([named(0)], [kernel(0)], "零 PID"),
        ([named(-1)], [kernel(-1)], "负 PID"),
        ([named(Int.max)], [kernel(Int.max)], "溢出 PID"),
        ([named(own, "tcp6", "*", 0)], [kernel(own, "tcp46", "*", 0)], "无效端口"),
        ([named(own, "tcp4")], [n], "lsof 仅 IPv4"),
        ([named(own, "tcp6", "::1")], [n], "lsof 非通配"),
        ([l], [kernel(own, "tcp46", "::1")], "netstat 非通配"),
        ([named(own, "tcp6", "::1")], [kernel(own, "tcp4", "127.0.0.1")], "独立 IPv4 监听"),
        ([l], [], "仅 tcp6"),
        ([l], [kernel(own, "tcp6")], "缺少双栈证据"),
        ([l, l], [n], "同键 lsof 多候选"),
        ([l], [n, n], "同键 netstat 多候选"),
        ([l], [kernel(own + 1), n], "不同 PID 同键覆盖"),
        ([l], [n, kernel(own, "tcp6")], "存在单栈冲突")
    ]
    for (a, b, reason) in cases {
        let list = ProcessPortCollector.merge(lsof: a, netstat: b)
        check(!list.contains { $0.proto == "tcp46" && $0.processName != nil }, "\(reason) 禁止跨协议合并")
        check(list.contains { $0.proto == a[0].proto && $0.processName == "fixture" }, "\(reason) 原记录仍在")
    }
    let only6 = ProcessPortCollector.merge(lsof: [l], netstat: [])
    checkEquals(ProcessPortCollector.computeAttribution(proxy: enabledSocks, listeners: only6).state,
                .notListening, "普通 tcp6 不覆盖 IPv4")
    let onlyNetstat = ProcessPortCollector.merge(lsof: [], netstat: [n]).first
    checkEquals(onlyNetstat?.attributionQuality, .confirmed, "当前用户进程路径可读")
    check(onlyNetstat?.executablePath?.hasSuffix("/channelmon-tests") == true, "netstat 已确认的路径不丢失")
    check(onlyNetstat?.processName == nil, "不编造 netstat 进程名")
    let invisible = ProcessPortCollector.merge(lsof: [], netstat: [kernel(Int(Int32.max))]).first
    check(invisible?.executablePath == nil && invisible?.attributionQuality == .partial, "不可确认路径仅保留 PID")
}

// MARK: - M1 引擎测试

/// 快照构造辅助（默认一个干净基线形态）
func makeSnapshot(
    capturedAt: Date = Date(),
    interfaces: [NetworkInterface] = [],
    defaultRoute: RouteEntry? = nil,
    virtualInterfaceRoutes: [RouteEntry] = [],
    proxy: ProxySnapshot = .none,
    dns: DNSSnapshot = .none,
    attribution: ProxyAttribution = .none,
    listeners: [ListeningPort] = [],
    errors: [String: CollectionError] = [:]
) -> NetworkSnapshot {
    NetworkSnapshot(
        capturedAt: capturedAt,
        interfaces: interfaces,
        defaultRoute: defaultRoute,
        virtualInterfaceRoutes: virtualInterfaceRoutes,
        proxy: proxy,
        dns: dns,
        listeners: listeners,
        attribution: attribution,
        errors: errors
    )
}

let enabledSocks = ProxySnapshot(
    global: ProxySettings(
        http: nil, https: nil,
        socks: ProxyEndpoint(host: "127.0.0.1", port: 7892),
        pacURL: nil, autoDiscoveryEnabled: false, exceptions: []
    ),
    services: []
)

private func listeningAttribution(port: Int) -> ProxyAttribution {
    ProxyAttribution(
        configuredProxyPorts: [port],
        matches: [ListeningPort(proto: "tcp4", address: "127.0.0.1", port: port, pid: 4200, processName: "example-proxy", executablePath: "/Applications/ExampleProxy.app/Contents/MacOS/example-proxy", attributionQuality: .confirmed)],
        state: .listening
    )
}

private func notListeningAttribution(port: Int) -> ProxyAttribution {
    ProxyAttribution(configuredProxyPorts: [port], matches: [], state: .notListening)
}

func testBaselineEngine() {
    let clean = makeSnapshot(
        interfaces: [NetworkInterface(name: "en0", kind: .ethernet, isUp: true, isRunning: true)],
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0")
    )
    check(BaselineEngine.isClean(clean, against: nil), "干净状态：物理默认路由 + 无代理 + 无归因端口")

    let dirtyProxy = makeSnapshot(
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0"),
        proxy: enabledSocks,
        attribution: notListeningAttribution(port: 7892)
    )
    check(!BaselineEngine.isClean(dirtyProxy, against: nil), "代理启用 → 非干净")

    let dirtyRoute = makeSnapshot(
        interfaces: [NetworkInterface(name: "utun4", kind: .utun, isUp: true, isRunning: true)],
        defaultRoute: RouteEntry(destination: "default", gateway: "172.16.1.93", flags: "UGScg", interface: "utun4")
    )
    check(!BaselineEngine.isClean(dirtyRoute, against: nil), "默认路由指向虚拟接口 → 非干净")

    let baseline = BaselineEngine.build(from: clean)
    check(baseline.virtualInterfaceNames.isEmpty, "干净基线无虚拟接口")
    checkEquals(baseline.defaultRouteInterface, "en0", "基线默认接口")

    // 基线已含 utun0，则 isClean 不因“同集合虚拟接口”判脏
    let baselineWithUtun = Baseline(updatedAt: Date(), virtualInterfaceNames: ["utun0", "utun1", "utun2", "utun3"], defaultRouteInterface: "en0", defaultRouteGateway: "x", notableRouteDestinations: [], dnsServers: [])
    let stillClean = makeSnapshot(
        interfaces: [
            NetworkInterface(name: "en0", kind: .ethernet, isUp: true, isRunning: true),
            NetworkInterface(name: "utun0", kind: .utun, isUp: true, isRunning: true),
        ],
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0")
    )
    check(BaselineEngine.isClean(stillClean, against: baselineWithUtun), "虚拟接口未超出基线 → 仍干净")
    let withNewUtun = makeSnapshot(
        interfaces: [
            NetworkInterface(name: "en0", kind: .ethernet, isUp: true, isRunning: true),
            NetworkInterface(name: "utun9", kind: .utun, isUp: true, isRunning: true),
        ],
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0")
    )
    check(!BaselineEngine.isClean(withNewUtun, against: baselineWithUtun), "新增 utun9 → 非干净")
}

func testDiffFirstCaptureIsEmpty() {
    let current = makeSnapshot(proxy: enabledSocks)
    checkEquals(DiffEngine.diff(previous: nil, current: current).count, 0, "首次采集不产生变化告警")
}

func testDiffProxyAppearDisappear() {
    let prev = makeSnapshot(capturedAt: .init(timeIntervalSince1970: 1000))
    let cur = makeSnapshot(capturedAt: .init(timeIntervalSince1970: 1010), proxy: enabledSocks)

    let diff = DiffEngine.diff(previous: prev, current: cur)
    let appeared = diff.filter { $0.kind == .appeared }
    checkEquals(appeared.count, 1, "代理 appeared 数量")
    checkEquals(appeared.first?.subjectKey, "proxy:global:socks", "代理 subject key")
    checkEquals(appeared.first?.facts["port"], "7892", "代理端口事实")

    let back = makeSnapshot(capturedAt: .init(timeIntervalSince1970: 1020))
    let disappeared = DiffEngine.diff(previous: cur, current: back).filter { $0.kind == .disappeared }
    checkEquals(disappeared.count, 1, "代理 disappeared 数量")
}

func testDiffInterfaceAndRouteAndDNS() {
    let prev = makeSnapshot(
        interfaces: [NetworkInterface(name: "en0", kind: .ethernet, isUp: true, isRunning: true)],
        defaultRoute: RouteEntry(destination: "default", gateway: "10.1.1.1", flags: "UGScg", interface: "en0"),
        dns: DNSSnapshot(globalServers: ["10.1.1.1"])
    )
    let cur = makeSnapshot(
        interfaces: [
            NetworkInterface(name: "en0", kind: .ethernet, isUp: true, isRunning: true),
            NetworkInterface(name: "utun4", kind: .utun, isUp: true, isRunning: true, ipv4: [IPv4AddressInfo(address: "172.16.1.93")]),
        ],
        defaultRoute: RouteEntry(destination: "default", gateway: "172.16.1.93", flags: "UGScg", interface: "utun4"),
        virtualInterfaceRoutes: [RouteEntry(destination: "172.16/22", gateway: "172.16.1.93", flags: "UGSc", interface: "utun4")],
        dns: DNSSnapshot(globalServers: ["10.8.0.1"])
    )

    let diff = DiffEngine.diff(previous: prev, current: cur)
    let keys = diff.map(\.subjectKey)
    check(keys.contains("if:utun4"), "接口出现 diff")
    check(keys.contains("route:default"), "默认路由 diff")
    check(keys.contains("route:172.16/22"), "特定路由 diff")
    check(keys.contains("dns:global"), "DNS diff")
    checkEquals(diff.first { $0.subjectKey == "route:default" }?.kind, .changed, "默认路由 changed")

    // 复原：utun4 消失
    let reverted = makeSnapshot(
        interfaces: [NetworkInterface(name: "en0", kind: .ethernet, isUp: true, isRunning: true)],
        defaultRoute: RouteEntry(destination: "default", gateway: "10.1.1.1", flags: "UGScg", interface: "en0")
    )
    let revertKeys = DiffEngine.diff(previous: cur, current: reverted).map(\.subjectKey)
    check(revertKeys.contains("if:utun4"), "接口消失 diff")
    check(revertKeys.contains("route:default"), "路由恢复 diff")
}

func testEventLifecycle() {
    let t0: TimeInterval = 1000
    let appeared: [NetworkChange] = [
        NetworkChange(contentKind: .proxy, kind: .appeared, subjectKey: "proxy:global:socks", subjectLabel: "SOCKS 代理", facts: ["端口": "7892"])
    ]
    let mutations = EventEngine.apply(changes: appeared, open: [], at: Date(timeIntervalSince1970: t0))
    checkEquals(mutations.count, 1, "appear → 1 事件")
    guard case .start(let event)? = mutations.first else {
        check(false, "应为 start")
        return
    }
    check(event.isOpen, "事件持续中")
    checkEquals(event.subjectKey, "proxy:global:socks", "事件 subject")

    // 持续状态更新（模拟 diff 无变化时的 touch）
    let touched = EventEngine.touch(open: [event], presentKeys: ["proxy:global:socks"], at: Date(timeIntervalSince1970: t0 + 30))
    check(touched[0].lastSeenAt.timeIntervalSince1970 == t0 + 30, "touch 刷新 lastSeen")

    // changed → update
    let changed: [NetworkChange] = [
        NetworkChange(contentKind: .proxy, kind: .changed, subjectKey: "proxy:global:socks", subjectLabel: "SOCKS 代理", facts: ["端口": "7893"], previousFacts: ["端口": "7892"])
    ]
    guard case .update(let updated)? = EventEngine.apply(changes: changed, open: [touched[0]], at: Date(timeIntervalSince1970: t0 + 60)).first else {
        check(false, "应为 update")
        return
    }
    checkEquals(updated.facts["端口"], "7893", "changed 更新 facts")
    checkEquals(updated.previousFacts?["端口"], "7892", "changed 记录前后对照")
    check(updated.isOpen, "changed 不结束事件")

    // disappeared → recover
    let gone: [NetworkChange] = [
        NetworkChange(contentKind: .proxy, kind: .disappeared, subjectKey: "proxy:global:socks", subjectLabel: "SOCKS 代理", facts: ["端口": "7893"])
    ]
    guard case .recover(let recovered)? = EventEngine.apply(changes: gone, open: [updated], at: Date(timeIntervalSince1970: t0 + 90)).first else {
        check(false, "应为 recover")
        return
    }
    check(!recovered.isOpen, "消失 → 恢复")
    checkEquals(recovered.endedAt?.timeIntervalSince1970, t0 + 90, "恢复时间")
}

func testTargetingRules() {
    let t: TimeInterval = 1000
    let cleanBaseline = Baseline(
        updatedAt: Date(timeIntervalSince1970: t), virtualInterfaceNames: ["utun0", "utun1", "utun2", "utun3"],
        defaultRouteInterface: "en0", defaultRouteGateway: "192.168.1.1", notableRouteDestinations: [], dnsServers: ["10.1.1.1"]
    )

    // R-101：代理启用（无监听）
    let s101 = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 5),
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0"),
        proxy: enabledSocks,
        attribution: notListeningAttribution(port: 7892)
    )
    let alerts101 = RuleEngine.evaluate(snapshot: s101, baseline: cleanBaseline, openEvents: [])
    check(alerts101.contains { $0.ruleID == "R-P0-101" }, "R-101 触发：代理启用")
    check(alerts101.contains { $0.ruleID == "R-P0-102" }, "R-102 触发：代理配置残留（端口无监听）")
    check(!alerts101.contains { $0.ruleID == "R-P0-103" }, "R-103 不触发")

    // R-103：监听进程存在
    let s103 = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 6),
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0"),
        proxy: enabledSocks,
        attribution: listeningAttribution(port: 7892)
    )
    let alerts103 = RuleEngine.evaluate(snapshot: s103, baseline: cleanBaseline, openEvents: [])
    check(alerts103.contains { $0.ruleID == "R-P0-103" }, "R-103 触发：归因进程存在")
    check(alerts103.allSatisfy { $0.level == .attention }, "等级恒为 attention")

    // R-104：默认路由指向 utun
    let s104 = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 7),
        defaultRoute: RouteEntry(destination: "default", gateway: "172.16.1.93", flags: "UGScg", interface: "utun4")
    )
    let alerts104 = RuleEngine.evaluate(snapshot: s104, baseline: cleanBaseline, openEvents: [])
    check(alerts104.contains { $0.ruleID == "R-P0-104" }, "R-104 触发：路由指向虚拟接口")

    // R-105：新增 utun4（不在基线）→ 触发；已有 utun0 → 不触发
    let s105 = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 8),
        interfaces: [
            NetworkInterface(name: "utun0", kind: .utun, isUp: true, isRunning: true),
            NetworkInterface(name: "utun4", kind: .utun, isUp: true, isRunning: true, ipv4: [IPv4AddressInfo(address: "172.16.1.93")]),
        ],
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0")
    )
    let alerts105 = RuleEngine.evaluate(snapshot: s105, baseline: cleanBaseline, openEvents: [])
    check(alerts105.contains { $0.ruleID == "R-P0-105" && $0.subjectKey == "if:utun4" }, "R-105 触发：utun4")
    check(!alerts105.contains { $0.subjectKey == "if:utun0" }, "R-105 不触发：utun0 在基线")

    // 无基线时不因默认虚拟接口刷屏
    let sFirstRun = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 9),
        interfaces: [NetworkInterface(name: "utun0", kind: .utun, isUp: true, isRunning: true)],
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0")
    )
    let firstRun = RuleEngine.evaluate(snapshot: sFirstRun, baseline: nil, openEvents: [])
    check(!firstRun.contains { $0.ruleID == "R-P0-105" }, "无基线：不告警默认 utun")

    // R-106：PAC
    let s106 = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 10),
        proxy: ProxySnapshot(global: ProxySettings(http: nil, https: nil, socks: nil, pacURL: "http://127.0.0.1/proxy.pac", autoDiscoveryEnabled: false, exceptions: []), services: [])
    )
    let alerts106 = RuleEngine.evaluate(snapshot: s106, baseline: cleanBaseline, openEvents: [])
    check(alerts106.contains { $0.ruleID == "R-P0-106" }, "R-106 触发：PAC")

    // R-107：DNS 变化，辅助（不改变总体状态）
    let s107 = makeSnapshot(
        capturedAt: Date(timeIntervalSince1970: t + 11),
        defaultRoute: RouteEntry(destination: "default", gateway: "192.168.1.1", flags: "UGScg", interface: "en0"),
        dns: DNSSnapshot(globalServers: ["10.8.0.1"])
    )
    let alerts107 = RuleEngine.evaluate(snapshot: s107, baseline: cleanBaseline, openEvents: [])
    check(alerts107.contains { $0.ruleID == "R-P0-107" && !$0.affectsOverallStatus }, "R-107 触发且仅辅助")
}

func testBannedWordsAndAlertAggregation() {
    // 自动结论文案禁词（免责声明除外）
    for rule in RuleTable.all {
        for word in RuleTable.bannedWords {
            check(!rule.title.contains(word), "规则标题不含禁词：\(rule.id)")
        }
    }

    // 告警聚合：同 rule+subject 不重复创建，消失后解析
    let t: TimeInterval = 1000
    let a1 = Alert(ruleID: "R-P0-103", ruleVersion: 1, level: .attention, title: "代理服务仍在运行", subjectKey: "proxy:global:listening", evidence: [], createdAt: Date(timeIntervalSince1970: t), affectsOverallStatus: true)
    let a1Clone = Alert(ruleID: "R-P0-103", ruleVersion: 1, level: .attention, title: "代理服务仍在运行", subjectKey: "proxy:global:listening", evidence: [], createdAt: Date(timeIntervalSince1970: t + 1), affectsOverallStatus: true)
    let a2 = Alert(ruleID: "R-P0-105", ruleVersion: 1, level: .attention, title: "新增虚拟接口", subjectKey: "if:utun4", evidence: [], createdAt: Date(timeIntervalSince1970: t), affectsOverallStatus: true)

    let (toCreate, toResolve) = AlertEngine.reconcile(current: [a1Clone, a2], open: [a1])
    checkEquals(toCreate.map(\.aggregationKey).sorted(), ["R-P0-105::if:utun4"], "同 key 不重复创建")
    checkEquals(toResolve.count, 0, "仍触发的规则不解析")

    let (_, resolved) = AlertEngine.reconcile(current: [a2], open: [a1, a2])
    checkEquals(resolved.map(\.aggregationKey), ["R-P0-103::proxy:global:listening"], "消失的规则解析告警")
}

func testOverallStatus() {
    let healthy = makeSnapshot()
    checkEquals(OverallStatusEngine.status(snapshot: healthy, openAlerts: []), .normal, "正常")

    let attentionAlert = Alert(ruleID: "R-P0-103", ruleVersion: 1, level: .attention, title: "x", subjectKey: "k", evidence: [], createdAt: Date(), affectsOverallStatus: true)
    checkEquals(OverallStatusEngine.status(snapshot: healthy, openAlerts: [attentionAlert]), .attention, "影响状态告警 → 注意")

    // DNS 辅助告警不影响总体状态
    let dnsAlert = Alert(ruleID: "R-P0-107", ruleVersion: 1, level: .attention, title: "x", subjectKey: "dns:global", evidence: [], createdAt: Date(), affectsOverallStatus: false)
    checkEquals(OverallStatusEngine.status(snapshot: healthy, openAlerts: [dnsAlert]), .normal, "辅助告警不影响状态")

    let broken = makeSnapshot(errors: [CollectorSource.proxy.rawValue: .unavailable(reason: "x")])
    // 旧语义“任一核心错误立即数据不足”按 §2.6 替换：只有连续 3 周期失败才触发；
    // 单次失败经 hasCoreErrors/诊断暴露，不再直接改总体状态（M2-0 Task 3）。
    checkEquals(OverallStatusEngine.status(snapshot: broken, openAlerts: [], coreFailureStreak: 0), .normal, "1 次失败（有兜底数据）不改状态（§2.6）")
    checkEquals(OverallStatusEngine.status(snapshot: broken, openAlerts: [], coreFailureStreak: 1), .normal, "streak 1 不触发数据不足（§2.6）")
    checkEquals(OverallStatusEngine.status(snapshot: broken, openAlerts: [], coreFailureStreak: 3), .dataInsufficient, "连续 3 周期失败 → 数据不足（§2.6）")
    checkEquals(OverallStatusEngine.status(snapshot: healthy, openAlerts: [], coreFailureStreak: 3), .dataInsufficient, "连续 3 周期失败 → 数据不足")
    checkEquals(OverallStatusEngine.status(snapshot: healthy, openAlerts: [], paused: true), .paused, "暂停")
}

func testInMemoryEventStore() throws {
    let store = InMemoryEventStore()
    let item = EventItem(kind: .proxy, subjectKey: "proxy:global:socks", subjectLabel: "SOCKS 代理", startedAt: Date(), lastSeenAt: Date(), facts: ["端口": "7892"])
    try store.insert(item)
    checkEquals(try store.openEvents().count, 1, "open 事件读取")
    checkEquals(try store.allEvents().first?.subjectKey, "proxy:global:socks", "全量读取")

    var recovered = item
    recovered.endedAt = Date()
    try store.update(recovered)
    checkEquals(try store.openEvents().count, 0, "恢复后不再 open")
    checkEquals(try store.allEvents().count, 1, "恢复事件仍保留")

    try store.deleteAll()
    checkEquals(try store.allEvents().count, 0, "删除历史")
}

func testSQLiteStore() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("channelmon-test-\(UUID().uuidString)", isDirectory: true)
    let path = dir.appendingPathComponent("events.sqlite").path
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = try SQLiteEventStore(path: path)

    // 事件往返
    let t: TimeInterval = 1700000000
    var item = EventItem(
        kind: .proxy, subjectKey: "proxy:global:socks", subjectLabel: "SOCKS 代理",
        startedAt: Date(timeIntervalSince1970: t), lastSeenAt: Date(timeIntervalSince1970: t),
        facts: ["端口": "7892"], previousFacts: ["端口": "7893"]
    )
    try store.insert(item)
    checkEquals(try store.openEvents().count, 1, "事件入库,open")
    checkEquals(try store.openEvents()[0].facts["端口"], "7892", "facts JSON 往返")
    checkEquals(try store.openEvents()[0].previousFacts?["端口"], "7893", "detail JSON 往返")
    checkEquals(try store.openEvents()[0].startedAt.timeIntervalSince1970, t, "时间往返")

    // 唯一索引：同一 subject 的第二条 open 事件插入应报错（聚合保证）；此时首个事件仍 open
    let dup = EventItem(
        kind: .proxy, subjectKey: "proxy:global:socks", subjectLabel: "SOCKS 代理",
        startedAt: Date(timeIntervalSince1970: t + 1), lastSeenAt: Date(timeIntervalSince1970: t + 1), facts: [:]
    )
    check((try? store.insert(dup)) == nil, "部分唯一索引阻止重复持续事件")

    // 恢复后 open 消失、历史保留
    item.endedAt = Date(timeIntervalSince1970: t + 10)
    try store.update(item)
    checkEquals(try store.openEvents().count, 0, "update 后非 open")
    checkEquals(try store.allEvents().count, 1, "历史保留")

    // 快照往返
    let snap = makeSnapshot(
        interfaces: [NetworkInterface(name: "utun4", kind: .utun, isUp: true, isRunning: true)],
        defaultRoute: RouteEntry(destination: "default", gateway: "172.16.1.93", flags: "UGScg", interface: "utun4")
    )
    try store.insertSnapshot(snap)
    checkEquals(try store.latestSnapshot()?.interfaces.first?.name, "utun4", "快照往返")

    // 基线往返
    let baseline = Baseline(updatedAt: Date(timeIntervalSince1970: t), virtualInterfaceNames: [], defaultRouteInterface: "en0", defaultRouteGateway: "x", notableRouteDestinations: [], dnsServers: [])
    try store.saveBaseline(baseline)
    checkEquals(try store.loadBaseline()?.defaultRouteInterface, "en0", "基线往返")

    // 告警聚合：持续触发不换 id、保留 created_at
    let a1 = Alert(ruleID: "R-P0-103", ruleVersion: 1, level: .attention, title: "代理服务仍在运行", subjectKey: "proxy:global:listening", evidence: [Evidence(label: "a", value: "1")], createdAt: Date(timeIntervalSince1970: t), affectsOverallStatus: true)
    try store.reconcileAlerts(current: [a1])
    let first = try store.openAlerts()
    checkEquals(first.count, 1, "告警入库 open")
    checkEquals(first[0].alert.id, a1.id, "告警 id 保留")

    let a1Updated = Alert(ruleID: "R-P0-103", ruleVersion: 1, level: .attention, title: "代理服务仍在运行", subjectKey: "proxy:global:listening", evidence: [Evidence(label: "a", value: "2")], createdAt: Date(timeIntervalSince1970: t + 1), affectsOverallStatus: true)
    try store.reconcileAlerts(current: [a1Updated])
    let second = try store.openAlerts()
    checkEquals(second.count, 1, "同 key 不重复")
    checkEquals(second[0].alert.id, a1.id, "持续触发保留原 id")
    checkEquals(second[0].alert.evidence.first?.value, "2", "证据更新")

    // 不再触发 → 解析告警（历史保留）
    try store.reconcileAlerts(current: [])
    checkEquals(try store.openAlerts().count, 0, "未再触发 → 解析")
    let historyCount = try store.allAlertsCount()
    check(historyCount > 0, "已解析告警保留历史")

    // 保留策略：近期事件保留，过期事件清理
    let recentEvent = EventItem(kind: .listener, subjectKey: "listen:tcp4:127.0.0.1:8888", subjectLabel: "监听", startedAt: Date(), lastSeenAt: Date(), facts: [:])
    try store.insert(recentEvent)
    let old = EventItem(kind: .listener, subjectKey: "listen:tcp4:127.0.0.1:9999", subjectLabel: "监听", startedAt: Date(timeIntervalSince1970: 0), lastSeenAt: Date(timeIntervalSince1970: 0), facts: [:])
    try store.insert(old)
    try store.applyRetention(keepHistoryWithin: 1)
    let afterRetention = try store.allEvents()
    check(afterRetention.contains { $0.subjectKey == "listen:tcp4:127.0.0.1:8888" }, "近期事件保留")
    check(!afterRetention.contains { $0.subjectKey == "listen:tcp4:127.0.0.1:9999" }, "过期事件被清理")
}

func testPACPrivacy() throws {
    let credentials = "user:secret"
    let raw = "https://\(credentials)@pac.example:8443/site%20one.pac?token=private#hidden"
    let safe = "https://pac.example:8443/site%20one.pac [redacted]"
    var settings = ProxySettings(from: ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigURLString": raw])
    checkEquals(settings.pacURL, safe, "采集时去掉 PAC 凭据、查询和片段")
    let encoded = try JSONEncoder().encode(settings)
    check(!String(decoding: encoded, as: UTF8.self).contains("secret"), "编码不保留 PAC 密码")
    let decoded = try JSONDecoder().decode(ProxySettings.self, from: encoded)
    checkEquals(decoded.pacURL, safe, "重复解码不改变脱敏标记")
    let old = try JSONSerialization.data(withJSONObject: ["pacURL": raw, "autoDiscoveryEnabled": false, "exceptions": []])
    let restored = try JSONDecoder().decode(ProxySettings.self, from: old)
    checkEquals(restored.pacURL, safe, "旧快照解码时脱敏")
    settings.pacURL = "file:///example.pac"
    checkEquals(settings.pacURL, "file:///example.pac", "保留本地 PAC 路径")
    settings.pacURL = "http://[::1]:8080/config#hidden"
    checkEquals(settings.pacURL, "http://[::1]:8080/config [redacted]", "保留 IPv6 和端口")
    settings.pacURL = "bad?token=private"
    checkEquals(settings.pacURL, "[redacted]", "异常地址不原样输出")
    check(settings.isAnyEnabled, "脱敏不影响启用判断")
}

// MARK: - 执行

testRouteParse()
testRouteGetDefault()
testIPv6Table()
testLsofParse()
testNetstatParse()
testInterfaceClassification()
testNCList()
testMergeAndAttribution()
testConservativeDualStack()
testBaselineEngine()
testDiffFirstCaptureIsEmpty()
testDiffProxyAppearDisappear()
testDiffInterfaceAndRouteAndDNS()
testEventLifecycle()
testTargetingRules()
testBannedWordsAndAlertAggregation()
testOverallStatus()
do {
    try testPACPrivacy()
    try testInMemoryEventStore()
    try testSQLiteStore()
    try testEndpointAttribution()
} catch {
    check(false, "存储测试抛错：\(error)")
}

runCoreAlignmentTests()
runAppFoundationTests()
runStatusPresentationTests()
runNetworkConfigTests()
runEventTimelineTests()
runSettingsTests()

if failureCount > 0 {
    print("\n\(failureCount)/\(checkCount) 用例失败")
    exit(1)
}
print("全部 \(checkCount) 个断言通过 ✅")
