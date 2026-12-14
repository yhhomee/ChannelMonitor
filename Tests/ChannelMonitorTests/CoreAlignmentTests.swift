import ChannelMonitorCore
import Foundation

// M2-0 Core 对齐断言（设计文档 §5.1；规格 §2.6/§3/§6.2/§10）。
// 与 main.swift 的 check/checkEquals 共享；由 main.swift 末尾调用 runCoreAlignmentTests()。

func testCadence() {
    checkEquals(Cadence.interval(for: .proxy, routesQuietFor: 0, hasAttention: false), 30, "Proxy 兜底 30s（§3）")
    checkEquals(Cadence.interval(for: .dns, routesQuietFor: 0, hasAttention: false), 30, "DNS 兜底 30s（§3）")
    checkEquals(Cadence.interval(for: .interfaces, routesQuietFor: 0, hasAttention: false), 10, "Interfaces 10s（§3）")
    checkEquals(Cadence.interval(for: .routes, routesQuietFor: 10, hasAttention: false), 5, "Routes 5s（§3）")
    checkEquals(Cadence.interval(for: .routes, routesQuietFor: 130, hasAttention: false), 15, "Routes 静默≥120s 退避 15s（§3）")
    checkEquals(Cadence.interval(for: .processes, routesQuietFor: 0, hasAttention: false), 10, "Processes 10s（§3）")
    checkEquals(Cadence.interval(for: .processes, routesQuietFor: 0, hasAttention: true), 5, "注意时 Processes 5s（§3）")
    checkEquals(Cadence.scaled(5, scale: 0.2), 1, "缩放")
    checkEquals(Cadence.scaled(5, scale: 0), 0.1, "缩放下限 clamp（防 0 间隔）")
    checkEquals(Cadence.scaled(30, scale: -1), 0.1, "负缩放同样 clamp")
}

func testRouteBackoff() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var tracker = RouteBackoffTracker()
    tracker.recordChange(at: t0)
    checkEquals(tracker.interval(at: t0.addingTimeInterval(60)), 5, "静默 60s → 5s")
    checkEquals(tracker.interval(at: t0.addingTimeInterval(130)), 15, "静默 130s → 15s")
    tracker.recordChange(at: t0.addingTimeInterval(200))
    checkEquals(tracker.interval(at: t0.addingTimeInterval(205)), 5, "变化重置退避")
}

func testFailureTracker() {
    let t = Date(timeIntervalSince1970: 2_000_000)
    var tracker = FailureTracker()
    tracker.recordFailure(.routes, error: .unavailable(reason: "boom"), at: t)
    tracker.recordFailure(.routes, error: .unavailable(reason: "boom"), at: t)
    checkEquals(tracker.consecutiveFailures(.routes), 2, "连续失败计数")
    tracker.recordSuccess(.routes, at: t)
    checkEquals(tracker.consecutiveFailures(.routes), 0, "成功清零")
    checkEquals(tracker.consecutiveFailures(.proxy), 0, "未知源默认 0")

    let diagnostics = tracker.diagnostics()
    checkEquals(diagnostics.count, CollectorSource.allCases.count, "诊断覆盖全部源")
    checkEquals(diagnostics.first { $0.source == .routes }?.lastSuccessAt != nil, true, "记录最近成功时间")
    tracker.recordFailure(.dns, error: .unavailable(reason: "x"), at: t)
    checkEquals(tracker.diagnostics().first { $0.source == .dns }?.consecutiveFailures, 1, "辅助源也跟踪（只进诊断）")
}

