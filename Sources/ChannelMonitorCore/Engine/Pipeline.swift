import Foundation

// 单次“采样 → 基线 → 差异 → 事件 → 规则 → 落库 → 状态”全链路。
// CLI 的 evaluate / watch 与未来 AppModel 共用同一入口。

public struct PipelineResult: Codable, Sendable {
    public let capturedAt: Date
    public let overallState: String
    public let cleanState: Bool
    public let baselineEstablished: Bool
    public let hasCoreErrors: Bool
    public let alertCount: Int
    public let openEventCount: Int
    public let alerts: [Alert]
    public let openEvents: [EventItem]
    public let errors: [String: CollectionError]
    public let disclaimer: String
    /// 本轮落库失败的原因；成功轮为 nil（落库失败不得显示为“正常”，规格 §10）。
    public let persistenceError: String?

    public init(
        capturedAt: Date,
        overallState: String,
        cleanState: Bool,
        baselineEstablished: Bool,
        hasCoreErrors: Bool,
        alertCount: Int,
        openEventCount: Int,
        alerts: [Alert],
        openEvents: [EventItem],
        errors: [String: CollectionError],
        disclaimer: String,
        persistenceError: String? = nil
    ) {
        self.capturedAt = capturedAt
        self.overallState = overallState
        self.cleanState = cleanState
        self.baselineEstablished = baselineEstablished
        self.hasCoreErrors = hasCoreErrors
        self.alertCount = alertCount
        self.openEventCount = openEventCount
        self.alerts = alerts
        self.openEvents = openEvents
        self.errors = errors
        self.disclaimer = disclaimer
        self.persistenceError = persistenceError
    }
}

public enum Pipeline {

    /// - previous：diff 的对照快照；nil = 库内最新（默认）。观察窗口收口时传边界快照。
    public static func run(
        store: SQLiteEventStore,
        snapshot: NetworkSnapshot,
        coreFailureStreak: Int = 0,
        gap: ObservationGap? = nil,
        previous: NetworkSnapshot? = nil,
        retention: RetentionPolicy = .days7
    ) throws -> PipelineResult {
        try store.transaction {
            let stored = try store.latestSnapshot()
            return try evaluate(store: store, snapshot: snapshot.keepingFailedSections(from: stored),
                                coreFailureStreak: coreFailureStreak, gap: gap, previous: previous ?? stored,
                                retention: retention)
        }
    }

