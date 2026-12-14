import ChannelMonitorCore
import Foundation
import SQLite3

private func testPreferences() {
    let name = "ChannelMonitorTests." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: name) else { check(false, "测试偏好"); return }
    defer { defaults.removePersistentDomain(forName: name) }
    let settings = MonitorSettings(defaults: defaults)
    check(!settings.consented && !settings.enabled, "默认禁用，等待同意")
    checkEquals(settings.retention, .days7, "默认保留 7 天")
    check(!settings.topNavigation, "默认使用侧边栏")
    checkEquals(settings.appearance, .system, "外观默认跟随系统")
    check(settings.showInDock, "已有用户与新安装默认显示 Dock 图标")
    settings.showInDock = false
    settings.appearance = .dark
    settings.topNavigation = true
    settings.enabled = true
    settings.retention = .none
    check((defaults.persistentDomain(forName: name) ?? [:]).isEmpty, "同意前没有偏好写入")
    defaults.set(true, forKey: "CMMonitoringEnabled")
    check(!settings.enabled, "单独的开关不能绕过引导")
    settings.accept()
    check(settings.consented && settings.enabled, "开始监测同时保存引导与开关")
    for mode in [AppAppearance.dark, .light, .system] {
        settings.appearance = mode
        checkEquals(MonitorSettings(defaults: defaults).appearance, mode, "外观偏好可恢复：\(mode.title)")
    }
    defaults.set("invalid", forKey: "CMAppearance")
    checkEquals(settings.appearance, .system, "未知外观回退到跟随系统")
    settings.enabled = false
    settings.retention = .days30
    settings.topNavigation = true
    let reopened = MonitorSettings(defaults: defaults)
    check(reopened.topNavigation, "重新启动保留顶部导航")
    reopened.topNavigation = false
    check(!settings.topNavigation, "切回侧边栏后保存布局")
    reopened.accept()
    check(reopened.consented && !reopened.enabled, "重复同意不覆盖主动关闭的开关")
    checkEquals(reopened.retention, .days30, "保留策略可恢复")
    defaults.set("invalid", forKey: "CMRetentionPolicy")
    checkEquals(reopened.retention, .days7, "未知保留策略回退")
    settings.appearance = .dark
    settings.topNavigation = true
    settings.showInDock = false
    check(!MonitorSettings(defaults: defaults).showInDock, "隐藏 Dock 图标后可跨启动保留")
    settings.reset()
    check(settings.showInDock, "重置后默认显示 Dock 图标")
    check(!settings.consented && !settings.enabled && !settings.topNavigation &&
          settings.appearance == .system && settings.retention == .days7, "恢复首次启动偏好")
    check((defaults.persistentDomain(forName: name) ?? [:]).isEmpty, "清除应用偏好键")
}

private func sql(_ path: String, _ sql: String) throws -> Int {
    var db: OpaquePointer?
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt); sqlite3_close(db) }
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw SQLiteEventStore.StoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
    }
    switch sqlite3_step(stmt) {
    case SQLITE_ROW: return Int(sqlite3_column_int64(stmt, 0))
    case SQLITE_DONE: return 0
    default: throw SQLiteEventStore.StoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
    }
}

private func testDatabaseSize() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let path = folder.appendingPathComponent("events.sqlite").path
    defer { try? files.removeItem(at: folder) }
    checkEquals(try StorePaths.databaseSize(at: path), 0, "未建库时缓存大小为零")
    check(!files.fileExists(atPath: folder.path), "查询大小不创建目录")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    for (suffix, count) in [("", 100), ("-wal", 20), ("-shm", 8), ("-journal", 5), (".backup", 500)] {
        try Data(repeating: 0, count: count).write(to: URL(fileURLWithPath: path + suffix))
    }
    let inventory = StorePaths.inventory(at: path, preferencesDomain: UUID().uuidString)
    checkEquals(inventory.count, 5, "四个数据库文件及应用偏好")
    checkEquals(inventory.last?.status, .missing, "不存在的偏好文件")
    checkEquals(try StorePaths.totalSize(inventory), 133, "清单总大小")
    checkEquals(try StorePaths.databaseSize(at: path), 133, "只合计主库与 SQLite 辅助文件")
    try files.removeItem(atPath: path + "-wal")
    checkEquals(try StorePaths.databaseSize(at: path), 113, "日志移除后更新大小")
}