func testEffectiveCoreFailureStreak() {
    let t = Date(timeIntervalSince1970: 2_000_000)
    var tracker = FailureTracker()
    checkEquals(tracker.effectiveCoreFailureStreak(availableData: []), 0, "无失败 → 0")
    tracker.recordFailure(.routes, error: .unavailable(reason: "x"), at: t)
    tracker.recordFailure(.routes, error: .unavailable(reason: "x"), at: t)
    checkEquals(tracker.effectiveCoreFailureStreak(availableData: [.routes]), 2, "有兜底数据：1–2 次失败不放大（§2.6）")
    checkEquals(tracker.effectiveCoreFailureStreak(availableData: []), 3, "无兜底数据首次失败立即不足（§10）")
    tracker.recordFailure(.routes, error: .unavailable(reason: "x"), at: t)
    checkEquals(tracker.effectiveCoreFailureStreak(availableData: [.routes]), 3, "第 3 次连续失败 → 3（§2.6）")
    var mixed = FailureTracker()
    for _ in 0..<5 { mixed.recordFailure(.dns, error: .unavailable(reason: "x"), at: t) }
    mixed.recordFailure(.routes, error: .unavailable(reason: "x"), at: t)
    mixed.recordFailure(.routes, error: .unavailable(reason: "x"), at: t)
    checkEquals(mixed.effectiveCoreFailureStreak(availableData: [.dns, .routes]), 2, "dns 失败不计入，取核心源最大值")
}

/// 临时库路径（本文件内共享；测试库不清理也无所谓，在系统临时目录）。
func makeTempStorePath() -> String {
    let dir = NSTemporaryDirectory() + "/m20-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir + "/e.sqlite"
}

func testPipelineStreak() throws {
    let store = try SQLiteEventStore(path: makeTempStorePath())
    // 每轮 Pipeline 用独立快照（真实调用每轮采集都是新 UUID，snapshots.id 唯一）
    let failing1 = makeSnapshot(errors: [CollectorSource.routes.rawValue: .unavailable(reason: "x")])
    let r1 = try Pipeline.run(store: store, snapshot: failing1, coreFailureStreak: 0)
    checkEquals(r1.overallState, "正常", "streak 0 + 核心错误 → 状态不翻（经 hasCoreErrors 暴露）")
    checkEquals(r1.hasCoreErrors, true, "hasCoreErrors 仍然暴露")
    let failing2 = makeSnapshot(errors: [CollectorSource.routes.rawValue: .unavailable(reason: "x")])
    let r2 = try Pipeline.run(store: store, snapshot: failing2, coreFailureStreak: 3)
    checkEquals(r2.overallState, "数据不足", "streak 3 → 数据不足")
}

func testRunningSnapshot() {
    let t = Date(timeIntervalSince1970: 3_000_000)
    var running = RunningSnapshot()
    checkEquals(running.knownSources.isEmpty, true, "初始无数据")

    running.apply(CollectorResult(source: .proxy, capturedAt: t, value: .proxy(enabledSocks), errors: []))
    checkEquals(running.knownSources.contains(.proxy), true, "成功采集记入已知源")
    checkEquals(running.merged(capturedAt: t).proxy.global.socks?.port, 7892, "merged 携带 proxy 数据")

    running.apply(CollectorResult(source: .proxy, capturedAt: t.addingTimeInterval(5), value: .proxy(.none), errors: [.unavailable(reason: "x")]))
    let failed = running.merged(capturedAt: t.addingTimeInterval(5))
    checkEquals(failed.proxy.global.socks?.port, 7892, "失败后保留上次成功数据（§10）")
    checkEquals(failed.errors["proxy"] != nil, true, "失败记入 errors")
    checkEquals(running.knownSources.contains(.proxy), true, "失败不清除已知源")

    running.apply(CollectorResult(source: .proxy, capturedAt: t.addingTimeInterval(10), value: .proxy(.none), errors: []))
    checkEquals(running.merged(capturedAt: t.addingTimeInterval(10)).errors["proxy"] == nil, true, "恢复成功清除错误")
}

private let testNIC = NetworkInterface(name: "en0", kind: .wifi, isUp: true, isRunning: true,
                                       ipv4: [IPv4AddressInfo(address: "192.0.2.10")])

private func testProxy(_ host: String, port: Int = 7892) -> ProxySnapshot {
    var settings = ProxySettings.none
    settings.socks = ProxyEndpoint(host: host, port: port)
    return ProxySnapshot(global: settings, services: [])
}

