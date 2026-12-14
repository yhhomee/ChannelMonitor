import ChannelMonitorCore
import Foundation
import SQLite3

// M2-1 Task 1：存储与路径 Core 加固（busy_timeout · StorePaths · latestEvents；设计 §5.2/§5.7）。
// 与 main.swift 的 check/checkEquals 共享；由 main.swift 末尾调用 runAppFoundationTests()。

func testStorePaths() {
    unsetenv("CHANNELMON_DB_PATH")
    let def = StorePaths.defaultDatabasePath()
    check(def.hasSuffix("Library/Application Support/ChannelMonitor/events.sqlite"), "默认库路径（设计 §5.2）")
    checkEquals(StorePaths.resolvedDatabasePath(), def, "未设环境变量 → 默认路径")
    setenv("CHANNELMON_DB_PATH", "/tmp/cm-override.sqlite", 1)
    checkEquals(StorePaths.resolvedDatabasePath(), "/tmp/cm-override.sqlite", "环境变量覆盖（设计 §5.7）")
    setenv("CHANNELMON_DB_PATH", "", 1)
    checkEquals(StorePaths.resolvedDatabasePath(), def, "空串环境变量回落默认（不污染真实历史）")
    unsetenv("CHANNELMON_DB_PATH")
}

func testBusyTimeout() throws {
    let path = NSTemporaryDirectory() + "cm-busy-\(UUID().uuidString).sqlite"
    defer { try? FileManager.default.removeItem(atPath: path) }
    let store = try SQLiteEventStore(path: path)
    // 第二个连接持有写锁 0.3s：无 busy_timeout 时 store 写入会立即 SQLITE_BUSY 失败
    var lock: OpaquePointer?
    sqlite3_open_v2(path, &lock, SQLITE_OPEN_READWRITE, nil)
    let group = DispatchGroup()
    group.enter()
    defer { group.wait(); sqlite3_close(lock) }
    sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil)
    DispatchQueue.global().async {
        Thread.sleep(forTimeInterval: 0.3)
        sqlite3_exec(lock, "COMMIT", nil, nil, nil)
        group.leave()
    }
    let event = EventItem(kind: .listener, subjectKey: "listen:tcp4:127.0.0.1:7777", subjectLabel: "监听", startedAt: Date(), lastSeenAt: Date(), facts: [:])
    let start = Date()
    try store.insert(event)   // 不抛错 = busy_timeout 生效
    check(Date().timeIntervalSince(start) > 0.2, "busy_timeout=2000 使写入等待锁释放（§5.2）")
    checkEquals(try store.allEvents().count, 1, "锁释放后写入成功")
}

func testLatestEvents() throws {
    let path = NSTemporaryDirectory() + "cm-latest-\(UUID().uuidString).sqlite"
    defer { try? FileManager.default.removeItem(atPath: path) }
    let store = try SQLiteEventStore(path: path)
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    for (i, port) in ["1111", "2222", "3333"].enumerated() {
        try store.insert(EventItem(kind: .listener, subjectKey: "listen:tcp4:127.0.0.1:\(port)", subjectLabel: "监听", startedAt: t0, lastSeenAt: t0.addingTimeInterval(Double(i)), facts: [:]))
    }
    let latest = try store.latestEvents(limit: 2)
    checkEquals(latest.count, 2, "limit 生效")
    checkEquals(latest.first?.subjectKey, "listen:tcp4:127.0.0.1:3333", "倒序：最新在前")
}

// M2-1 Task 3 复审：系统 sqlite 为 multi-thread 模式，同一连接不可被多线程并发使用，store 内部串行化访问。
// 竞态无法确定性复现：本测试只证明 store 在真实跨线程争用下不抛错、不崩溃且数据完整。
func testStoreCrossThread() throws {
    let path = NSTemporaryDirectory() + "cm-xthread-\(UUID().uuidString).sqlite"
    let store = try SQLiteEventStore(path: path)
    defer {
        // store 可能存活到 defer 之后：连同 WAL 附属文件一并清理，避免残留
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    final class WriterOutcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Error?
        func record(_ error: Error) {
            lock.lock()
            stored = error
            lock.unlock()
        }
        func read() -> Error? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }
    let outcome = WriterOutcome()
    let group = DispatchGroup()
    group.enter()
    Thread.detachNewThread {
        do {
            for i in 0..<200 {
                try store.insert(EventItem(kind: .listener, subjectKey: "listen:tcp4:127.0.0.1:\(i)", subjectLabel: "监听", startedAt: Date(), lastSeenAt: Date(), facts: [:]))
            }
        } catch {
            outcome.record(error)
        }
        group.leave()
    }

    // 读侧任何抛错都直接冒泡到 runAppFoundationTests 的 do/catch 记为失败
    while group.wait(timeout: .now()) != .success {
        _ = try store.latestEvents(limit: 5)
        _ = try store.allEvents()
    }
    check(outcome.read() == nil, "后台线程 200 次插入无抛错")
    checkEquals(try store.allEvents().count, 200, "跨线程争用后 200 条事件完整落库")
}

