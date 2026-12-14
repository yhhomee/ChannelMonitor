import ChannelMonitorCore
import Foundation
import SQLite3

private func fixtureSQL(_ path: String, _ sql: String) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open(path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
        throw SQLiteEventStore.StoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
    }
}

private func testTimelineRows() throws {
    let store = try SQLiteEventStore(path: makeTempStorePath())
    let t = Date()
    let active = EventItem(kind: .interface, subjectKey: "if:utun5", subjectLabel: "隧道",
                           startedAt: t, lastSeenAt: t, facts: ["名称": "utun5"], ignoredAt: t)
    let recent = EventItem(kind: .proxy, subjectKey: "proxy:service:Wi-Fi:http", subjectLabel: "HTTP",
                           startedAt: t.addingTimeInterval(1), lastSeenAt: t, facts: ["服务": "Wi-Fi"])
    let past = EventItem(kind: .dns, subjectKey: "dns:global", subjectLabel: "DNS",
                         startedAt: t.addingTimeInterval(2), lastSeenAt: t.addingTimeInterval(4),
                         endedAt: t.addingTimeInterval(4), facts: [:], handledAt: t)
    let all = [past, active, recent]
    for event in all { try store.insert(event) }
    checkEquals(EventTimeline.rows(all, kind: nil, filter: .all), [recent, active, past], "持续中置顶，组内开始时间倒序")
    checkEquals(EventTimeline.rows(all, kind: .dns, filter: .active), [], "类型与状态取交集")
    checkEquals(EventTimeline.rows(all, kind: .proxy, filter: .active), [recent], "持续中筛选")
    checkEquals(EventTimeline.rows(all, kind: nil, filter: .ignored), [active], "忽略筛选")
    checkEquals(EventTimeline.rows(all, kind: nil, filter: .handled), [past], "已处理筛选")
    checkEquals(EventTimeline.rows(all, kind: nil, filter: .recovered), [past], "已恢复筛选保留操作")
    checkEquals(active.displayTitle, "隧道 · utun5", "接口名可辨识")
    checkEquals(recent.displayTitle, "HTTP · Wi-Fi", "服务名可辨识")
    checkEquals(try store.latestEvents(limit: -1).count, 0, "负数不应查询全部历史")
    checkEquals(try store.latestEvents(limit: 3).map(\.id), [past.id] + [active.id, recent.id].sorted {
        $0.uuidString < $1.uuidString
    }, "同一采集时间稳定排序")
    var strings = [Copy.timelineTab, Copy.allKinds, Copy.kindFilter, Copy.statusFilter, Copy.emptyTimeline,
                   Copy.noMatches, Copy.readError, Copy.actionError, Copy.retry, Copy.resetFilters, Copy.actionHint,
                   Copy.beforeChange, Copy.latestFacts, Copy.duration, Copy.started, Copy.ended,
                   SQLiteEventStore.StoreError.staleEvent.description]
    strings += ContentKind.allCases.map(\.title) + EventFilter.allCases.map(\.rawValue)
    strings += EventAction.allCases.flatMap { [$0.rawValue, $0.label] }
    for value in strings {
        check(!RuleTable.bannedWords.contains(where: value.contains), "时间线文案扫描：\(value)")
    }
}