    private static func evaluate(store: SQLiteEventStore, snapshot: NetworkSnapshot,
                                 coreFailureStreak: Int, gap: ObservationGap?,
                                 previous: NetworkSnapshot?, retention: RetentionPolicy) throws -> PipelineResult {
        // 1. 基线
        var baseline = try store.loadBaseline()
        var baselineEstablished = false
        let clean = BaselineEngine.isClean(snapshot, against: baseline)
        if clean {
            if baseline == nil {
                baseline = BaselineEngine.build(from: snapshot)
                try store.saveBaseline(baseline!)
                baselineEstablished = true
            } else if baseline!.updatedAt.timeIntervalSinceNow < -3600 {
                // 已有基线且仍干净：每小时限频刷新（规格书 §6.3.4）
                let refreshed = BaselineEngine.build(from: snapshot)
                try store.saveBaseline(refreshed)
                baseline = refreshed
            }
        }

        // 2. 差异与事件
        var events = try store.openEvents()
        let changes = DiffEngine.eventChanges(previous: previous, current: snapshot, baseline: baseline, open: events)
        let mutations = EventEngine.apply(changes: changes, open: events, at: snapshot.capturedAt)
        for mutation in mutations {
            var item = mutation.item
            if let gap { item.facts["观察窗口"] = gap.factValue }
            switch mutation {
            case .start: try store.insert(item)
            case .update, .recover: try store.update(item)
            }
            if let index = events.firstIndex(where: { $0.id == item.id }) {
                events[index] = item
            } else {
                events.append(item)
            }
        }
        let openEvents = events.filter(\.isOpen)

        // 3. 规则与告警
        var alerts = RuleEngine.evaluate(snapshot: snapshot, baseline: baseline, openEvents: openEvents)
        if !snapshot.errors.isEmpty {
            // 快照到期后可能无旧数据可合并。失败源继续使用上次未恢复的告警和证据。
            func unavailable(_ alert: Alert) -> Bool {
                let source: CollectorSource
                switch alert.ruleID {
                case "R-P0-104": source = .routes
                case "R-P0-105": source = .interfaces
                case "R-P0-107": source = .dns
                default: source = .proxy
                }
                return snapshot.errors[source.rawValue] != nil
            }
            alerts.removeAll(where: unavailable)
            let prior = try store.unresolvedAlerts().map(\.alert)
            alerts += prior.filter(unavailable)
            if snapshot.errors[CollectorSource.processes.rawValue] != nil,
               snapshot.errors[CollectorSource.proxy.rawValue] == nil {
                // 快照已过期且会话也没有缓存时，仍有可能保存着未恢复的端点告警。
                let unknown = Set((snapshot.attribution.endpoints ?? []).filter {
                    $0.state == .unavailable
                }.map { $0.endpoint.displayAddress })
                retainEndpointAlerts(prior, for: unknown, in: &alerts)
            }
        }
        try store.reconcileAlerts(current: alerts)
        let storedOpen = try store.openAlerts().map(\.alert)

        // 4. 落快照与保留
        try store.insertSnapshot(snapshot)
        try store.applyRetention(retention)

        // 5. 状态：连续 3 周期核心失败才“数据不足”（§2.6）；streak 由调用方（会话/一次性 CLI）决定
        let overall = OverallStatusEngine.status(
            snapshot: snapshot,
            openAlerts: storedOpen,
            coreFailureStreak: coreFailureStreak
        )

        return PipelineResult(
            capturedAt: snapshot.capturedAt,
            overallState: overall.userReadable,
            cleanState: clean,
            baselineEstablished: baselineEstablished,
            hasCoreErrors: snapshot.hasCoreErrors,
            alertCount: storedOpen.count,
            openEventCount: openEvents.count,
            alerts: storedOpen,
            openEvents: openEvents,
            errors: snapshot.errors,
            disclaimer: Copy.disclaimer
        )
    }

    /// 仅延续仍配置且无法复核的本地端点。每组证据从端点开始，到下一端点为止。
    /// v1 只有端口汇总，不能安全地将其关联到当前地址。
    private static func retainEndpointAlerts(_ prior: [Alert], for addresses: Set<String>, in alerts: inout [Alert]) {
        guard !addresses.isEmpty else { return }
        for old in prior where old.ruleVersion >= 2 && ["R-P0-102", "R-P0-103"].contains(old.ruleID) {
            var keep = false
            let retained = old.evidence.filter { item in
                if item.label == ProxyEndpoint.evidenceLabel {
                    keep = addresses.contains(item.value)
                } else if old.ruleID == "R-P0-102" {
                    // 102 的无监听说明属于整组，只保留一次。
                    return false
                }
                return keep
            }
            guard !retained.isEmpty else { continue }
            var evidence = retained
            if let index = alerts.firstIndex(where: { $0.aggregationKey == old.aggregationKey }) {
                evidence = retained + alerts.remove(at: index).evidence
            } else if old.ruleID == "R-P0-102" {
                evidence += old.evidence.filter { $0.label != ProxyEndpoint.evidenceLabel }
            }
            alerts.append(Alert(id: old.id, ruleID: old.ruleID, ruleVersion: old.ruleVersion,
                                level: old.level, title: old.title, subjectKey: old.subjectKey,
                                evidence: evidence, createdAt: old.createdAt,
                                affectsOverallStatus: old.affectsOverallStatus))
        }
    }
}