private func testProcesses(_ proxy: ProxySnapshot, _ listeners: [ListeningPort], failed: Bool) -> CollectorResult {
    // 与实际采集器相同，原始归因还不知道网卡地址。
    let raw = ProcessPortCollector.computeAttribution(proxy: proxy, listeners: listeners)
    return CollectorResult(source: .processes, capturedAt: Date(),
                           value: .processes(ProcessPortSnapshot(listeners: listeners, attribution: raw)),
                           errors: failed ? [.unavailable(reason: "fixture")] : [])
}

private func testRunningAttribution() {
    for host in ["127.0.0.1", "192.0.2.10"] {
        for listening in [true, false] {
            var running = RunningSnapshot()
            let proxy = testProxy(host)
            func update(_ proxy: ProxySnapshot) {
                running.apply(CollectorResult(source: .proxy, capturedAt: Date(), value: .proxy(proxy), errors: []))
            }
            func merged() -> NetworkSnapshot { running.merged(capturedAt: Date()) }
            let listener = ListeningPort(proto: "tcp4", address: host, port: 7892,
                                         pid: 42, processName: "test", attributionQuality: .confirmed)
            update(proxy)
            running.apply(CollectorResult(source: .interfaces, capturedAt: Date(),
                                          value: .interfaces(InterfaceSnapshot(interfaces: [testNIC], vpnServices: [])), errors: []))
            running.apply(testProcesses(proxy, [], failed: true))
            checkEquals(merged().attribution.state, .unavailable, "首次采集失败无可用缓存")
            checkEquals(RuleEngine.evaluate(snapshot: merged(), baseline: nil, openEvents: []).map(\.ruleID),
                        ["R-P0-101"], "首次失败不产生端点提醒")
            running.apply(testProcesses(proxy, listening ? [listener] : [], failed: false))
            let good = merged().attribution
            checkEquals(good.state, listening ? .listening : .notListening, "首次成功归因 \(host)")
            for attempt in 1...3 {
                running.apply(testProcesses(proxy, listening ? [] : [listener], failed: true))
                checkEquals(merged().attribution, good, "第 \(attempt) 次失败保留同一端点和进程证据 \(host)")
                check(merged().errors["processes"] != nil, "保留失败诊断")
            }
            var changedNIC = running
            changedNIC.apply(CollectorResult(source: .interfaces, capturedAt: Date(),
                                             value: .interfaces(InterfaceSnapshot(interfaces: [], vpnServices: [])), errors: []))
            if host == "192.0.2.10" {
                checkEquals(changedNIC.merged(capturedAt: Date()).attribution.state, .notLocal, "失去网卡地址不可复用")
            }
            update(testProxy(host, port: 7893))
            checkEquals(merged().attribution.state, .unavailable, "新端口无历史")
            update(testProxy("proxy.example"))
            checkEquals(merged().attribution.state, .notLocal, "远程同端口不继承旧结果")
            update(proxy)
            checkEquals(merged().attribution.state, .unavailable, "失败期间切回旧端点不可复活旧缓存")
            running.apply(testProcesses(proxy, listening ? [] : [listener], failed: false))
            checkEquals(merged().attribution.state, listening ? .notListening : .listening, "成功后恢复实时监听状态")
            check(merged().errors["processes"] == nil, "成功清除错误")
        }
    }
}

