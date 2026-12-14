import Foundation
import SQLite3
import Darwin

// 实施规格书 §5.2：SQLite 事件存储（系统 sqlite3 C API，ADR-5/6）。
// 存储位置默认 `~/Library/Application Support/ChannelMonitor/events.sqlite`，
// 目录 0700 / 文件 0600（§9 隐私）。WAL + 外键。

public struct StoredAlert: Sendable, Equatable {
    public let alert: Alert
    public var resolvedAt: Date?
    public var dismissedAt: Date?
    public var handledAt: Date?

    public init(alert: Alert, resolvedAt: Date? = nil, dismissedAt: Date? = nil, handledAt: Date? = nil) {
        self.alert = alert
        self.resolvedAt = resolvedAt
        self.dismissedAt = dismissedAt
        self.handledAt = handledAt
    }
}

public final class SQLiteEventStore {
    // 系统 sqlite 为 multi-thread 模式：同一连接不可跨线程并发使用，所有 db 访问经此锁串行化；
    // 同一事务会调用多个带锁的存储方法，因此使用递归锁。
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?
    public let path: String
    private let encoder = JSONEncoder()

    public init(path: String) throws {
        self.path = path
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        // 只在新建目录时设置 0700；已存在的目录（如用户指定 /tmp）不得改权限（§9 隐私要求仅针对自家存储目录）
        if !FileManager.default.fileExists(atPath: directory) {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: nil)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            // 失败时 db 仍为 nil，sqlite3_errmsg(nil) 恒为 "out of memory"：须查实际传给 open 的句柄，并关闭它
            defer { sqlite3_close(handle) }
            throw StoreError.openFailed(path: path, message: String(cString: sqlite3_errmsg(handle)))
        }
        db = handle
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA busy_timeout = 2000;")
        // 数据库文件固定 0600（§9 隐私；写入的是自家目录内文件，权限变更安全）
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try transaction { try createSchemaIfNeeded() }
    }

    // 重置时不能使用常规初始化器。它会创建空库、补表，导致无法辨认无关文件。
    private init(existing path: String) throws {
        self.path = path
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            defer { sqlite3_close(handle) }
            throw StoreError.openFailed(path: path, message: String(cString: sqlite3_errmsg(handle)))
        }
        db = handle
    }

    /// 仅在应用已停止监测、释放常规连接后调用。SQLite 自行收拢日志，绝不递归删除目录。
    public static func removeForReset(at path: String) throws {
        let files = StorePaths.databaseFiles(at: path)
        if files.allSatisfy({ $0.status == .missing }) { return }
        var original = stat()
        guard case .present = files[0].status,
              !files.contains(where: { $0.status == .unreadable }),
              lstat(path, &original) == 0, original.st_nlink == 1 else {
            throw StoreError.stepFailed("数据库或辅助文件异常，请先检查文件位置。")
        }
        let store = try SQLiteEventStore(existing: path)
        try store.prepareRemoval()
        var current = stat()
        guard lstat(path, &current) == 0, current.st_ino == original.st_ino, current.st_dev == original.st_dev,
              StorePaths.databaseFiles(at: path).dropFirst().allSatisfy({
                  $0.status == .missing || $0.path == path + "-shm"
              }) else {
            throw StoreError.stepFailed("数据库已变化或仍有日志文件，请退出其他实例后重试。")
        }
        // macOS SQLite 切到 DELETE 后可能保留共享内存索引，不能用 removeItem 递归删除。
        let shm = path + "-shm"
        var index = stat()
        if lstat(shm, &index) == 0 {
            guard (index.st_mode & S_IFMT) == S_IFREG, index.st_nlink == 1,
                  index.st_size % 32768 == 0, unlink(shm) == 0 else {
                throw StoreError.stepFailed("无法安全移除数据库共享内存索引。")
            }
        } else if errno != ENOENT { throw CocoaError(.fileReadUnknown) }
        guard unlink(path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func prepareRemoval() throws {
        let tables = try prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT GLOB 'sqlite_*'")
        var names = Set<String>()
        do {
            defer { finalize(tables) }
            while try step(tables) == SQLITE_ROW {
                if let name = columnString(tables, index: 0) { names.insert(name) }
            }
        }
        guard names == ["events", "alerts", "snapshots", "baseline", "collection_errors"] else {
            throw StoreError.stepFailed("文件不是独立的 ChannelMonitor 数据库，未删除。")
        }
        // WAL 切换到回滚日志需要独占访问，有其他实例占用时停止。
        let mode = try prepare("PRAGMA journal_mode = DELETE")
        do {
            defer { finalize(mode) }
            guard try step(mode) == SQLITE_ROW, columnString(mode, index: 0) == "delete" else {
                throw StoreError.stepFailed("无法独占数据库，请关闭其他实例。")
            }
        }
        try execute("BEGIN EXCLUSIVE; COMMIT;")
        guard sqlite3_close(db) == SQLITE_OK else { throw StoreError.stepFailed("数据库仍在使用。") }
        db = nil
    }

    deinit {
        lock.lock()
        defer { lock.unlock() }
        if let db { sqlite3_close(db) }
    }

    public enum StoreError: Error, CustomStringConvertible {
        case openFailed(path: String, message: String)
        case stepFailed(String)
        case bindFailed(String)
        case decodeFailed(String)
        case compactionFailed(String)
        case staleEvent
        case noOpenDB

        public var description: String {
            switch self {
            case .openFailed(let path, let message): return "打开数据库失败 \(path): \(message)"
            case .stepFailed(let m): return "SQL 执行失败: \(m)"
            case .bindFailed(let m): return "参数绑定失败: \(m)"
            case .decodeFailed(let m): return "数据解码失败: \(m)"
            case .compactionFailed(let reason): return "历史已删除，数据库压缩失败：\(reason)"
            case .staleEvent: return "事件已恢复、已被标记或已删除，请重新加载"
            case .noOpenDB: return "数据库未打开"
            }
        }
    }

    /// 将读、决策、写作为一个整体串行化，避免 CLI 和 App 同时更新时覆盖用户标记。
    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if sqlite3_get_autocommit(db) == 0 { return try body() }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: - Schema

    private func createSchemaIfNeeded() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS events (
            id            TEXT PRIMARY KEY NOT NULL,
            kind          TEXT NOT NULL,
            subject_key   TEXT NOT NULL,
            subject_label TEXT NOT NULL,
            started_at    REAL NOT NULL,
            last_seen_at  REAL NOT NULL,
            ended_at      REAL,
            facts_json    TEXT NOT NULL,
            detail_json   TEXT,
            ignored_at    REAL,
            handled_at    REAL
        );
        CREATE UNIQUE INDEX IF NOT EXISTS idx_events_open ON events(subject_key) WHERE ended_at IS NULL;
        CREATE INDEX IF NOT EXISTS idx_events_time ON events(started_at DESC);

        CREATE INDEX IF NOT EXISTS idx_events_recent ON events(last_seen_at DESC, id);

        CREATE TABLE IF NOT EXISTS snapshots (
            id            TEXT PRIMARY KEY NOT NULL,
            captured_at   REAL NOT NULL,
            payload_json  BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_snapshots_time ON snapshots(captured_at);

        CREATE TABLE IF NOT EXISTS alerts (
            id            TEXT PRIMARY KEY NOT NULL,
            rule_id       TEXT NOT NULL,
            rule_version  INTEGER NOT NULL,
            level         TEXT NOT NULL,
            title         TEXT NOT NULL,
            subject_key   TEXT NOT NULL,
            evidence_json TEXT NOT NULL,
            created_at    REAL NOT NULL,
            resolved_at   REAL,
            dismissed_at  REAL,
            handled_at    REAL
        );
        CREATE INDEX IF NOT EXISTS idx_alerts_open ON alerts(rule_id, subject_key) WHERE resolved_at IS NULL AND dismissed_at IS NULL;

        CREATE TABLE IF NOT EXISTS baseline (
            id            INTEGER PRIMARY KEY CHECK (id = 1),
            updated_at    REAL NOT NULL,
            payload_json  TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS collection_errors (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            at           REAL NOT NULL,
            source       TEXT NOT NULL,
            error_json   TEXT NOT NULL
        );
        """)
        let check = try prepare("SELECT 1 FROM pragma_table_info('alerts') WHERE name = 'handled_at'")
        defer { finalize(check) }
        if try step(check) == SQLITE_DONE {
            try execute("ALTER TABLE alerts ADD COLUMN handled_at REAL")
        }
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw StoreError.noOpenDB }
        var errmsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errmsg) != SQLITE_OK {
            let message = errmsg.map { String(cString: $0) } ?? "未知"
            sqlite3_free(errmsg)
            throw StoreError.stepFailed(message)
        }
    }

    // MARK: - 工具（绑定 / 读取）

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw StoreError.noOpenDB }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    @discardableResult
    private func step(_ stmt: OpaquePointer) throws -> Int32 {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            let message = String(cString: sqlite3_errmsg(db))
            throw StoreError.stepFailed(message)
        }
        return rc
    }

    private func finalize(_ stmt: OpaquePointer) {
        sqlite3_finalize(stmt)
    }

    private func bind(_ stmt: OpaquePointer, index: Int, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, Int32(index), value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, Int32(index))
        }
    }

    private func bind(_ stmt: OpaquePointer, index: Int, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, Int32(index), value)
        } else {
            sqlite3_bind_null(stmt, Int32(index))
        }
    }

    private func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let cChar = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cChar)
    }

    private func columnDouble(_ stmt: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    private func columnInt(_ stmt: OpaquePointer, index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    // MARK: - 事件（EventStore 协议）

    private func encode(_ dict: [String: String]?) throws -> String? {
        guard let dict, !dict.isEmpty else { return nil }
        return String(data: try encoder.encode(dict), encoding: .utf8)
    }

    private func decodeFacts(_ json: String?) throws -> [String: String] {
        guard let json, let data = json.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { throw StoreError.decodeFailed("事件证据格式无效") }
        return dict
    }

    /// limit 非 nil 时作为第 1 个参数绑定（SQL 中写作 `LIMIT ?`）。
    private func selectEvents(_ sql: String, limit: Int? = nil) throws -> [EventItem] {
        let stmt = try prepare(sql)
        defer { finalize(stmt) }
        if let limit { sqlite3_bind_int64(stmt, 1, Int64(limit)) }

        var results: [EventItem] = []
        while try step(stmt) == SQLITE_ROW {
            guard let idString = columnString(stmt, index: 0),
                  let id = UUID(uuidString: idString),
                  let kindRaw = columnString(stmt, index: 1),
                  let kind = ContentKind(rawValue: kindRaw),
                  let subjectKey = columnString(stmt, index: 2),
                  let subjectLabel = columnString(stmt, index: 3),
                  let startedAt = columnDouble(stmt, index: 4),
                  let lastSeenAt = columnDouble(stmt, index: 5)
            else { throw StoreError.decodeFailed("记录字段无效") }

            results.append(EventItem(
                id: id,
                kind: kind,
                subjectKey: subjectKey,
                subjectLabel: subjectLabel,
                startedAt: Date(timeIntervalSince1970: startedAt),
                lastSeenAt: Date(timeIntervalSince1970: lastSeenAt),
                endedAt: columnDouble(stmt, index: 6).map { Date(timeIntervalSince1970: $0) },
                facts: try decodeFacts(columnString(stmt, index: 7)),
                previousFacts: try columnString(stmt, index: 8).map(decodeFacts),
                ignoredAt: columnDouble(stmt, index: 9).map { Date(timeIntervalSince1970: $0) },
                handledAt: columnDouble(stmt, index: 10).map { Date(timeIntervalSince1970: $0) }
            ))
        }
        return results
    }
}

// MARK: - EventStore 协议

extension SQLiteEventStore: EventStore {
    private static let insertEventSQL = """
    INSERT INTO events
        (id, kind, subject_key, subject_label, started_at, last_seen_at, ended_at, facts_json, detail_json, ignored_at, handled_at)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """

    /// 新事件。严格 INSERT：由部分唯一索引（subject_key WHERE ended_at IS NULL）拦截重复持续事件。
    public func insert(_ event: EventItem) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare(Self.insertEventSQL)
        defer { finalize(stmt) }
        let detail = event.previousFacts.flatMap { try? encode($0) }
        bind(stmt, index: 1, value: event.id.uuidString)
        bind(stmt, index: 2, value: event.kind.rawValue)
        bind(stmt, index: 3, value: event.subjectKey)
        bind(stmt, index: 4, value: event.subjectLabel)
        bind(stmt, index: 5, value: event.startedAt.timeIntervalSince1970)
        bind(stmt, index: 6, value: event.lastSeenAt.timeIntervalSince1970)
        bind(stmt, index: 7, value: event.endedAt?.timeIntervalSince1970)
        bind(stmt, index: 8, value: try encode(event.facts) ?? "{}")
        bind(stmt, index: 9, value: detail)
        bind(stmt, index: 10, value: event.ignoredAt?.timeIntervalSince1970)
        bind(stmt, index: 11, value: event.handledAt?.timeIntervalSince1970)
        try step(stmt)
    }

    /// 更新事件（同 id 覆盖）。事件生命周期由 EventEngine 驱动，此处只按 id 落库。
    public func update(_ event: EventItem) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("""
        UPDATE events SET
            kind = ?, subject_key = ?, subject_label = ?, started_at = ?, last_seen_at = ?,
            ended_at = ?, facts_json = ?, detail_json = ?, ignored_at = ?, handled_at = ?
        WHERE id = ?
        """)
        defer { finalize(stmt) }
        let detail = event.previousFacts.flatMap { try? encode($0) }
        bind(stmt, index: 1, value: event.kind.rawValue)
        bind(stmt, index: 2, value: event.subjectKey)
        bind(stmt, index: 3, value: event.subjectLabel)
        bind(stmt, index: 4, value: event.startedAt.timeIntervalSince1970)
        bind(stmt, index: 5, value: event.lastSeenAt.timeIntervalSince1970)
        bind(stmt, index: 6, value: event.endedAt?.timeIntervalSince1970)
        bind(stmt, index: 7, value: try encode(event.facts) ?? "{}")
        bind(stmt, index: 8, value: detail)
        bind(stmt, index: 9, value: event.ignoredAt?.timeIntervalSince1970)
        bind(stmt, index: 10, value: event.handledAt?.timeIntervalSince1970)
        bind(stmt, index: 11, value: event.id.uuidString)
        try step(stmt)
    }

    public func openEvents() throws -> [EventItem] {
        lock.lock()
        defer { lock.unlock() }
        return try selectEvents("""
        SELECT id, kind, subject_key, subject_label, started_at, last_seen_at, ended_at, facts_json, detail_json, ignored_at, handled_at
        FROM events WHERE ended_at IS NULL
        ORDER BY started_at, id
        """)
    }

    public func allEvents() throws -> [EventItem] {
        lock.lock()
        defer { lock.unlock() }
        return try selectEvents("""
        SELECT id, kind, subject_key, subject_label, started_at, last_seen_at, ended_at, facts_json, detail_json, ignored_at, handled_at
        FROM events ORDER BY started_at DESC, id
        """)
    }

    /// 最近事件（按 last_seen_at 倒序，最新在前）：菜单“最近事件摘要”与时间线数据源。
    public func latestEvents(limit: Int) throws -> [EventItem] {
        lock.lock()
        defer { lock.unlock() }
        return try selectEvents("""
        SELECT id, kind, subject_key, subject_label, started_at, last_seen_at, ended_at, facts_json, detail_json, ignored_at, handled_at
        FROM events ORDER BY last_seen_at DESC, id LIMIT ?
        """, limit: max(0, limit))
    }

    public func deleteAll() throws {
        lock.lock()
        defer { lock.unlock() }
        try transaction {
            try execute("""
            DELETE FROM events;
            DELETE FROM alerts;
            DELETE FROM snapshots;
            DELETE FROM collection_errors;
            """)
        }
        // VACUUM 不能在事务内执行。失败时记录已删除，调用方必须同步清空缓存。
        do { try execute("VACUUM;") }
        catch { throw StoreError.compactionFailed(String(describing: error)) }
    }

    public func applyRetention(_ policy: RetentionPolicy, now: Date = Date()) throws {
        try transaction {
            if policy == .none {
                try execute("""
                DELETE FROM events WHERE ended_at IS NOT NULL;
                DELETE FROM alerts WHERE resolved_at IS NOT NULL;
                DELETE FROM collection_errors;
                DELETE FROM snapshots WHERE rowid NOT IN (
                    SELECT rowid FROM snapshots ORDER BY captured_at DESC, rowid DESC LIMIT 1
                );
                """)
            } else {
                try applyRetention(keepHistoryWithin: policy.days, keepOpenEvents: true, now: now)
            }
        }
    }

    /// 以事件结束和告警恢复时间计算保留期。按 rowid 打破时间戳相同的快照之间的平局。
    public func applyRetention(keepHistoryWithin dayCount: Int? = 7, maxSnapshots: Int = 500,
                               keepOpenEvents: Bool = false, now: Date = Date()) throws {
        try transaction {
            if let dayCount {
                let cutoff = now.timeIntervalSince1970 - Double(max(0, dayCount)) * 86_400
                let timestamp = keepOpenEvents ? "ended_at" : "COALESCE(ended_at, last_seen_at)"
                try execute("""
                DELETE FROM events WHERE \(timestamp) < \(cutoff);
                DELETE FROM alerts WHERE resolved_at < \(cutoff);
                DELETE FROM collection_errors WHERE at < \(cutoff);
                DELETE FROM snapshots WHERE captured_at < \(cutoff);
                """)
            }
            try execute("""
            DELETE FROM snapshots WHERE rowid IN (
                SELECT rowid FROM snapshots ORDER BY captured_at DESC, rowid DESC
                LIMIT -1 OFFSET \(max(0, maxSnapshots))
            );
            """)
        }
    }
}

// MARK: - 快照

extension SQLiteEventStore {
    public func insertSnapshot(_ snapshot: NetworkSnapshot) throws {
        lock.lock()
        defer { lock.unlock() }
        let payload = try encoder.encode(snapshot)
        let stmt = try prepare("INSERT INTO snapshots (id, captured_at, payload_json) VALUES (?, ?, ?)")
        defer { finalize(stmt) }
        bind(stmt, index: 1, value: snapshot.id.uuidString)
        bind(stmt, index: 2, value: snapshot.capturedAt.timeIntervalSince1970)
        _ = payload.withUnsafeBytes { buffer in
            sqlite3_bind_blob(stmt, 3, buffer.baseAddress, Int32(payload.count), SQLITE_TRANSIENT)
        }
        try step(stmt)
    }

    public func latestSnapshot() throws -> NetworkSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("""
        SELECT id, captured_at, payload_json FROM snapshots ORDER BY captured_at DESC, rowid DESC LIMIT 1
        """)
        defer { finalize(stmt) }
        guard try step(stmt) == SQLITE_ROW else { return nil }
        guard let payload = sqlite3_column_blob(stmt, 2) else { return nil }
        let length = Int(sqlite3_column_bytes(stmt, 2))
        guard length > 0 else { return nil }
        let data = Data(bytes: payload, count: length)
        return try JSONDecoder().decode(NetworkSnapshot.self, from: data)
    }
}

// MARK: - 基线

extension SQLiteEventStore {
    public func loadBaseline() throws -> Baseline? {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("SELECT payload_json FROM baseline WHERE id = 1")
        defer { finalize(stmt) }
        guard try step(stmt) == SQLITE_ROW,
              let json = columnString(stmt, index: 0),
              let data = json.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(Baseline.self, from: data)
    }

    public func saveBaseline(_ baseline: Baseline) throws {
        lock.lock()
        defer { lock.unlock() }
        let payload = String(data: try encoder.encode(baseline), encoding: .utf8) ?? "{}"
        let stmt = try prepare("INSERT OR REPLACE INTO baseline (id, updated_at, payload_json) VALUES (1, ?, ?)")
        defer { finalize(stmt) }
        bind(stmt, index: 1, value: baseline.updatedAt.timeIntervalSince1970)
        bind(stmt, index: 2, value: payload)
        try step(stmt)
    }
}

// MARK: - 告警

extension SQLiteEventStore {
    /// 面向状态页和菜单的告警。聚合必须使用包含已标记告警的全集。
    public func openAlerts() throws -> [StoredAlert] {
        try unresolvedAlerts().filter { $0.dismissedAt == nil && $0.handledAt == nil }
    }

    public func unresolvedAlerts() throws -> [StoredAlert] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("""
        SELECT id, rule_id, rule_version, level, title, subject_key, evidence_json, created_at,
               resolved_at, dismissed_at, handled_at
        FROM alerts WHERE resolved_at IS NULL
        ORDER BY created_at
        """)
        defer { finalize(stmt) }

        var results: [StoredAlert] = []
        while try step(stmt) == SQLITE_ROW {
            guard let idString = columnString(stmt, index: 0),
                  let id = UUID(uuidString: idString),
                  let ruleID = columnString(stmt, index: 1),
                  let levelRaw = columnString(stmt, index: 3),
                  let level = Severity(rawValue: levelRaw),
                  let title = columnString(stmt, index: 4),
                  let subjectKey = columnString(stmt, index: 5),
                  let createdRaw = columnDouble(stmt, index: 7)
            else { throw StoreError.decodeFailed("记录字段无效") }

            let evidence = decodeEvidence(columnString(stmt, index: 6))
            results.append(StoredAlert(
                alert: Alert(
                    id: id, ruleID: ruleID,
                    ruleVersion: columnInt(stmt, index: 2) ?? 1,
                    level: level, title: title, subjectKey: subjectKey,
                    evidence: evidence,
                    createdAt: Date(timeIntervalSince1970: createdRaw),
                    affectsOverallStatus: RuleTable.byID[ruleID]?.affectsOverallStatus ?? true
                ),
                resolvedAt: columnDouble(stmt, index: 8).map { Date(timeIntervalSince1970: $0) },
                dismissedAt: columnDouble(stmt, index: 9).map { Date(timeIntervalSince1970: $0) },
                handledAt: columnDouble(stmt, index: 10).map { Date(timeIntervalSince1970: $0) }
            ))
        }
        return results
    }

    /// 聚合语义（规格书 §7.3）：同一 rule_id + subject_key 未恢复期间只对应一条告警，
    /// 持续触发时更新证据并保留原 created_at；不再触发的开放告警置 resolved_at（保留历史）。
    public func reconcileAlerts(current: [Alert]) throws {
        try transaction {
            try mergeAlerts(current)
            try syncProxyActions()
        }
    }

    private func mergeAlerts(_ current: [Alert]) throws {
        let open = try unresolvedAlerts()
        let now = Date().timeIntervalSince1970
        var stillOpenKeys = Set<String>()

        let updateStmt = try prepare("""
        UPDATE alerts SET rule_version = ?, level = ?, title = ?, evidence_json = ?
        WHERE id = ?
        """)
        defer { finalize(updateStmt) }

        let insertStmt = try prepare("""
        INSERT INTO alerts (id, rule_id, rule_version, level, title, subject_key, evidence_json, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { finalize(insertStmt) }

        for alert in current {
            guard stillOpenKeys.insert(alert.aggregationKey).inserted else { continue }
            if let existing = open.first(where: { $0.alert.aggregationKey == alert.aggregationKey }) {
                sqlite3_reset(updateStmt)
                sqlite3_bind_int64(updateStmt, 1, Int64(alert.ruleVersion))
                bind(updateStmt, index: 2, value: alert.level.rawValue)
                bind(updateStmt, index: 3, value: alert.title)
                bind(updateStmt, index: 4, value: String(data: (try? encoder.encode(alert.evidence)) ?? Data("[]".utf8), encoding: .utf8))
                bind(updateStmt, index: 5, value: existing.alert.id.uuidString)
                try step(updateStmt)
            } else {
                sqlite3_reset(insertStmt)
                bind(insertStmt, index: 1, value: alert.id.uuidString)
                bind(insertStmt, index: 2, value: alert.ruleID)
                sqlite3_bind_int64(insertStmt, 3, Int64(alert.ruleVersion))
                bind(insertStmt, index: 4, value: alert.level.rawValue)
                bind(insertStmt, index: 5, value: alert.title)
                bind(insertStmt, index: 6, value: alert.subjectKey)
                bind(insertStmt, index: 7, value: String(data: (try? encoder.encode(alert.evidence)) ?? Data("[]".utf8), encoding: .utf8))
                bind(insertStmt, index: 8, value: alert.createdAt.timeIntervalSince1970)
                try step(insertStmt)
            }
        }

        let resolveStmt = try prepare("""
        UPDATE alerts SET resolved_at = ?, dismissed_at = NULL, handled_at = NULL WHERE id = ? AND resolved_at IS NULL
        """)
        defer { finalize(resolveStmt) }
        for stored in open where !stillOpenKeys.contains(stored.alert.aggregationKey) {
            sqlite3_reset(resolveStmt)
            bind(resolveStmt, index: 1, value: now)
            bind(resolveStmt, index: 2, value: stored.alert.id.uuidString)
            try step(resolveStmt)
        }
    }

    /// 只接受仍开放、未标记的原事件 ID，旧页面操作不会作用于同名的新事件。
    public func markEvent(id: UUID, action: EventAction, at date: Date = Date()) throws {
        try transaction {
            let stmt = try prepare("""
            UPDATE events SET ignored_at = ?, handled_at = ?
            WHERE id = ? AND ended_at IS NULL AND ignored_at IS NULL AND handled_at IS NULL
            """)
            defer { finalize(stmt) }
            bind(stmt, index: 1, value: action == .ignore ? date.timeIntervalSince1970 : nil)
            bind(stmt, index: 2, value: action == .handle ? date.timeIntervalSince1970 : nil)
            bind(stmt, index: 3, value: id.uuidString)
            try step(stmt)
            guard sqlite3_changes(db) == 1,
                  let event = try openEvents().first(where: { $0.id == id }) else { throw StoreError.staleEvent }
            for stored in try unresolvedAlerts() where stored.alert.subjectKey == event.subjectKey {
                try setAction(of: stored, from: event)
            }
            try syncProxyActions()
        }
    }

    /// 聚合告警仅在所有关联事件都已标记时静默，新增独立协议仍可提醒。
    private func syncProxyActions() throws {
        let shared = try unresolvedAlerts().filter { ["R-P0-101", "R-P0-102", "R-P0-103"].contains($0.alert.ruleID) }
        guard !shared.isEmpty else { return }
        let proxies = try openEvents().filter { $0.kind == .proxy }
        for stored in shared {
            let related = proxies.filter { $0.contributes(to: stored.alert) }
            guard !related.isEmpty else { continue }
            let marker = related.allSatisfy { $0.action != nil } ? related.max {
                ($0.ignoredAt ?? $0.handledAt ?? .distantPast) < ($1.ignoredAt ?? $1.handledAt ?? .distantPast)
            } : nil
            try setAction(of: stored, from: marker)
        }
    }

    private func setAction(of stored: StoredAlert, from event: EventItem?) throws {
        guard stored.dismissedAt != event?.ignoredAt || stored.handledAt != event?.handledAt else { return }
        let stmt = try prepare("UPDATE alerts SET dismissed_at = ?, handled_at = ? WHERE id = ?")
        defer { finalize(stmt) }
        bind(stmt, index: 1, value: event?.ignoredAt?.timeIntervalSince1970)
        bind(stmt, index: 2, value: event?.handledAt?.timeIntervalSince1970)
        bind(stmt, index: 3, value: stored.alert.id.uuidString)
        try step(stmt)
    }

    /// 全部告警数量（含已解析/已忽略，用于测试与历史统计）。
    public func allAlertsCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("SELECT COUNT(*) FROM alerts")
        defer { finalize(stmt) }
        guard try step(stmt) == SQLITE_ROW else { return 0 }
        return columnInt(stmt, index: 0) ?? 0
    }

    private func decodeEvidence(_ json: String?) -> [Evidence] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Evidence].self, from: data)) ?? []
    }
}

fileprivate let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)