private func testProxyLifecycle(_ action: EventAction) throws {
    let path = makeTempStorePath()
    let store = try SQLiteEventStore(path: path)
    func sample(_ port: Int) -> NetworkSnapshot {
        var settings = enabledSocks.global
        settings.socks = ProxyEndpoint(host: "127.0.0.1", port: port)
        return makeSnapshot(proxy: ProxySnapshot(global: settings, services: []),
                            attribution: ProxyAttribution(configuredProxyPorts: [port], matches: [], state: .notListening))
    }
    let first = try Pipeline.run(store: store, snapshot: sample(7892))
    guard let event = checkUnwrap(first.openEvents.first, "首轮代理有可操作事件") else { return }
    checkEquals(first.alertCount, 2, "系统代理和端口归因提醒")
    try store.markEvent(id: event.id, action: action)
    checkEquals(try store.openAlerts().count, 0, "操作立即静默两条关联告警")
    let reopened = try SQLiteEventStore(path: path)
    let later = try Pipeline.run(store: reopened, snapshot: sample(7893))
    checkEquals(later.overallState, "正常", "下一轮不复活")
    checkEquals(later.openEvents.first?.action, action, "重开后保留事件标记")
    checkEquals(later.openEvents.first?.previousFacts?["port"], "7892", "保留前值")
    checkEquals(later.openEvents.first?.facts["port"], "7893", "静默期间证据仍更新")
    let hidden = try reopened.unresolvedAlerts()
    checkEquals(hidden.count, 2, "仍保留未恢复告警")
    checkEquals(Set(hidden.map { $0.alert.id }), Set(first.alerts.map(\.id)), "持续期间不重复创建")
    check(hidden.allSatisfy { action == .ignore ? $0.dismissedAt != nil : $0.handledAt != nil }, "告警标记类型正确")
    check(hidden.allSatisfy { $0.alert.evidence.contains { $0.value.contains("7893") } }, "静默告警证据更新")
    let failed = try Pipeline.run(store: reopened, snapshot: makeSnapshot(errors: ["proxy": .unavailable(reason: "fixture")]))
    checkEquals(failed.openEvents.first?.id, event.id, "重启后采集失败不假恢复")
    checkEquals(try reopened.unresolvedAlerts().count, 2, "采集失败不解除告警抑制")
    _ = try Pipeline.run(store: reopened, snapshot: makeSnapshot())
    checkEquals(try reopened.unresolvedAlerts().count, 0, "条件恢复时关闭静默告警")
    let old = try reopened.allEvents().first
    checkEquals(old?.isOpen, false, "保留已恢复事件")
    checkEquals(old?.action, action, "历史标记不删除")
    let again = try Pipeline.run(store: reopened, snapshot: sample(7892))
    checkEquals(again.overallState, "注意", "恢复后再次触发可提醒")
    check(again.openEvents.first?.id != event.id, "恢复后为新事件")
    checkEquals(try reopened.allAlertsCount(), 4, "两次触发共四条告警")
    check((try? reopened.markEvent(id: event.id, action: action)) == nil, "拒绝过期页面操作")
    checkEquals(try reopened.openAlerts().count, 2, "过期操作不影响新事件")
}

private func testSharedAlerts() throws {
    let store = try SQLiteEventStore(path: makeTempStorePath())
    var mixed = enabledSocks.global
    mixed.pacURL = "file:///example.pac"
    let listener = ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7892, attributionQuality: .confirmed)
    let attribution = ProcessPortCollector.computeAttribution(proxy: enabledSocks, listeners: [listener])
    let initial = try Pipeline.run(store: store, snapshot: makeSnapshot(
        proxy: ProxySnapshot(global: mixed, services: []), attribution: attribution, listeners: [listener]))
    guard let pac = checkUnwrap(initial.openEvents.first { $0.subjectKey.hasSuffix(":pac") }, "PAC 事件"),
          let socks = checkUnwrap(initial.openEvents.first { $0.subjectKey.hasSuffix(":socks") }, "SOCKS 事件") else { return }
    try store.markEvent(id: pac.id, action: .ignore)
    checkEquals(Set(try store.openAlerts().map { $0.alert.ruleID }), ["R-P0-101", "R-P0-103"], "PAC 不连带屏蔽手动代理")
    try store.markEvent(id: socks.id, action: .handle)
    checkEquals(try store.openAlerts().count, 0, "所有相关事件均标记后静默")
    let service = ProxyServiceConfig(serviceID: "s", serviceName: "Wi-Fi", settings: enabledSocks.global, inheritsGlobal: false)
    let next = try Pipeline.run(store: store, snapshot: makeSnapshot(
        proxy: ProxySnapshot(global: mixed, services: [service]), attribution: attribution, listeners: [listener]))
    checkEquals(next.alertCount, 2, "独立服务加入时重新显示共享告警")
    checkEquals(next.openEvents.filter { $0.action == nil }.count, 1, "独立服务没有继承旧标记")
}