private func testExpiredAttribution() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteEventStore(path: dir.appendingPathComponent("expired.sqlite").path)
    var settings = enabledSocks.global
    settings.http = ProxyEndpoint(host: "192.0.2.10", port: 7893)
    settings.https = ProxyEndpoint(host: "localhost", port: 7894)
    let proxy = ProxySnapshot(global: settings, services: [])
    let listeners = [ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7892, processName: "A", attributionQuality: .confirmed),
                     ListeningPort(proto: "tcp4", address: "127.0.0.1", port: 7894, processName: "B", attributionQuality: .confirmed)]
    let good = makeSnapshot(interfaces: [testNIC], proxy: proxy,
                            attribution: ProcessPortCollector.computeAttribution(proxy: proxy, listeners: listeners),
                            listeners: listeners)
    let first = try Pipeline.run(store: store, snapshot: good)
    checkEquals(Set(first.alerts.map(\.ruleID)), ["R-P0-101", "R-P0-102", "R-P0-103"], "两类端点提醒同时存在")
    try store.applyRetention(.hours24, now: Date().addingTimeInterval(2 * 86400))
    checkEquals(try store.latestSnapshot()?.id, nil, "真实保留策略清除过期快照")
    func failed(_ proxy: ProxySnapshot) throws -> PipelineResult {
        try Pipeline.run(store: store, snapshot: makeSnapshot(interfaces: [testNIC], proxy: proxy,
                                                              errors: ["processes": .unavailable(reason: "fixture")]))
    }
    for _ in 1...3 {
        let retry = try failed(proxy)
        checkEquals(Set(retry.alerts.map(\.id)), Set(first.alerts.map(\.id)), "快照到期后失败不得恢复或重建旧提醒")
        for rule in ["R-P0-102", "R-P0-103"] {
            checkEquals(retry.alerts.first { $0.ruleID == rule }?.evidence,
                        first.alerts.first { $0.ruleID == rule }?.evidence, "保留 \(rule) 证据")
        }
    }
    let limited = try failed(enabledSocks)
    checkEquals(Set(limited.alerts.map(\.ruleID)), ["R-P0-101", "R-P0-103"], "移除未监听端点后解除对应提醒")
    let details = limited.alerts.first { $0.ruleID == "R-P0-103" }?.evidence ?? []
    check(details.contains { $0.value.contains("A(") }, "保留仍配置端点的监听进程")
    check(!details.contains { $0.value.contains("7894") || $0.value.contains("B(") }, "移除共享组的旧端点及关联进程")
    checkEquals(try failed(testProxy("127.0.0.1", port: 9001)).alerts.map(\.ruleID), ["R-P0-101"], "更换端口不继承")
    _ = try Pipeline.run(store: store, snapshot: good)
    try store.applyRetention(.hours24, now: Date().addingTimeInterval(2 * 86400))
    checkEquals(try failed(testProxy("remote.example")).alerts.map(\.ruleID), ["R-P0-101"], "远程同端口不承接失效告警")
    checkEquals(try failed(.none).alertCount, 0, "代理关闭即恢复")
}