// M2-1 终审：打开失败须报告真实原因（失败时 db 仍为 nil，sqlite3_errmsg(nil) 恒为 "out of memory"）。
// 库路径放在普通文件之下：目录“已存在”不触发建目录，sqlite 必然打不开，且与运行用户权限无关。
func testOpenFailureMessage() {
    let root = NSTemporaryDirectory() + "cm-open-fail-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: root) }
    do {
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let blocker = root + "/blocker"
        check(FileManager.default.createFile(atPath: blocker, contents: Data()), "构造阻断用普通文件")
        let path = blocker + "/events.sqlite"
        do {
            _ = try SQLiteEventStore(path: path)
            check(false, "普通文件之下的库路径应打开失败")
        } catch {
            let message = "\(error)"
            check(!message.isEmpty, "打开失败信息非空")
            check(!message.contains("out of memory"), "打开失败信息不含无关的 out of memory：\(message)")
            check(message.contains("unable to open database file"), "打开失败信息反映真实原因：\(message)")
        }
    } catch {
        check(false, "testOpenFailureMessage 准备阶段抛错：\(error)")
    }
}

// M2-1 Task 2：MonitorIndicator 五态映射与观察窗口标签常量（设计 §5.3/§5.4）。

func testMonitorIndicator() {
    checkEquals(MonitorIndicator.resolve(isMonitoring: false, isPaused: false, overallState: nil), .notMonitoring, "未监测优先")
    checkEquals(MonitorIndicator.resolve(isMonitoring: true, isPaused: true, overallState: .normal), .paused, "暂停优先于总体状态")
    checkEquals(MonitorIndicator.resolve(isMonitoring: true, isPaused: false, overallState: .normal), .normal, "正常")
    checkEquals(MonitorIndicator.resolve(isMonitoring: true, isPaused: false, overallState: .attention), .attention, "注意")
    checkEquals(MonitorIndicator.resolve(isMonitoring: true, isPaused: false, overallState: .dataInsufficient), .dataInsufficient, "数据不足")
    checkEquals(MonitorIndicator.resolve(isMonitoring: true, isPaused: false, overallState: nil), .dataInsufficient, "首轮结果未到 → 数据不足")
    // 五态文案与图标 verbatim（设计 §5.4）
    checkEquals(MonitorIndicator.normal.label, "正常", "正常文案")
    checkEquals(MonitorIndicator.attention.label, "注意", "注意文案")
    checkEquals(MonitorIndicator.dataInsufficient.label, "数据不足", "数据不足文案")
    checkEquals(MonitorIndicator.paused.label, "已暂停", "已暂停文案")
    checkEquals(MonitorIndicator.notMonitoring.label, "未开始监测", "未监测文案")
    checkEquals(MonitorIndicator.normal.symbolName, "checkmark.shield", "正常图标")
    checkEquals(MonitorIndicator.attention.symbolName, "exclamationmark.shield", "注意图标")
    checkEquals(MonitorIndicator.dataInsufficient.symbolName, "questionmark.circle", "数据不足图标")
    checkEquals(MonitorIndicator.paused.symbolName, "pause.circle", "已暂停图标")
    checkEquals(MonitorIndicator.notMonitoring.symbolName, "circle.dashed", "未监测图标")
}

func testGapLabelsAndUserReadable() {
    checkEquals(ObservationGap.pauseLabel, "暂停期间变化", "暂停窗口标签（设计 §5.3）")
    checkEquals(ObservationGap.sleepLabel, "睡眠期间变化", "睡眠窗口标签（设计 §5.3）")
    for state in [OverallState.normal, .attention, .dataInsufficient, .paused] {
        checkEquals(OverallState(userReadable: state.userReadable), state, "userReadable 还原枚举")
    }
    check(OverallState(userReadable: "高风险") == nil, "未知文案返回 nil")
}