private func testExactSubjects() throws {
    let store = try SQLiteEventStore(path: makeTempStorePath())
    let physical = RouteEntry(destination: "default", gateway: "10.0.0.1", flags: "UG", interface: "en0")
    let tunnel = RouteEntry(destination: "default", gateway: "10.1.0.1", flags: "UG", interface: "utun5")
    let dns = DNSSnapshot(globalServers: ["10.0.0.1"])
    _ = try Pipeline.run(store: store, snapshot: makeSnapshot(defaultRoute: physical, dns: dns))
    let baseline = try store.loadBaseline()
    let changed = try Pipeline.run(store: store, snapshot: makeSnapshot(
        interfaces: [NetworkInterface(name: "utun5", kind: .utun, isUp: true, isRunning: true)],
        defaultRoute: tunnel, dns: DNSSnapshot(globalServers: ["10.1.0.1"])))
    checkEquals(changed.alertCount, 3, "默认路由、全局 DNS、虚拟接口均有告警")
    for key in ["route:default", "if:utun5", "dns:global"] {
        guard let event = checkUnwrap(changed.openEvents.first { $0.subjectKey == key }, "存在事件 " + key) else { return }
        try store.markEvent(id: event.id, action: .handle)
        let visible = try store.openAlerts()
        check(!visible.contains { $0.alert.subjectKey == key }, "逐键消除 " + key)
        if key == "route:default" { checkEquals(visible.count, 2, "不影响其他事件") }
    }
    checkEquals(try store.loadBaseline(), baseline, "标记不改变基线")
    let back = try Pipeline.run(store: store, snapshot: makeSnapshot(defaultRoute: physical, dns: dns))
    checkEquals(back.openEventCount, 0, "恢复默认路由与 DNS 时结束变化事件")
    checkEquals(try store.unresolvedAlerts().count, 0, "恢复时结束精确匹配告警")
}

private func testMigrationAndRollback() throws {
    let path = makeTempStorePath()
    try fixtureSQL(path, """
    CREATE TABLE alerts (id TEXT PRIMARY KEY, rule_id TEXT, rule_version INTEGER, level TEXT,
      title TEXT, subject_key TEXT, evidence_json TEXT, created_at REAL, resolved_at REAL, dismissed_at REAL);
    INSERT INTO alerts VALUES ('\(UUID().uuidString)', 'R-P0-104', 1, 'attention', 'fixture',
      'route:default', '[]', 1, NULL, 2);
    """)
    let store = try SQLiteEventStore(path: path)
    checkEquals(try store.unresolvedAlerts().first?.dismissedAt, Date(timeIntervalSince1970: 2), "升级保留旧库忽略记录")
    checkEquals(try store.openAlerts().count, 0, "升级保留静默语义")
    let first = try Pipeline.run(store: store, snapshot: makeSnapshot(proxy: enabledSocks))
    guard let event = first.openEvents.first else { check(false, "事务测试前置事件"); return }
    try fixtureSQL(path, "CREATE TRIGGER fail BEFORE UPDATE ON alerts BEGIN SELECT RAISE(ABORT, 'fixture'); END")
    check((try? store.markEvent(id: event.id, action: .handle)) == nil, "告警写入失败抛错")
    checkEquals(try store.openEvents().first?.action, nil, "事件标记同步回滚")
    checkEquals(try store.openAlerts().count, 1, "原告警仍在")
    check((try? Pipeline.run(store: store, snapshot: makeSnapshot())) == nil, "聚合失败回滚整轮")
    checkEquals(try store.openEvents().first?.id, event.id, "恢复写入未部分提交")
    try fixtureSQL(path, "DROP TRIGGER fail")
    try store.markEvent(id: event.id, action: .handle)
    checkEquals(try store.openAlerts().count, 0, "失败后允许重试")
    try fixtureSQL(path, "UPDATE events SET facts_json = 'bad json'")
    check((try? store.allEvents()) == nil, "损坏的事件证据不能默认为空")
    check((try? store.latestEvents(limit: 1)) == nil, "菜单应区分无事件与读取失败")
}

private func testAttributionRefresh() throws {
    let fake = FakeCapture()
    fake.proxySnapshot = enabledSocks
    var attributed = false
    let session = try MonitorSession(path: makeTempStorePath()) { source, proxy in
        guard source == .processes && attributed else { return fake.call(source, proxy: proxy) }
        let attribution = ProxyAttribution(configuredProxyPorts: [7892], matches: [], state: .notListening)
        return CollectorResult(source: .processes, capturedAt: Date(),
                               value: .processes(ProcessPortSnapshot(listeners: [], attribution: attribution)),
                               errors: [])
    }
    let results = LockedResults()
    session.start { results.append($0) }
    defer { session.stop() }
    _ = session.isRunning  // 等待串行队列的首次采集结束
    checkEquals(results.last?.alertCount, 1, "首轮代理尚无归因")
    attributed = true
    session.endGap()
    checkEquals(results.last?.alertCount, 2, "仅归因更新也要刷新告警")
}