private func testFactoryReset() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let path = folder.appendingPathComponent("events.sqlite").path
    defer { try? fm.removeItem(at: folder) }
    try SQLiteEventStore.removeForReset(at: path)
    check(!fm.fileExists(atPath: folder.path), "无库重置不建目录")
    do {
        let store = try SQLiteEventStore(path: path)
        try store.saveBaseline(BaselineEngine.build(from: makeSnapshot()))
        _ = try Pipeline.run(store: store, snapshot: makeSnapshot(proxy: enabledSocks))
        check((try? SQLiteEventStore.removeForReset(at: path)) == nil, "拒绝删除占用中的 WAL 库")
        let preserved = try store.loadBaseline() != nil && !store.allEvents().isEmpty
        check(preserved, "失败时保留基线和历史")
    }
    let backup = URL(fileURLWithPath: path + ".backup")
    try Data("keep".utf8).write(to: backup)
    let link = path + ".link"
    try fm.createSymbolicLink(atPath: link, withDestinationPath: path)
    check((try? SQLiteEventStore.removeForReset(at: link)) == nil, "拒绝经符号链接重置")
    try SQLiteEventStore.removeForReset(at: path)
    check(StorePaths.databaseFiles(at: path).allSatisfy { $0.status == .missing }, "移除数据库及日志")
    checkEquals(try Data(contentsOf: backup), Data("keep".utf8), "不影响同目录其他文件")
    check((try? SQLiteEventStore.removeForReset(at: backup.path)) == nil, "拒绝无关文件")
    check(fm.fileExists(atPath: backup.path), "拒绝后文件仍在")
    try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
    check((try? SQLiteEventStore.removeForReset(at: path)) == nil, "拒绝目录")
}

private func testAgeAndCount() throws {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    for (policy, days) in [(RetentionPolicy.hours24, 1), (.days7, 7), (.days30, 30)] {
        let store = try SQLiteEventStore(path: makeTempStorePath())
        let cutoff = now.addingTimeInterval(-Double(days * 86400))
        let old = cutoff.addingTimeInterval(-1)
        for (index, date) in [old, cutoff, now].enumerated() {
            try store.insert(EventItem(kind: .dns, subjectKey: "e\(index)", subjectLabel: "DNS",
                                       startedAt: old, lastSeenAt: date, endedAt: date, facts: [:]))
            try store.insertSnapshot(makeSnapshot(capturedAt: date))
            _ = try sql(store.path, "INSERT INTO collection_errors(at,source,error_json) VALUES (\(date.timeIntervalSince1970),'dns','{}')")
            _ = try sql(store.path, """
                INSERT INTO alerts VALUES ('\(UUID().uuidString)', 'R-P0-107', 1, 'attention', 'DNS',
                    'dns:global', '[]', 1, \(date.timeIntervalSince1970), NULL, NULL)
                """)
        }
        try store.insert(EventItem(kind: .dns, subjectKey: "active", subjectLabel: "DNS",
                                   startedAt: old, lastSeenAt: old, facts: [:], ignoredAt: old))
        try store.applyRetention(policy, now: now)
        checkEquals(Set(try store.allEvents().map(\.subjectKey)), ["active","e1","e2"], "过期边界与长期持续事件")
        checkEquals(try store.allAlertsCount(), 2, "按恢复时间清理告警")
        checkEquals(try sql(store.path, "SELECT count(*) FROM snapshots"), 2, "按时间清理快照")
        checkEquals(try sql(store.path, "SELECT count(*) FROM collection_errors"), 2, "按时间清理错误")
    }
    let store = try SQLiteEventStore(path: makeTempStorePath())
    for _ in 0..<501 { try store.insertSnapshot(makeSnapshot(capturedAt: now)) }
    let lastID = try store.latestSnapshot()?.id
    try store.applyRetention(.days7, now: now)
    checkEquals(try sql(store.path, "SELECT count(*) FROM snapshots"), 500, "同一时间戳也严格限制 500 条")
    try store.applyRetention(.none, now: now)
    checkEquals(try sql(store.path, "SELECT count(*) FROM snapshots"), 1, "不保存历史只保留一条")
    checkEquals(try store.latestSnapshot()?.id, lastID, "同时间戳保留最后写入快照")
}