private func testSessionAttributionGap() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fake = FakeCapture()
    fake.proxySnapshot = testProxy("192.0.2.10")
    var failing = false
    let listener = ListeningPort(proto: "tcp4", address: "*", port: 7892, pid: 42, processName: "test", attributionQuality: .confirmed)
    let session = try MonitorSession(path: dir.appendingPathComponent("session.sqlite").path, cadenceScale: 100) { source, proxy in
        if source == .interfaces {
            return CollectorResult(source: .interfaces, capturedAt: Date(), value: .interfaces(
                InterfaceSnapshot(interfaces: [testNIC], vpnServices: [])), errors: [])
        }
        if source == .processes { return testProcesses(proxy, [listener], failed: failing) }
        return fake.call(source, proxy: proxy)
    }
    let results = LockedResults()
    session.start { results.append($0) }
    defer { session.stop() }
    session.pause() // 串行队列等待首轮完成，修改测试源时已停止调度
    let old = try session.store.latestSnapshot()?.attribution
    checkEquals(old?.state, .listening, "会话建立本机接口归因")
    try session.store.applyRetention(.hours24, now: Date().addingTimeInterval(2 * 86400))
    failing = true
    session.resume()
    checkEquals(try session.store.latestSnapshot()?.attribution, old, "暂停窗口结束时无库内快照也沿用会话归因")
    session.beginGap(label: ObservationGap.sleepLabel)
    session.endGap()
    checkEquals(try session.store.latestSnapshot()?.attribution, old, "睡眠边界连续失败不丢归因")
    checkEquals(Set(results.last?.alerts.map(\.ruleID) ?? []), ["R-P0-101", "R-P0-103"], "唤醒保留告警")
    session.pause()
    fake.proxySnapshot = testProxy("192.0.2.10", port: 7893)
    session.resume()
    checkEquals(try session.store.latestSnapshot()?.attribution.state, .unavailable, "失败时新端口状态未知")
    checkEquals(results.last?.alerts.map(\.ruleID), ["R-P0-101"], "端口变化清除旧告警")
    session.pause()
    fake.proxySnapshot = testProxy("proxy.example")
    session.resume()
    checkEquals(try session.store.latestSnapshot()?.attribution.state, .notLocal, "会话失败时切换到远程端点")
    checkEquals(results.last?.alerts.map(\.ruleID), ["R-P0-101"], "远程地址无本地端点告警")
    session.pause()
    fake.proxySnapshot = testProxy("192.0.2.10", port: 7893)
    failing = false
    session.resume()
    checkEquals(try session.store.latestSnapshot()?.attribution.state, .notListening, "采集恢复后新端口无监听")
    checkEquals(Set(results.last?.alerts.map(\.ruleID) ?? []), ["R-P0-101", "R-P0-102"], "恢复后重新计算告警")
}

/// en0 物理默认路由 fixture（RouteEntry 实际形参：destination/gateway/flags/interface）。
private func en0Route() -> RouteEntry {
    RouteEntry(destination: "default", gateway: "10.0.0.1", flags: "UGScg", interface: "en0")
}

func testGapAnnotation() throws {
    let store = try SQLiteEventStore(path: makeTempStorePath())
    _ = try Pipeline.run(store: store, snapshot: makeSnapshot(defaultRoute: en0Route()), coreFailureStreak: 0)   // 建基线与基期快照

    let gap = ObservationGap(label: "暂停期间变化", from: Date().addingTimeInterval(-30), to: Date())
    let resumed = try Pipeline.run(store: store, snapshot: makeSnapshot(defaultRoute: en0Route(), proxy: enabledSocks), coreFailureStreak: 0, gap: gap)
    let event = resumed.openEvents.first { $0.subjectKey == "proxy:global:socks" }
    checkEquals(event?.facts["观察窗口"]?.hasPrefix("暂停期间变化（"), true, "恢复轮事件带暂停窗口标注")
    check(event!.startedAt >= gap.to.addingTimeInterval(-1), "时间戳为真实采集时间，不回填窗口起点")

    // 后续更新（无 gap）不得冲掉标注
    let changedPort = ProxySnapshot(global: ProxySettings(http: nil, https: nil, socks: ProxyEndpoint(host: "127.0.0.1", port: 9999), pacURL: nil, autoDiscoveryEnabled: false, exceptions: []), services: [])
    let later = try Pipeline.run(store: store, snapshot: makeSnapshot(defaultRoute: en0Route(), proxy: changedPort), coreFailureStreak: 0)
    checkEquals(later.openEvents.first { $0.subjectKey == "proxy:global:socks" }?.facts["观察窗口"]?.hasPrefix("暂停期间变化（"), true, "后续 facts 更新保留窗口标注")

    // previous 覆盖：diff 对象用传入 previous 而非库内最新（相同 → 无新事件）
    let same = try Pipeline.run(store: store, snapshot: makeSnapshot(defaultRoute: en0Route(), proxy: changedPort), coreFailureStreak: 0, previous: makeSnapshot(defaultRoute: en0Route(), proxy: changedPort))
    checkEquals(same.openEvents.count, later.openEvents.count, "previous 相同 → 无新事件")
}

// MARK: - MonitorSession 集成测试（fake 采集 + 真实计时，节奏 scale 0.2，计时断言留足裕量）

