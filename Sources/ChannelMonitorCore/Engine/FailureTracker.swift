import Foundation

// 实施规格书 §2.6：采集失败模型（纯函数）。
// 核心（proxy/interfaces/routes）连续 3 周期失败 → “数据不足”；
// 无兜底数据的失败立即视为不足（§10：任何失败不得显示为“正常”）。
// dns/processes 失败只进诊断，不影响总体状态。

/// 各采集器的最近状态（设置页“采集诊断”数据源，设计文档 §5.1(2)）。
public struct CollectorDiagnostic: Sendable, Equatable {
    public let source: CollectorSource
    public let lastSuccessAt: Date?
    public let lastError: CollectionError?
    public let consecutiveFailures: Int

    public init(
        source: CollectorSource,
        lastSuccessAt: Date?,
        lastError: CollectionError?,
        consecutiveFailures: Int
    ) {
        self.source = source
        self.lastSuccessAt = lastSuccessAt
        self.lastError = lastError
        self.consecutiveFailures = consecutiveFailures
    }
}

public struct FailureTracker {
    private struct State {
        var streak = 0
        var lastSuccessAt: Date?
        var lastError: CollectionError?
    }

    private var states: [CollectorSource: State] = [:]

    public init() {}

    public mutating func recordSuccess(_ source: CollectorSource, at date: Date) {
        var state = states[source] ?? State()
        state.streak = 0
        state.lastSuccessAt = date
        // 诊断页保留本次会话最近一次错误，当前是否失败由 streak 表达。
        states[source] = state
    }

    public mutating func recordFailure(_ source: CollectorSource, error: CollectionError, at date: Date) {
        var state = states[source] ?? State()
        state.streak += 1
        state.lastError = error
        states[source] = state
    }

    public func consecutiveFailures(_ source: CollectorSource) -> Int {
        states[source]?.streak ?? 0
    }

    /// 全部源的诊断（CaseIterable 顺序）。
    public func diagnostics() -> [CollectorDiagnostic] {
        CollectorSource.allCases.map { source in
            let state = states[source]
            return CollectorDiagnostic(
                source: source,
                lastSuccessAt: state?.lastSuccessAt,
                lastError: state?.lastError,
                consecutiveFailures: state?.streak ?? 0
            )
        }
    }

    /// 核心源的有效失败连击：
    /// - streak ≥ 3 → 3（触发“数据不足”的判定值）；
    /// - streak > 0 且 availableData 不含该源（无上次成功数据可兜底）→ 3（§10）；
    /// - 否则原值。取核心源最大值；dns/processes 不计入。
    public func effectiveCoreFailureStreak(availableData: Set<CollectorSource>) -> Int {
        let coreSources: [CollectorSource] = [.proxy, .interfaces, .routes]
        return coreSources.map { source in
            let streak = consecutiveFailures(source)
            if streak >= 3 { return 3 }
            if streak > 0 && !availableData.contains(source) { return 3 }
            return streak
        }.max() ?? 0
    }
}