private func testExpiredSnapshotRecovery() throws {
    let store = try SQLiteEventStore(path: makeTempStorePath())
    let before = try Pipeline.run(store: store, snapshot: makeSnapshot(proxy: enabledSocks))
    let later = Date().addingTimeInterval(2 * 86_400)
    try store.applyRetention(.hours24, now: later)
    checkEquals(try store.latestSnapshot()?.id, nil, "快照已过期")
    checkEquals(try store.openEvents().count, 1, "长期持续事件仍存在")
    let failed = try Pipeline.run(store: store, snapshot: makeSnapshot(capturedAt: later,
        errors: ["proxy": .unavailable(reason: "fixture")]))
    checkEquals(failed.openEvents.first?.id, before.openEvents.first?.id, "无快照时失败不关闭事件")
    checkEquals(failed.alerts.first?.id, before.alerts.first?.id, "无快照时失败不解除告警")
    let recovered = try Pipeline.run(store: store, snapshot: makeSnapshot(capturedAt: later.addingTimeInterval(1)))
    checkEquals(recovered.openEventCount, 0, "异常后首次成功可确认恢复")
    checkEquals(recovered.alertCount, 0, "对应告警随恢复清除")
    var tracker = FailureTracker()
    tracker.recordFailure(.dns, error: .unavailable(reason: "fixture"), at: later)
    tracker.recordSuccess(.dns, at: later.addingTimeInterval(1))
    let item = tracker.diagnostics().first { $0.source == .dns }
    checkEquals(item?.consecutiveFailures, 0, "成功后连续失败计数清零")
    checkEquals(item?.lastError, .unavailable(reason: "fixture"), "诊断保留本次会话最近错误")
}

private func testCurrentOnly() throws {
    let path = makeTempStorePath()
    let store = try SQLiteEventStore(path: path)
    let initial = makeSnapshot(defaultRoute: RouteEntry(destination: "default", gateway: "10.0.0.1", flags: "UG", interface: "en0"))
    _ = try Pipeline.run(store: store, snapshot: initial)
    let baseline = try store.loadBaseline()
    let active = try Pipeline.run(store: store, snapshot: makeSnapshot(proxy: enabledSocks), retention: .none)
    guard let event = checkUnwrap(active.openEvents.first, "不保存历史也能查看当前事件") else { return }
    try store.markEvent(id: event.id, action: .ignore)
    _ = try Pipeline.run(store: store, snapshot: makeSnapshot(proxy: enabledSocks), retention: .none)
    checkEquals(try store.openAlerts().count, 0, "忽略标记仍生效")
    checkEquals(try store.unresolvedAlerts().count, 1, "未恢复告警保留")
    checkEquals(try store.openEvents().first?.action, .ignore, "当前事件保留操作")
    _ = try Pipeline.run(store: store, snapshot: makeSnapshot(), retention: .none)
    checkEquals(try store.allEvents().count, 0, "恢复后事件即清理")
    checkEquals(try store.allAlertsCount(), 0, "恢复后告警即清理")
    checkEquals(try sql(path, "SELECT count(*) FROM snapshots"), 1, "静态策略每轮生效")
    _ = try Pipeline.run(store: store, snapshot: makeSnapshot(proxy: enabledSocks))
    _ = try sql(path, "INSERT INTO collection_errors(at,source,error_json) VALUES (1,'proxy','{}')")
    _ = try sql(path, "CREATE TRIGGER fail BEFORE DELETE ON alerts BEGIN SELECT RAISE(ABORT, 'fixture'); END")
    check((try? store.deleteAll()) == nil, "失败必须抛错")
    checkEquals(try store.openEvents().count, 1, "删除告警失败回滚事件删除")
    _ = try sql(path, "DROP TRIGGER fail")
    try store.deleteAll()
    for table in ["events", "alerts", "snapshots", "collection_errors"] {
        checkEquals(try sql(path, "SELECT count(*) FROM " + table), 0, "删除 " + table)
    }
    checkEquals(try sql(path, "PRAGMA freelist_count"), 0, "删除后压缩")
    checkEquals(try store.loadBaseline(), baseline, "保留网络基线")
}