/// 落库失败后：带错误标志、告警不丢、状态不翻"正常"（§10）。
private func dropEventsTable(_ path: String) {
    var db: OpaquePointer?
    sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil)
    defer { sqlite3_close(db) }
    sqlite3_exec(db, "DROP TABLE events;", nil, nil, nil)
}

func testPersistenceFailureKeepsAlerts() throws {
    let path = makeTempStorePath()
    let fake = FakeCapture()
    fake.proxySnapshot = ProxySnapshot(
        global: ProxySettings(http: nil, https: nil, socks: ProxyEndpoint(host: "127.0.0.1", port: 7892),
                              pacURL: nil, autoDiscoveryEnabled: false, exceptions: []),
        services: []
    )
    let session = try MonitorSession(path: path, cadenceScale: 0.2, capture: fake.call)
    let results = LockedResults()
    session.start { results.append($0) }
    Thread.sleep(forTimeInterval: 1.5)
    guard let before = results.last else { check(false, "首轮结果已到"); return }
    check(before.persistenceError == nil, "成功轮不带落库错误")
    check(before.alertCount >= 1, "前置：代理开启时有告警")
    let alertIDs = before.alerts.map(\.id)

    dropEventsTable(path)
    fake.proxySnapshot = ProxySnapshot(
        global: ProxySettings(http: nil, https: nil, socks: ProxyEndpoint(host: "127.0.0.1", port: 7893),
                              pacURL: nil, autoDiscoveryEnabled: false, exceptions: []),
        services: []
    )
    session.endGap()   // 立即全量采集并走一轮 pipeline（内容已变化）
    Thread.sleep(forTimeInterval: 1)
    guard let failed = results.last, failed.persistenceError != nil else { check(false, "失败轮结果已到"); return }
    check(failed.persistenceError != nil, "落库失败轮带 persistenceError")
    checkEquals(failed.alerts.map(\.id), alertIDs, "落库失败时保留上次已知告警")
    checkEquals(failed.alertCount, before.alertCount, "告警数不被清零")
    checkEquals(failed.overallState, "注意", "有已知告警时状态保持注意（§10）")
    session.stop()
}

func testPersistenceFailureWithoutAlerts() throws {
    let path = makeTempStorePath()
    let fake = FakeCapture()
    let session = try MonitorSession(path: path, cadenceScale: 0.2, capture: fake.call)
    let results = LockedResults()
    session.start { results.append($0) }
    Thread.sleep(forTimeInterval: 1.5)
    checkEquals(results.last?.overallState, "正常", "前置：干净首轮为正常")

    dropEventsTable(path)
    fake.proxySnapshot = ProxySnapshot(
        global: ProxySettings(http: nil, https: nil, socks: ProxyEndpoint(host: "127.0.0.1", port: 7892),
                              pacURL: nil, autoDiscoveryEnabled: false, exceptions: []),
        services: []
    )
    session.endGap()
    Thread.sleep(forTimeInterval: 1)
    guard let failed = results.last else { check(false, "失败轮结果已到"); return }
    check(failed.persistenceError != nil, "落库失败轮带 persistenceError")
    checkEquals(failed.overallState, "数据不足", "无已知告警的落库失败不得显示为正常（§10）")
    checkEquals(failed.alertCount, 0, "无已知告警")
    session.stop()
}

func testMonitorIndicatorExtraCombinations() {
    checkEquals(MonitorIndicator.resolve(isMonitoring: false, isPaused: true, overallState: .attention), .notMonitoring, "未监测优先于暂停")
    checkEquals(MonitorIndicator.resolve(isMonitoring: true, isPaused: false, overallState: .paused), .paused, "总体状态为已暂停时映射为已暂停")
}

func runAppFoundationTests() {
    testStorePaths()
    do { try testBusyTimeout() } catch { check(false, "busy_timeout 测试抛错：\(error)") }
    do { try testLatestEvents() } catch { check(false, "latestEvents 测试抛错：\(error)") }
    do { try testStoreCrossThread() } catch { check(false, "跨线程争用测试抛错：\(error)") }
    testOpenFailureMessage()
    testMonitorIndicator()
    testGapLabelsAndUserReadable()
    do { try testPersistenceFailureKeepsAlerts() } catch { check(false, "落库失败保留告警测试抛错：\(error)") }
    do { try testPersistenceFailureWithoutAlerts() } catch { check(false, "落库失败无告警测试抛错：\(error)") }
    testMonitorIndicatorExtraCombinations()
}