private func testSessionAction() throws {
    let fake = FakeCapture()
    fake.proxySnapshot = enabledSocks
    let session = try MonitorSession(path: makeTempStorePath(), capture: fake.call)
    let results = LockedResults()
    session.start { results.append($0) }
    defer { session.stop() }
    session.pause()
    guard let first = results.last, let event = first.openEvents.first else { check(false, "会话首次结果"); return }
    let snapshotID = try session.store.latestSnapshot()?.id
    try session.markEvent(id: event.id, action: .ignore)
    check(session.isPaused, "标记不改变暂停状态")
    checkEquals(results.last?.overallState, "正常", "立即重算底层状态")
    checkEquals(results.last?.alertCount, 0, "菜单计数刷新")
    checkEquals(results.last?.capturedAt, first.capturedAt, "标记不伪造采样时间")
    checkEquals(try session.store.latestSnapshot()?.id, snapshotID, "标记不生成快照")
    session.resume()
    checkEquals(results.last?.alertCount, 0, "恢复监测也不复活")
}

func runEventTimelineTests() {
    do {
        try testTimelineRows()
        for action in EventAction.allCases { try testProxyLifecycle(action) }
        try testSharedAlerts()
        try testExactSubjects()
        try testMigrationAndRollback()
        try testSessionAction()
        try testAttributionRefresh()
    } catch { check(false, "时间线测试抛错：\(error)") }
}