private func testSessionMaintenance() throws {
    let fake = FakeCapture()
    fake.proxySnapshot = enabledSocks
    let session = try MonitorSession(path: makeTempStorePath(), capture: fake.call)
    let results = LockedResults()
    session.start { results.append($0) }
    defer { session.stop() }
    session.pause()
    guard let original = checkUnwrap(results.last?.openEvents.first?.id, "启动时已有代理事件") else { return }
    try session.updateRetention(.none)
    try session.deleteHistory()
    check(session.isPaused, "清空历史不自动恢复")
    checkEquals(try session.store.allEvents().count, 0, "暂停中立即清空")
    checkEquals(try session.store.latestSnapshot()?.id, nil, "暂停中不补采集")
    session.resume()
    guard let new = checkUnwrap(results.last?.openEvents.first, "恢复后重新观察当前配置") else { return }
    check(new.id != original, "不复用已删除的事件")
    checkEquals(new.facts["观察窗口"], nil, "不沿用已删除的边界快照")
    session.pause()
    fake.proxySnapshot = .none
    session.resume()
    checkEquals(try session.store.allEvents().count, 0, "切换后的策略随监测生效")
}

func runSettingsTests() {
    testPreferences()
    let texts = [
        Copy.settingsTab, Copy.settingsMenu, Copy.welcome, Copy.begin, Copy.learnMore, Copy.less,
        Copy.scope, Copy.limits, Copy.privacy, Copy.localOnly, Copy.details, Copy.controls,
        Copy.retentionIntro, Copy.location, Copy.monitor, Copy.monitorHelp, Copy.history,
        Copy.appearance, Copy.cacheSize, Copy.showInFinder, Copy.useSidebar, Copy.useTopNavigation,
        Copy.retention, Copy.retentionHelp, Copy.currentOnly, Copy.shorten, Copy.shortenHelp,
        Copy.apply, Copy.deleteHistory, Copy.deleteTitle, Copy.deleteHelp, Copy.cancel, Copy.deleted,
        Copy.maintenanceError, Copy.diagnostics, Copy.lastSuccess, Copy.noSuccess, Copy.failures,
        Copy.lastError, Copy.noError, Copy.stopped, Copy.startError, Copy.retryStart,
        Copy.pause, Copy.resume, Copy.collecting, Copy.markedActive, Copy.review, Copy.partial,
        Copy.snapshotTitle, Copy.proxyTitle, Copy.routeTitle, Copy.baselineTitle, Copy.established,
        Copy.missing, Copy.on, Copy.off, Copy.unknown, Copy.moreEvents, Copy.alertsTitle, Copy.auxiliary,
        Copy.timelineHint, Copy.dataScope, Copy.localStorage, Copy.controlTitle, Copy.expanded,
        Copy.collapsed, Copy.expandAll, Copy.collapseAll
    ] + RetentionPolicy.allCases.map(\.title) + AppAppearance.allCases.map(\.title)
    for text in texts { check(!RuleTable.bannedWords.contains(where: text.contains), "设置文案扫描：\(text)") }
    do {
        try testDatabaseSize()
        try testFactoryReset()
        try testAgeAndCount()
        try testExpiredSnapshotRecovery()
        try testCurrentOnly()
        try testSessionMaintenance()
    } catch { check(false, "设置测试抛错：\(error)") }
}