final class FakeCapture {
    var failSources: Set<CollectorSource> = []
    var proxySnapshot: ProxySnapshot = .none
    var calls: [CollectorSource: Int] = [:]
    private let lock = NSLock()

    func call(_ source: CollectorSource, proxy: ProxySnapshot) -> CollectorResult {
        lock.lock(); defer { lock.unlock() }
        calls[source, default: 0] += 1
        let failed = failSources.contains(source)
        let value: SnapshotSection
        switch source {
        case .proxy: value = .proxy(proxySnapshot)
        case .dns: value = .dns(.none)
        case .interfaces: value = .interfaces(InterfaceSnapshot(interfaces: [], vpnServices: []))
        case .routes: value = .routes(.none)
        case .processes: value = .processes(ProcessPortSnapshot(listeners: [], attribution: .none))
        }
        return CollectorResult(source: source, capturedAt: Date(), value: value,
                                errors: failed ? [.unavailable(reason: "fake")] : [])
    }
}

final class LockedResults {
    private let lock = NSLock()
    private var items: [PipelineResult] = []
    func append(_ result: PipelineResult) { lock.lock(); items.append(result); lock.unlock() }
    var last: PipelineResult? { lock.lock(); defer { lock.unlock() }; return items.last }
}

func testSessionFailureModel() throws {
    let fake = FakeCapture()
    let session = try MonitorSession(path: makeTempStorePath(), cadenceScale: 0.2, capture: fake.call)
    let results = LockedResults()
    session.start { results.append($0) }
    Thread.sleep(forTimeInterval: 2)
    check(fake.calls[.routes, default: 0] > fake.calls[.proxy, default: 0], "分节奏生效：routes 采集频次高于 proxy（§3）")
    let routeEventsBefore = try session.store.allEvents().filter { $0.subjectKey.hasPrefix("route") || $0.subjectKey.hasPrefix("if:") }.count

    fake.failSources.insert(.routes)   // 有兜底数据的失败
    Thread.sleep(forTimeInterval: 1.2)
    check(results.last?.overallState != "数据不足", "1 次失败不触发数据不足（§2.6）")
    Thread.sleep(forTimeInterval: 4)
    check(results.last?.overallState == "数据不足", "3 连败后数据不足（§2.6）")
    let routeEventsAfter = try session.store.allEvents().filter { $0.subjectKey.hasPrefix("route") || $0.subjectKey.hasPrefix("if:") }.count
    checkEquals(routeEventsAfter, routeEventsBefore, "失败期间不产生假恢复/消失事件（§6.2）")
    session.stop()
}

func testPauseResumeGap() throws {
    let fake = FakeCapture()
    let session = try MonitorSession(path: makeTempStorePath(), cadenceScale: 0.2, capture: fake.call)
    let results = LockedResults()
    session.start { results.append($0) }
    Thread.sleep(forTimeInterval: 1.5)
    session.pause()
    fake.proxySnapshot = enabledSocks        // 暂停期间系统变化
    Thread.sleep(forTimeInterval: 1.5)
    let eventsDuringPause = try session.store.allEvents()
    checkEquals(eventsDuringPause.isEmpty, true, "暂停期间不产生事件（§9.7）")
    let resumeTime = Date()
    session.resume()
    Thread.sleep(forTimeInterval: 1.5)
    let event = try session.store.allEvents().first { $0.subjectKey == "proxy:global:socks" }
    checkEquals(event?.facts["观察窗口"]?.hasPrefix("暂停期间变化（"), true, "恢复轮带暂停窗口标注")
    check(event!.startedAt >= resumeTime, "事件时间为恢复后真实采集时间")
    session.stop()
}