/// 仅合成接口与监听表，测试不依赖开发机代理或进程。
func testEndpointAttribution() throws {
    let nic = NetworkInterface(name: "en0", kind: .wifi, isUp: true, isRunning: true,
                               ipv4: [IPv4AddressInfo(address: "192.0.2.1", peer: "192.0.2.2")],
                               ipv6: ["2001:db8::1", "fe80::1"])
    func listener(_ address: String, _ family: String = "tcp4", port: Int = 7892) -> ListeningPort {
        ListeningPort(proto: family, address: address, port: port, pid: 7, processName: "fixture", attributionQuality: .confirmed)
    }
    func snapshot(_ host: String, _ listeners: [ListeningPort], other: ProxyEndpoint? = nil,
                  failure: Bool = false) -> NetworkSnapshot {
        var settings = ProxySettings.none
        settings.socks = ProxyEndpoint(host: host, port: 7892)
        var service = ProxySettings.none
        service.http = other
        let proxy = ProxySnapshot(global: settings, services: [
            ProxyServiceConfig(serviceID: "test", serviceName: "fixture", settings: service, inheritsGlobal: false)
        ])
        return makeSnapshot(interfaces: [nic], proxy: proxy,
                            attribution: ProcessPortCollector.computeAttribution(proxy: proxy, listeners: listeners),
                            listeners: listeners, errors: failure ? ["processes": .unavailable(reason: "test")] : [:])
    }
    func rules(_ snap: NetworkSnapshot) -> Set<String> {
        Set(RuleEngine.evaluate(snapshot: snap, baseline: nil, openEvents: []).map(\.ruleID))
    }
    let local = listener("127.0.0.1")
    for remote in ["192.0.2.2", "203.0.113.5", "2001:db8::2", "proxy.example", "127.example.org"] {
        let snap = snapshot(remote, [local, listener("*"), listener("*", "tcp6")])
        checkEquals(snap.attribution.state, .notLocal, "远程或未解析端点不判断监听：\(remote)")
        check(snap.attribution.matches.isEmpty, "本机同端口不能归属给 \(remote)")
        checkEquals(rules(snap), ["R-P0-101"], "远程同端口不报 103")
        checkEquals(rules(snapshot(remote, [])), ["R-P0-101"], "远程无本机监听不报 102")
        check(NetworkConfigPresentation.groups(snapshot: snap, baseline: nil)[5].rows[0].value.contains("不判断监听"),
              "远程地址的界面不声称无监听")
    }
    for (host, hit) in [("127.0.0.1", local), ("127.0.0.2", listener("*")), ("LOCALHOST", local),
                        ("localhost", listener("::1", "tcp6")), ("[::1]", listener("*", "tcp6")),
                        ("0.0.0.0", listener("*")), ("::", listener("::", "tcp6")),
                        ("192.0.2.1", listener("192.0.2.1")), ("2001:db8::1", listener("2001:db8:0::1", "tcp6")),
                        ("fe80::1%en0", listener("fe80::1%en0", "tcp6"))] {
        checkEquals(rules(snapshot(host, [hit])), ["R-P0-101", "R-P0-103"], "本地监听 \(host)")
        checkEquals(rules(snapshot(host, [])), ["R-P0-101", "R-P0-102"], "本地无监听 \(host)")
    }
    checkEquals(snapshot("::1", [listener("*")]).attribution.state, .notListening, "IPv4 通配不匹配 IPv6")
    checkEquals(snapshot("192.0.2.1", [local]).attribution.state, .notListening, "同端口不同地址")
    checkEquals(rules(snapshot("localhost", [], failure: true)), ["R-P0-101"], "采集失败不能判定无监听")
    let failedStore = try SQLiteEventStore(path: makeTempStorePath())
    let original = try Pipeline.run(store: failedStore, snapshot: snapshot("localhost", []))
    let failed = try Pipeline.run(store: failedStore, snapshot: snapshot("localhost", [local], failure: true))
    checkEquals(Set(failed.alerts.map(\.id)), Set(original.alerts.map(\.id)), "进程采集失败不假恢复旧告警")
    let changed = try Pipeline.run(store: failedStore, snapshot: snapshot("proxy.example", [local], failure: true))
    checkEquals(changed.alerts.map(\.ruleID), ["R-P0-101"], "旧的本地告警不得转移到远程地址")
    let remote = snapshot("proxy.example", [local], other: ProxyEndpoint(host: "127.0.0.1", port: 7892))
    checkEquals(rules(remote), ["R-P0-101", "R-P0-103"], "本地与远程混用只对本地归因")
    let old = ProxyAttribution(configuredProxyPorts: [7892], matches: [local], state: .listening)
    let decoded = try JSONDecoder().decode(ProxyAttribution.self, from: JSONEncoder().encode(old))
    check(decoded.endpoints == nil, "旧版归因可解码")
    checkEquals(rules(makeSnapshot(proxy: snapshot("proxy.example", []).proxy, attribution: decoded)),
                ["R-P0-101"], "旧端口归因不能覆盖新代理地址")
    for missing in [ProxyEndpoint(host: "localhost", port: 7893), ProxyEndpoint(host: "192.0.2.1", port: 7892)] {
        let mixed = snapshot("127.0.0.1", [local], other: missing)
        checkEquals(mixed.attribution.state, .mixed, "汇总保留混合状态")
        checkEquals(rules(mixed), ["R-P0-101", "R-P0-102", "R-P0-103"], "部分监听同时提示两类事实")
        let store = try SQLiteEventStore(path: makeTempStorePath())
        let result = try Pipeline.run(store: store, snapshot: mixed)
        let address = "\(missing.host):\(missing.port)"
        for alert in result.alerts where alert.ruleID != "R-P0-101" {
            checkEquals(alert.evidence.contains { $0.value == address }, alert.ruleID == "R-P0-102", "未监听证据不串组")
            checkEquals(alert.evidence.contains { $0.value == "127.0.0.1:7892" }, alert.ruleID == "R-P0-103", "监听证据不串组")
        }
        guard let event = checkUnwrap(result.openEvents.first { $0.subjectKey.hasSuffix(":http") }, "独立服务事件") else { return }
        try store.markEvent(id: event.id, action: .handle)
        checkEquals(Set(try store.openAlerts().map { $0.alert.ruleID }), ["R-P0-101", "R-P0-103"], "仅抑制对应端点告警")
        let recovered = try Pipeline.run(store: store, snapshot: snapshot("127.0.0.1", [local]))
        checkEquals(Set(recovered.alerts.map(\.ruleID)), ["R-P0-101", "R-P0-103"], "配置移除后仍有监听")
        checkEquals(try store.unresolvedAlerts().count, 2, "移除端点后残留告警恢复")
    }
}