func testSleepWakeGap() throws {
    let fake = FakeCapture()
    let session = try MonitorSession(path: makeTempStorePath(), cadenceScale: 0.2, capture: fake.call)
    session.start { _ in }
    Thread.sleep(forTimeInterval: 1.5)
    session.beginGap(label: "睡眠期间变化")
    fake.proxySnapshot = enabledSocks
    session.endGap()
    Thread.sleep(forTimeInterval: 1)
    let event = try session.store.allEvents().first { $0.subjectKey == "proxy:global:socks" }
    checkEquals(event?.facts["观察窗口"]?.hasPrefix("睡眠期间变化（"), true, "唤醒补采集标睡眠窗口（§10）")
    session.stop()
}

// 复审 F1：暂停期间睡眠/唤醒——beginGap 不得覆盖暂停窗口，endGap 不得在暂停中采集落库（§9.7）
func testPauseSleepInterleave() throws {
    let fake = FakeCapture()
    let session = try MonitorSession(path: makeTempStorePath(), cadenceScale: 0.2, capture: fake.call)
    session.start { _ in }
    Thread.sleep(forTimeInterval: 1.5)
    session.pause()
    fake.proxySnapshot = enabledSocks
    session.beginGap(label: "睡眠期间变化")   // willSleep 落在暂停中
    session.endGap()                          // didWake 落在暂停中
    Thread.sleep(forTimeInterval: 1)
    checkEquals(try session.store.allEvents().count, 0, "暂停中睡眠/唤醒不产生事件（§9.7）")
    session.resume()
    Thread.sleep(forTimeInterval: 1.5)
    let event = try session.store.allEvents().first { $0.subjectKey == "proxy:global:socks" }
    checkEquals(event?.facts["观察窗口"]?.hasPrefix("暂停期间变化（"), true, "恢复轮保留暂停窗口标注（睡眠通知不覆盖）")
    let countBefore = try session.store.allEvents().count
    session.stop()
    session.endGap()
    checkEquals(try session.store.allEvents().count, countBefore, "停止后的 endGap 不采集不落库")
}

// 复审 F2：窗口开着时 timer 轮不得先跑 pipeline（恢复事件会丢失窗口标注，设计 §5.3）
func testRecoverDuringGapAnnotated() throws {
    let fake = FakeCapture()
    let session = try MonitorSession(path: makeTempStorePath(), cadenceScale: 0.1, capture: fake.call)
    session.start { _ in }
    Thread.sleep(forTimeInterval: 0.5)
    fake.proxySnapshot = enabledSocks
    Thread.sleep(forTimeInterval: 3.5)   // proxy timer（3s）建 open 事件
    session.beginGap(label: "睡眠期间变化")
    fake.proxySnapshot = .none           // 睡眠期间代理关闭
    Thread.sleep(forTimeInterval: 4)     // 窗口内 proxy timer 到期：不得先落未标注的恢复
    session.endGap()
    Thread.sleep(forTimeInterval: 1.2)
    let event = try session.store.allEvents().first { $0.subjectKey == "proxy:global:socks" }
    check(event?.endedAt != nil, "代理事件已恢复")
    checkEquals(event?.facts["观察窗口"]?.hasPrefix("睡眠期间变化（"), true, "恢复事件带睡眠窗口标注（§5.3）")
    session.stop()
}

func runCoreAlignmentTests() {
    testCadence()
    testRouteBackoff()
    testFailureTracker()
    testEffectiveCoreFailureStreak()
    testRunningSnapshot()
    testRunningAttribution()
    do {
        try testExpiredAttribution()
        try testSessionAttributionGap()
    } catch {
        check(false, "端点归因回归抛错：\(error)")
    }
    do {
        try testGapAnnotation()
    } catch {
        check(false, "观察窗口测试抛错：\(error)")
    }
    do {
        try testPipelineStreak()
    } catch {
        check(false, "Pipeline streak 测试抛错：\(error)")
    }
    do {
        try testSessionFailureModel()
        try testPauseResumeGap()
        try testSleepWakeGap()
    } catch {
        check(false, "MonitorSession 集成测试抛错：\(error)")
    }
    do {
        try testPauseSleepInterleave()
        try testRecoverDuringGapAnnotated()
    } catch {
        check(false, "复审修复测试抛错：\(error)")
    }
}
